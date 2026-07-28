import AppKit
import Foundation
import OSLog

private let chatLogger = Logger(subsystem: "io.github.pdeathlok.codex-watchmate", category: "mini-chat")

@MainActor
final class CodexChatSession {
    enum SessionError: LocalizedError {
        case codexCLIUnavailable
        case launchFailed(String)
        case protocolError(String)
        case serverStopped
        case turnInProgress

        var errorDescription: String? {
            switch self {
            case .codexCLIUnavailable:
                return "未找到 Codex 本地执行组件，请确认 Codex 已安装"
            case .launchFailed(let message):
                return "无法启动 Codex 对话服务：\(message)"
            case .protocolError(let message):
                return "Codex 对话协议错误：\(message)"
            case .serverStopped:
                return "Codex 对话服务已停止，请新建对话后重试"
            case .turnInProgress:
                return "请等待当前回复完成"
            }
        }
    }

    var onAssistantMessageStarted: (() -> Void)?
    var onAssistantDelta: ((String) -> Void)?
    var onTurnCompleted: (() -> Void)?
    var onStateChanged: ((String, Bool) -> Void)?
    var onError: ((String) -> Void)?

    private let writingQueue = DispatchQueue(label: "io.github.pdeathlok.codex-watchmate.mini-chat.write")
    private var process: Process?
    private var inputHandle: FileHandle?
    private var outputPipe: Pipe?
    private var errorPipe: Pipe?
    private var outputBuffer = Data()
    private var recentErrorOutput = ""
    private var nextRequestID = 1
    private var responseHandlers: [Int: ([String: Any]) -> Void] = [:]
    private var startupCompletions: [(Result<Void, Error>) -> Void] = []
    private var initialized = false
    private var threadID: String?
    private var activeTurnID: String?
    private var assistantMessageHasStarted = false
    private(set) var isBusy = false

    deinit {
        process?.terminationHandler = nil
        process?.terminate()
    }

    func send(_ prompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !isBusy else {
            onError?(SessionError.turnInProgress.localizedDescription)
            return
        }

        isBusy = true
        assistantMessageHasStarted = false
        onStateChanged?("正在连接 Codex…", true)

        ensureThread { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.startTurn(prompt: trimmed)
            case .failure(let error):
                self.finishWithError(error.localizedDescription)
            }
        }
    }

    func reset() {
        stopServer()
        threadID = nil
        activeTurnID = nil
        initialized = false
        assistantMessageHasStarted = false
        isBusy = false
        responseHandlers.removeAll()
        startupCompletions.removeAll()
        onStateChanged?("新对话", false)
    }

    private func ensureThread(completion: @escaping (Result<Void, Error>) -> Void) {
        if threadID != nil {
            completion(.success(()))
            return
        }
        ensureServer { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                let id = self.allocateRequestID()
                self.responseHandlers[id] = { [weak self] response in
                    guard let self else { return }
                    if let error = Self.errorMessage(in: response) {
                        completion(.failure(SessionError.protocolError(error)))
                        return
                    }
                    guard let threadID = CodexAppServerProtocol.threadID(in: response) else {
                        completion(.failure(SessionError.protocolError("thread/start 未返回线程 ID")))
                        return
                    }
                    self.threadID = threadID
                    completion(.success(()))
                }
                self.sendMessage(
                    CodexAppServerProtocol.threadStartRequest(
                        id: id,
                        cwd: FileManager.default.homeDirectoryForCurrentUser.path
                    )
                )
            }
        }
    }

    private func ensureServer(completion: @escaping (Result<Void, Error>) -> Void) {
        if initialized, process?.isRunning == true {
            completion(.success(()))
            return
        }
        startupCompletions.append(completion)
        guard process == nil else { return }

        do {
            try launchServer()
        } catch {
            completeStartup(.failure(error))
        }
    }

    private func launchServer() throws {
        guard let executable = Self.codexExecutableURL() else {
            throw SessionError.codexCLIUnavailable
        }

        let process = Process()
        let output = Pipe()
        let input = Pipe()
        let errors = Pipe()
        process.executableURL = executable
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        process.environment = ProcessInfo.processInfo.environment

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { @MainActor [weak self] in self?.consumeOutput(data) }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.recentErrorOutput = String((self.recentErrorOutput + text).suffix(2_000))
            }
        }
        process.terminationHandler = { [weak self, weak process] _ in
            Task { @MainActor [weak self, weak process] in
                guard let self, self.process === process else { return }
                let detail = self.recentErrorOutput
                    .split(separator: "\n")
                    .last
                    .map(String.init) ?? ""
                self.process = nil
                self.inputHandle = nil
                self.outputPipe = nil
                self.errorPipe = nil
                self.initialized = false
                self.threadID = nil
                if !self.startupCompletions.isEmpty {
                    self.completeStartup(.failure(SessionError.launchFailed(detail)))
                } else if self.isBusy {
                    self.finishWithError(detail.isEmpty ? SessionError.serverStopped.localizedDescription : detail)
                }
            }
        }

        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            throw SessionError.launchFailed(error.localizedDescription)
        }

        self.process = process
        inputHandle = input.fileHandleForWriting
        outputPipe = output
        errorPipe = errors
        recentErrorOutput = ""
        outputBuffer.removeAll(keepingCapacity: true)

        let initializeID = allocateRequestID()
        responseHandlers[initializeID] = { [weak self] response in
            guard let self else { return }
            if let error = Self.errorMessage(in: response) {
                self.completeStartup(.failure(SessionError.protocolError(error)))
                return
            }
            self.initialized = true
            self.sendMessage(CodexAppServerProtocol.initializedNotification)
            self.completeStartup(.success(()))
        }
        sendMessage(CodexAppServerProtocol.initializeRequest(id: initializeID))
    }

    private func startTurn(prompt: String) {
        guard let threadID else {
            finishWithError(SessionError.protocolError("线程尚未建立").localizedDescription)
            return
        }
        let id = allocateRequestID()
        responseHandlers[id] = { [weak self] response in
            guard let self else { return }
            if let error = Self.errorMessage(in: response) {
                self.finishWithError(error)
                return
            }
            let result = response["result"] as? [String: Any]
            let turn = result?["turn"] as? [String: Any]
            self.activeTurnID = turn?["id"] as? String
            self.onStateChanged?("Codex 正在回复…", true)
        }
        sendMessage(
            CodexAppServerProtocol.turnStartRequest(
                id: id,
                threadID: threadID,
                prompt: prompt,
                cwd: FileManager.default.homeDirectoryForCurrentUser.path
            )
        )
    }

    private func consumeOutput(_ data: Data) {
        outputBuffer.append(data)
        while let newline = outputBuffer.firstIndex(of: 0x0A) {
            let line = outputBuffer[..<newline]
            outputBuffer.removeSubrange(...newline)
            guard !line.isEmpty,
                  let message = CodexAppServerProtocol.decode(Data(line))
            else {
                continue
            }
            handle(message)
        }
    }

    private func handle(_ message: [String: Any]) {
        if let id = Self.integerID(in: message), message["method"] == nil {
            let handler = responseHandlers.removeValue(forKey: id)
            handler?(message)
            return
        }

        if let requestID = message["id"], let method = CodexAppServerProtocol.method(in: message) {
            handleServerRequest(id: requestID, method: method)
            return
        }

        if let delta = CodexAppServerProtocol.agentDelta(in: message) {
            if !assistantMessageHasStarted {
                assistantMessageHasStarted = true
                onAssistantMessageStarted?()
            }
            onAssistantDelta?(delta)
            return
        }

        if let completion = CodexAppServerProtocol.turnCompletion(in: message) {
            activeTurnID = nil
            isBusy = false
            if completion.status == "completed" {
                onStateChanged?("可以继续追问", false)
                onTurnCompleted?()
            } else {
                let message = completion.error ?? "本轮已\(completion.status == "interrupted" ? "中断" : "失败")"
                finishWithError(message)
            }
            return
        }

        if CodexAppServerProtocol.method(in: message) == "error",
           let params = message["params"] as? [String: Any] {
            let error = (params["error"] as? [String: Any])?["message"] as? String
                ?? params["message"] as? String
                ?? "Codex 返回未知错误"
            finishWithError(error)
        }
    }

    private func handleServerRequest(id: Any, method: String) {
        if method == "item/commandExecution/requestApproval"
            || method == "item/fileChange/requestApproval"
            || method == "item/permissions/requestApproval" {
            sendMessage(CodexAppServerProtocol.response(id: id, result: ["decision": "decline"]))
            onError?("迷你对话为只读模式；需要执行或修改时请在 Codex 主窗口继续")
            return
        }
        sendMessage(CodexAppServerProtocol.unsupportedRequestResponse(id: id))
    }

    private func sendMessage(_ message: [String: Any]) {
        guard let inputHandle else {
            finishWithError(SessionError.serverStopped.localizedDescription)
            return
        }
        do {
            let data = try CodexAppServerProtocol.encode(message)
            writingQueue.async { [weak self, weak inputHandle] in
                do {
                    try inputHandle?.write(contentsOf: data)
                } catch {
                    Task { @MainActor [weak self] in self?.finishWithError(error.localizedDescription) }
                }
            }
        } catch {
            finishWithError(error.localizedDescription)
        }
    }

    private func completeStartup(_ result: Result<Void, Error>) {
        let completions = startupCompletions
        startupCompletions.removeAll()
        completions.forEach { $0(result) }
    }

    private func finishWithError(_ message: String) {
        isBusy = false
        activeTurnID = nil
        onStateChanged?("回复失败", false)
        onError?(message)
    }

    private func stopServer() {
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        errorPipe?.fileHandleForReading.readabilityHandler = nil
        inputHandle?.closeFile()
        inputHandle = nil
        if process?.isRunning == true {
            process?.terminate()
        }
        process?.terminationHandler = nil
        process = nil
        outputPipe = nil
        errorPipe = nil
        outputBuffer.removeAll()
    }

    private func allocateRequestID() -> Int {
        defer { nextRequestID += 1 }
        return nextRequestID
    }

    private static func integerID(in message: [String: Any]) -> Int? {
        if let id = message["id"] as? Int { return id }
        return (message["id"] as? NSNumber)?.intValue
    }

    private static func errorMessage(in message: [String: Any]) -> String? {
        (message["error"] as? [String: Any])?["message"] as? String
    }

    private static func codexExecutableURL() -> URL? {
        let fileManager = FileManager.default
        var candidates: [URL] = []
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") {
            candidates.append(app.appendingPathComponent("Contents/Resources/codex"))
        }
        candidates.append(contentsOf: [
            URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex"),
            URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
            URL(fileURLWithPath: "/usr/local/bin/codex")
        ])
        return candidates.first { fileManager.isExecutableFile(atPath: $0.path) }
    }
}
