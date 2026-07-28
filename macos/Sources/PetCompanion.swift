import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import OSLog

private let companionLogger = Logger(subsystem: "io.github.pdeathlok.codex-watchmate", category: "pet-companion")

final class CodexPetWindowTracker {
    private let queue = DispatchQueue(label: "io.github.pdeathlok.codex-watchmate.pet-window", qos: .utility)
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var cachedCandidate: PetWindowCandidate?
    private var cachedInteractionBounds: CGRect?
    private(set) var isCodexRunning = false

    var petBounds: CGRect? {
        lock.lock()
        defer { lock.unlock() }
        return cachedInteractionBounds
    }

    func start() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: .milliseconds(400), leeway: .milliseconds(80))
        source.setEventHandler { [weak self] in self?.scan() }
        timer = source
        source.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        lock.lock()
        cachedCandidate = nil
        cachedInteractionBounds = nil
        isCodexRunning = false
        lock.unlock()
    }

    func contains(_ point: CGPoint) -> Bool {
        guard let bounds = petBounds else { return false }
        return bounds.contains(point)
    }

    private func scan() {
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
        guard let process = applications.first else {
            lock.lock()
            cachedCandidate = nil
            cachedInteractionBounds = nil
            isCodexRunning = false
            lock.unlock()
            return
        }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let rawWindows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        let candidates = rawWindows.compactMap { window -> PetWindowCandidate? in
            guard let ownerPID = window[kCGWindowOwnerPID as String] as? Int,
                  ownerPID == Int(process.processIdentifier),
                  let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary)
            else {
                return nil
            }
            return PetWindowCandidate(
                windowID: CGWindowID(window[kCGWindowNumber as String] as? UInt32 ?? 0),
                bounds: bounds,
                layer: window[kCGWindowLayer as String] as? Int ?? 0,
                alpha: window[kCGWindowAlpha as String] as? Double ?? 1,
                title: window[kCGWindowName as String] as? String ?? ""
            )
        }
        let selected = PetWindowSelector.select(candidates)
        lock.lock()
        cachedCandidate = selected
        cachedInteractionBounds = selected.map(Self.interactionBounds)
        isCodexRunning = true
        lock.unlock()
    }

    private static func interactionBounds(for candidate: PetWindowCandidate) -> CGRect {
        guard candidate.title.localizedCaseInsensitiveCompare("Codex Pet Mascot Effect") == .orderedSame else {
            return candidate.bounds
        }
        // The native effect surface is deliberately larger than the visible mascot.
        // Keep the hit box centered and conservative so transparent effect pixels pass through.
        let targetWidth = min(candidate.bounds.width, 180)
        let targetHeight = min(candidate.bounds.height, targetWidth * 208 / 192 + 24)
        return CGRect(
            x: candidate.bounds.midX - targetWidth / 2,
            y: candidate.bounds.midY - targetHeight / 2,
            width: targetWidth,
            height: targetHeight
        )
    }
}

final class CodexDeepLinkBridge {
    enum BridgeError: LocalizedError {
        case promptTooLong
        case codexUnavailable
        case openFailed

        var errorDescription: String? {
            switch self {
            case .promptTooLong: return "输入内容为空或超过字符限制"
            case .codexUnavailable: return "未找到能够处理 codex:// 的 Codex 应用"
            case .openFailed: return "无法打开 Codex"
            }
        }
    }

    func openBlank() throws {
        try open(CodexDeepLinkBuilder.blankConversation)
    }

    func openPrefilled(prompt: String, limit: Int) throws {
        guard let url = CodexDeepLinkBuilder.prefilledConversation(prompt: prompt, limit: limit) else {
            throw BridgeError.promptTooLong
        }
        try open(url)
    }

    private func open(_ url: URL) throws {
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: url),
              Bundle(url: handler)?.bundleIdentifier == "com.openai.codex"
        else {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") {
                let configuration = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.openApplication(at: app, configuration: configuration)
                throw BridgeError.codexUnavailable
            }
            throw BridgeError.codexUnavailable
        }
        guard NSWorkspace.shared.open(url) else { throw BridgeError.openFailed }
        companionLogger.info("Codex deep link opened")
    }
}

final class QuickPromptTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onEscape: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            if hasMarkedText() {
                super.keyDown(with: event)
                return
            }
            onEscape?()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            let action = PromptReturnPolicy.action(
                hasMarkedText: hasMarkedText(),
                shiftPressed: event.modifierFlags.contains(.shift),
                optionPressed: event.modifierFlags.contains(.option)
            )
            switch action {
            case .passThrough:
                super.keyDown(with: event)
            case .insertNewline:
                insertNewline(nil)
            case .submit:
                onSubmit?()
            }
            return
        }
        super.keyDown(with: event)
    }
}

final class ComposerDragHandleView: NSStackView {
    init(title: String) {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        distribution = .fill
        spacing = 8

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        let dragHint = NSTextField(labelWithString: "⋮⋮ 按住拖动")
        dragHint.font = .systemFont(ofSize: 10)
        dragHint.textColor = .tertiaryLabelColor
        addArrangedSubview(titleLabel)
        addArrangedSubview(NSView())
        addArrangedSubview(dragHint)

        toolTip = "按住此处拖动对话框"
        setAccessibilityLabel("拖动咩咩对话框")
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var mouseDownCanMoveWindow: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = superview.map { convert(point, from: $0) } ?? point
        return bounds.contains(localPoint) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
}

final class QuickComposerPanel: NSPanel {
    private enum TranscriptRole: Equatable {
        case user
        case assistant
        case system
    }

    private struct TranscriptMessage {
        let role: TranscriptRole
        var content: String
    }

    private let transcriptView = MarkdownTranscriptView()
    private let textView = QuickPromptTextView()
    private let counterLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let errorLabel = NSTextField(labelWithString: "")
    private let submitButton = NSButton(title: "发送", target: nil, action: nil)
    private var outsideMonitor: Any?
    private var localMonitor: Any?
    private var characterLimit = 4_000
    private var isWaitingForReply = false
    private var transcriptMessages: [TranscriptMessage] = []
    private var assistantBuffer = StreamingMarkdownBuffer()
    private var streamingRenderWorkItem: DispatchWorkItem?

    var onSubmit: ((String) -> Void)?
    var onNewConversation: (() -> Void)?
    var onClearHistory: (() -> Void)?
    var onOpenCodex: (() -> Void)?
    var onOriginalMenu: (() -> Void)?
    var onSettings: (() -> Void)?

    override var canBecomeKey: Bool { true }

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 430, height: 560),
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        backgroundColor = .windowBackgroundColor
        isOpaque = false
        hasShadow = true
        titleVisibility = .hidden
        setupContent()
    }

    func present(
        near petBounds: CGRect,
        characterLimit: Int,
        showOriginalMenu: Bool
    ) {
        self.characterLimit = characterLimit
        submitButton.title = "发送"
        submitButton.toolTip = "直接发送到本机 Codex，只读模式，不会修改文件"
        if let originalButton = contentView?.viewWithTag(41) as? NSButton {
            originalButton.isHidden = !showOriginalMenu
        }
        textView.string = ""
        errorLabel.stringValue = ""
        setStatus(isWaitingForReply ? "Codex 正在回复…" : "")
        updateCounter()
        position(near: petBounds)
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(textView)
        installOutsideMonitors()
    }

    func showError(_ message: String) {
        errorLabel.stringValue = message
        appendSystemMessage(message)
        setBusy(false, status: "可以继续追问")
        NSSound.beep()
    }

    func beginAssistantMessage() {
        cancelStreamingRender()
        assistantBuffer.reset()
        transcriptMessages.append(TranscriptMessage(role: .assistant, content: ""))
        renderTranscript()
    }

    func appendAssistantDelta(_ delta: String) {
        guard !delta.isEmpty else { return }
        if transcriptMessages.last?.role != .assistant {
            cancelStreamingRender()
            assistantBuffer.reset()
            transcriptMessages.append(TranscriptMessage(role: .assistant, content: ""))
            renderTranscript()
        }
        assistantBuffer.append(delta)
        transcriptMessages[transcriptMessages.count - 1].content = assistantBuffer.renderableContent
        scheduleStreamingRender()
        setStatus("正在流式接收回复（\(assistantBuffer.characterCount) 字）")
    }

    func completeAssistantMessage() {
        cancelStreamingRender()
        let completedMarkdown = assistantBuffer.complete()
        if transcriptMessages.last?.role == .assistant {
            transcriptMessages[transcriptMessages.count - 1].content = completedMarkdown
            transcriptView.updateLastAssistant(content: completedMarkdown, isStreaming: false)
        } else if !completedMarkdown.isEmpty {
            transcriptMessages.append(TranscriptMessage(role: .assistant, content: completedMarkdown))
            renderTranscript()
        }
        setBusy(false, status: "可以继续追问")
        makeFirstResponder(textView)
    }

    func setBusy(_ busy: Bool, status: String) {
        isWaitingForReply = busy
        setStatus(status)
        submitButton.isEnabled = !busy
        submitButton.title = busy ? "回复中…" : "发送"
        textView.isEditable = !busy
    }

    func resetConversation() {
        cancelStreamingRender()
        assistantBuffer.reset()
        transcriptMessages.removeAll()
        textView.string = ""
        errorLabel.stringValue = ""
        renderTranscript()
        setBusy(false, status: "新对话")
        updateCounter()
        makeFirstResponder(textView)
    }

    func clearHistoryPreservingDraft() {
        cancelStreamingRender()
        assistantBuffer.reset()
        transcriptMessages.removeAll()
        errorLabel.stringValue = ""
        renderTranscript()
        setBusy(false, status: "历史已清空 · 对话上下文已释放")
        updateCounter()
        makeFirstResponder(textView)
    }

    override func close() {
        cancelStreamingRender()
        textView.string = ""
        errorLabel.stringValue = ""
        updateCounter()
        removeOutsideMonitors()
        super.close()
    }

    private func setupContent() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView = root

        let dragHandle = ComposerDragHandleView(title: "咩咩 · Codex 对话")

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.isHidden = true

        transcriptView.translatesAutoresizingMaskIntoConstraints = false
        transcriptView.wantsLayer = true
        transcriptView.layer?.backgroundColor = NSColor.textBackgroundColor
            .withAlphaComponent(0.55)
            .cgColor
        transcriptView.layer?.cornerRadius = 6
        transcriptView.layer?.masksToBounds = true
        renderTranscript()

        let inputScroll = NSScrollView()
        inputScroll.borderType = .bezelBorder
        inputScroll.hasVerticalScroller = true
        inputScroll.translatesAutoresizingMaskIntoConstraints = false
        textView.isRichText = false
        textView.font = .systemFont(ofSize: 14)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.delegate = self
        textView.setAccessibilityLabel("和咩咩开始一个新任务")
        textView.onSubmit = { [weak self] in self?.submit() }
        textView.onEscape = { [weak self] in self?.close() }
        inputScroll.documentView = textView

        counterLabel.font = .systemFont(ofSize: 11)
        counterLabel.textColor = .secondaryLabelColor
        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        errorLabel.lineBreakMode = .byTruncatingTail

        submitButton.target = self
        submitButton.action = #selector(submitAction)
        submitButton.toolTip = "Enter 发送；中文输入法候选确认时不会发送"

        let newConversation = NSButton(title: "新建对话", target: self, action: #selector(newConversationAction))
        newConversation.toolTip = "清空历史和输入框，并创建新的 Codex 对话"
        let clearHistory = NSButton(title: "清空历史", target: self, action: #selector(clearHistoryAction))
        clearHistory.toolTip = "清空消息与 Codex 上下文，但保留当前输入"
        let openCodex = NSButton(title: "在 Codex 中打开", target: self, action: #selector(openCodexAction))
        let prompts = NSButton(title: "常用指令", target: self, action: #selector(promptAction))
        let original = NSButton(title: "原始宠物菜单", target: self, action: #selector(originalAction))
        original.tag = 41
        let settings = NSButton(title: "咩咩设置", target: self, action: #selector(settingsAction))

        let actionRow = NSStackView(views: [newConversation, clearHistory, openCodex])
        actionRow.orientation = .horizontal
        actionRow.distribution = .fillEqually
        actionRow.spacing = 8
        let secondaryRow = NSStackView(views: [prompts, original, settings])
        secondaryRow.orientation = .horizontal
        secondaryRow.distribution = .fillEqually
        secondaryRow.spacing = 8
        let footer = NSStackView(views: [counterLabel, NSView(), submitButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY

        let stack = NSStackView(
            views: [dragHandle, statusLabel, transcriptView, inputScroll, errorLabel, footer, actionRow, secondaryRow]
        )
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            dragHandle.heightAnchor.constraint(equalToConstant: 24),
            dragHandle.widthAnchor.constraint(equalTo: stack.widthAnchor),
            transcriptView.heightAnchor.constraint(equalToConstant: 235),
            transcriptView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            inputScroll.heightAnchor.constraint(equalToConstant: 92),
            inputScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            errorLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            actionRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            secondaryRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private func position(near petBounds: CGRect) {
        let screenMappings = NSScreen.screens.compactMap { screen -> (
            screen: NSScreen,
            quartzBounds: CGRect
        )? in
            guard let number = screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")
            ] as? NSNumber else {
                return nil
            }
            return (
                screen,
                CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
            )
        }
        let intersectingMappings = screenMappings.filter {
            $0.quartzBounds.intersects(petBounds)
        }
        let mapping = intersectingMappings.max {
            let left = $0.quartzBounds.intersection(petBounds)
            let right = $1.quartzBounds.intersection(petBounds)
            return left.width * left.height < right.width * right.height
        } ?? screenMappings.first(where: { $0.screen === NSScreen.main })
            ?? screenMappings.first

        let screen = mapping?.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let appKitPetBounds = mapping.map {
            ScreenCoordinateMapper.appKitRect(
                quartzRect: petBounds,
                quartzScreenBounds: $0.quartzBounds,
                appKitScreenFrame: $0.screen.frame
            )
        } ?? petBounds
        let origin = ComposerPanelPlacement.origin(
            panelSize: frame.size,
            petBounds: appKitPetBounds,
            visibleFrame: screen.visibleFrame
        )
        setFrameOrigin(origin)
    }

    private func installOutsideMonitors() {
        removeOutsideMonitors()
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in self?.close()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            guard let self else { return event }
            if !self.frame.contains(NSEvent.mouseLocation) { self.close() }
            return event
        }
    }

    private func removeOutsideMonitors() {
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        outsideMonitor = nil
        localMonitor = nil
    }

    private func updateCounter() {
        counterLabel.stringValue =
            "\(textView.string.count) / \(characterLimit) · Enter 发送 · Shift/⌥ Enter 换行"
        counterLabel.textColor = textView.string.count > characterLimit ? .systemRed : .secondaryLabelColor
    }

    private func setStatus(_ status: String) {
        statusLabel.stringValue = status
        statusLabel.isHidden = status.isEmpty
    }

    private func scheduleStreamingRender() {
        guard streamingRenderWorkItem == nil else { return }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.streamingRenderWorkItem = nil
            self.transcriptView.updateLastAssistant(
                content: self.assistantBuffer.renderableContent,
                isStreaming: true
            )
        }
        streamingRenderWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50), execute: workItem)
    }

    private func cancelStreamingRender() {
        streamingRenderWorkItem?.cancel()
        streamingRenderWorkItem = nil
    }

    private func submit() {
        let prompt = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if isWaitingForReply {
            showError("请等待当前回复完成")
            return
        }
        guard !prompt.isEmpty, prompt.count <= characterLimit else {
            showError(prompt.isEmpty ? "请输入任务内容" : "内容超过 \(characterLimit) 个字符")
            return
        }
        appendUserMessage(prompt)
        textView.string = ""
        errorLabel.stringValue = ""
        updateCounter()
        setBusy(true, status: "正在连接 Codex…")
        onSubmit?(prompt)
    }

    @objc private func submitAction() { submit() }
    @objc private func newConversationAction() {
        resetConversation()
        onNewConversation?()
    }
    @objc private func clearHistoryAction() {
        onClearHistory?()
        clearHistoryPreservingDraft()
    }
    @objc private func openCodexAction() { onOpenCodex?() }
    @objc private func originalAction() { onOriginalMenu?() }
    @objc private func settingsAction() { onSettings?() }

    @objc private func promptAction(_ sender: NSButton) {
        let menu = NSMenu()
        [
            "总结当前项目并给出下一步建议",
            "检查当前任务是否有阻塞或失败",
            "审查最近的代码改动并给出风险"
        ].forEach { prompt in
            let item = NSMenuItem(title: prompt, action: #selector(selectPrompt(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = prompt
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc private func selectPrompt(_ sender: NSMenuItem) {
        textView.string = sender.representedObject as? String ?? ""
        updateCounter()
        makeFirstResponder(textView)
    }

    private func appendUserMessage(_ message: String) {
        transcriptMessages.append(TranscriptMessage(role: .user, content: message))
        renderTranscript()
    }

    private func appendSystemMessage(_ message: String) {
        transcriptMessages.append(TranscriptMessage(role: .system, content: message))
        renderTranscript()
    }

    private func renderTranscript() {
        transcriptView.render(transcriptMessages.map { message in
            let role: String
            switch message.role {
            case .user: role = "user"
            case .assistant: role = "assistant"
            case .system: role = "system"
            }
            return MarkdownTranscriptEntry(role: role, content: message.content)
        })
    }
}

extension QuickComposerPanel: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) {
        updateCounter()
    }
}

final class PetRightClickInterceptor {
    private let tracker: CodexPetWindowTracker
    private let lock = NSLock()
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var swallowMouseUp = false
    private var bypassEvents = 0
    private(set) var lastClickPoint = CGPoint.zero

    var onPetRightClick: ((CGRect) -> Void)?

    init(tracker: CodexPetWindowTracker) {
        self.tracker = tracker
    }

    func start() -> Bool {
        guard eventTap == nil else { return true }
        let mask = (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.rightMouseUp.rawValue)
            | (1 << CGEventType.tapDisabledByTimeout.rawValue)
            | (1 << CGEventType.tapDisabledByUserInput.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let interceptor = Unmanaged<PetRightClickInterceptor>.fromOpaque(refcon).takeUnretainedValue()
            return interceptor.handle(type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }
        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        eventTap = nil
        runLoopSource = nil
    }

    func replayOriginalMenu() {
        lock.lock()
        bypassEvents = 2
        let point = lastClickPoint
        lock.unlock()
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(mouseEventSource: source, mouseType: .rightMouseDown, mouseCursorPosition: point, mouseButton: .right)
        let up = CGEvent(mouseEventSource: source, mouseType: .rightMouseUp, mouseCursorPosition: point, mouseButton: .right)
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            companionLogger.warning("Pet event tap re-enabled")
            return Unmanaged.passUnretained(event)
        }
        lock.lock()
        if bypassEvents > 0 {
            bypassEvents -= 1
            lock.unlock()
            return Unmanaged.passUnretained(event)
        }
        lock.unlock()

        if type == .rightMouseUp, swallowMouseUp {
            swallowMouseUp = false
            return nil
        }
        guard type == .rightMouseDown, let bounds = tracker.petBounds else {
            return Unmanaged.passUnretained(event)
        }
        let point = event.location
        guard bounds.contains(point) else { return Unmanaged.passUnretained(event) }
        lastClickPoint = point
        swallowMouseUp = true
        DispatchQueue.main.async { [weak self] in self?.onPetRightClick?(bounds) }
        return nil
    }
}

@MainActor
final class PetCompanionController: ObservableObject {
    @Published var enabled: Bool
    @Published var permissionGranted = AXIsProcessTrusted()
    @Published var codexRunning = false
    @Published var petDetected = false
    @Published var statusMessage = "尚未启动"
    @Published var installedPets: [String] = []
    @Published var selectedPetID: String?

    private var settings: CompanionSettings
    private let settingsStore = CompanionSettingsStore()
    private let tracker = CodexPetWindowTracker()
    private let bridge = CodexDeepLinkBridge()
    private let chatSession = CodexChatSession()
    private lazy var interceptor = PetRightClickInterceptor(tracker: tracker)
    private let composer = QuickComposerPanel()
    private var statusTimer: Timer?

    init() {
        settings = settingsStore.load()
        enabled = settings.enabled
        wireActions()
        applyState()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshStatus() }
        }
    }

    deinit {
        statusTimer?.invalidate()
        tracker.stop()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        settings.enabled = value
        persist()
        applyState()
    }

    func requestAccessibilityPermission() {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        permissionGranted = AXIsProcessTrusted()
        applyState()
    }

    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    func openPetDirectory() {
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/pets", isDirectory: true)
        NSWorkspace.shared.open(directory)
    }

    func openCodex() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") else {
            statusMessage = "未找到 Codex 应用"
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }

    private func wireActions() {
        interceptor.onPetRightClick = { [weak self] bounds in
            guard let self else { return }
            self.composer.present(
                near: bounds,
                characterLimit: self.settings.promptCharacterLimit,
                showOriginalMenu: self.settings.showOriginalMenuAction
            )
        }
        composer.onSubmit = { [weak self] prompt in
            self?.chatSession.send(prompt)
        }
        composer.onNewConversation = { [weak self] in
            self?.chatSession.reset()
            self?.statusMessage = "已新建咩咩迷你对话"
        }
        composer.onClearHistory = { [weak self] in
            self?.chatSession.reset()
            self?.statusMessage = "历史消息与对话上下文已清空"
        }
        composer.onOpenCodex = { [weak self] in
            do {
                try self?.bridge.openBlank()
                self?.statusMessage = "已打开空白 Codex 对话"
            } catch {
                self?.statusMessage = error.localizedDescription
            }
        }
        composer.onOriginalMenu = { [weak self] in
            self?.composer.close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                self?.interceptor.replayOriginalMenu()
            }
        }
        composer.onSettings = { [weak self] in
            self?.composer.close()
            self?.statusMessage = "请在菜单栏 Watchmate for Codex 中调整咩咩设置"
        }
        chatSession.onAssistantMessageStarted = { [weak self] in
            self?.composer.beginAssistantMessage()
        }
        chatSession.onAssistantDelta = { [weak self] delta in
            self?.composer.appendAssistantDelta(delta)
        }
        chatSession.onTurnCompleted = { [weak self] in
            self?.composer.completeAssistantMessage()
            self?.statusMessage = "咩咩迷你对话回复完成"
        }
        chatSession.onStateChanged = { [weak self] status, busy in
            self?.composer.setBusy(busy, status: status)
            self?.statusMessage = status
        }
        chatSession.onError = { [weak self] message in
            self?.composer.showError(message)
            self?.statusMessage = message
        }
    }

    private func applyState() {
        permissionGranted = AXIsProcessTrusted()
        if !enabled {
            interceptor.stop()
            tracker.stop()
            statusMessage = "增强入口已暂停，官方宠物不受影响"
            return
        }
        tracker.start()
        guard permissionGranted else {
            interceptor.stop()
            statusMessage = "需要辅助功能权限；未授权时所有右键都会放行"
            return
        }
        statusMessage = interceptor.start()
            ? "正在监测咩咩；识别不确定时自动放行"
            : "无法启动右键监听，请重新授权辅助功能"
    }

    private func refreshStatus() {
        let trusted = AXIsProcessTrusted()
        if trusted != permissionGranted {
            permissionGranted = trusted
            applyState()
        }
        codexRunning = tracker.isCodexRunning
        petDetected = tracker.petBounds != nil
        refreshPetCatalog()
    }

    private func refreshPetCatalog() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let petsRoot = home.appendingPathComponent(".codex/pets", isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: petsRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        installedPets = folders.compactMap { folder in
            guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("pet.json").path) else {
                return nil
            }
            return folder.lastPathComponent
        }.sorted()
        let config = home.appendingPathComponent(".codex/config.toml")
        if let contents = try? String(contentsOf: config, encoding: .utf8),
           let line = contents.split(separator: "\n").first(where: { $0.contains("selected-avatar-id") }),
           let quoted = line.split(separator: "\"").dropFirst().first {
            selectedPetID = String(quoted).replacingOccurrences(of: "custom:", with: "")
        } else {
            selectedPetID = nil
        }
    }

    private func persist() {
        do {
            try settingsStore.save(settings)
        } catch {
            statusMessage = "保存咩咩设置失败"
        }
    }
}
