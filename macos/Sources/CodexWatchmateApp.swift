import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

struct UsageWindow: Codable, Identifiable {
    var id: String { "\(name)-\(windowMinutes)" }
    let name: String
    let windowMinutes: Int
    let usedPercent: Double
    let remainingPercent: Double
    let resetsAtLocal: String?

    enum CodingKeys: String, CodingKey {
        case name
        case windowMinutes = "window_minutes"
        case usedPercent = "used_percent"
        case remainingPercent = "remaining_percent"
        case resetsAtLocal = "resets_at_local"
    }
}

struct UsageSnapshot: Codable {
    let available: Bool
    let windows: [UsageWindow]?
}

struct ThreadTask: Codable, Identifiable {
    let id: String
    let title: String
    let cwd: String
    let status: String
    let note: String?
    let updatedAt: String?
    let tokensUsed: Int
    let estimated: Bool

    enum CodingKeys: String, CodingKey {
        case id, title, cwd, status, note, estimated
        case updatedAt = "updated_at"
        case tokensUsed = "tokens_used"
    }
}

struct TaskSnapshot: Codable {
    let available: Bool
    let threads: [ThreadTask]?
}

struct PulseAlert: Codable, Identifiable {
    var id: String { "\(level)-\(message)" }
    let level: String
    let message: String
}

struct Dashboard: Codable {
    let generatedAt: String
    let summary: String
    let alerts: [PulseAlert]
    let usage: UsageSnapshot
    let tasks: TaskSnapshot

    enum CodingKeys: String, CodingKey {
        case generatedAt = "generated_at"
        case summary, alerts, usage, tasks
    }
}

enum PulseError: LocalizedError {
    case resourceMissing
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .resourceMissing:
            return "应用资源中缺少状态读取脚本"
        case .commandFailed(let message):
            return message.isEmpty ? "无法读取 Codex 状态" : message
        }
    }
}

@MainActor
final class PulseModel: ObservableObject {
    @Published var dashboard: Dashboard?
    @Published var errorMessage: String?
    @Published var isRefreshing = false
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    private var timer: Timer?
    private var previousStatuses: [String: String] = [:]
    private var didLoadOnce = false

    var menuTitle: String {
        guard let windows = dashboard?.usage.windows, !windows.isEmpty else { return "—" }
        let remaining = windows.map(\.remainingPercent).min() ?? 0
        return "\(Int(remaining.rounded()))%"
    }

    var menuSymbol: String {
        if errorMessage != nil { return "exclamationmark.triangle.fill" }
        if !(dashboard?.alerts.isEmpty ?? true) { return "exclamationmark.circle.fill" }
        if dashboard?.tasks.threads?.contains(where: { $0.status == "running" }) == true {
            return "bolt.circle.fill"
        }
        return "gauge.with.dots.needle.50percent"
    }

    init() {
        requestNotificationPermission()
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    deinit {
        timer?.invalidate()
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let next = try await Self.loadDashboard()
            sendNotifications(for: next)
            dashboard = next
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
            errorMessage = nil
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            errorMessage = "登录启动设置失败：\(error.localizedDescription)"
        }
    }

    private static func loadDashboard() async throws -> Dashboard {
        try await Task.detached(priority: .utility) {
            guard let scriptURL = Bundle.main.url(forResource: "server", withExtension: "py") else {
                throw PulseError.resourceMissing
            }
            let process = Process()
            let stdout = Pipe()
            let stderr = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [scriptURL.path, "--snapshot", "--limit", "8"]
            process.standardOutput = stdout
            process.standardError = stderr
            var environment = ProcessInfo.processInfo.environment
            environment["CODEX_HOME"] = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".codex").path
            environment["PYTHONDONTWRITEBYTECODE"] = "1"
            process.environment = environment
            try process.run()
            process.waitUntilExit()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            let errorData = stderr.fileHandleForReading.readDataToEndOfFile()
            guard process.terminationStatus == 0 else {
                throw PulseError.commandFailed(String(data: errorData, encoding: .utf8) ?? "")
            }
            return try JSONDecoder().decode(Dashboard.self, from: data)
        }.value
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func sendNotifications(for next: Dashboard) {
        let threads = next.tasks.threads ?? []
        let current = Dictionary(uniqueKeysWithValues: threads.map { ($0.id, $0.status) })
        defer {
            previousStatuses = current
            didLoadOnce = true
        }
        guard didLoadOnce else { return }

        for task in threads {
            guard let previous = previousStatuses[task.id], previous != task.status else { continue }
            switch task.status {
            case "completed":
                notify(title: "Codex 任务完成", body: task.title, sound: false)
            case "failed":
                notify(title: "Codex 任务失败", body: task.title, sound: true)
            case "possibly_stuck":
                notify(title: "Codex 任务可能卡住", body: task.title, sound: true)
            default:
                break
            }
        }
    }

    private func notify(title: String, body: String, sound: Bool) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

struct UsageRow: View {
    let window: UsageWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(window.name).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("剩余 \(Int(window.remainingPercent.rounded()))%")
                    .font(.caption.weight(.semibold))
            }
            ProgressView(value: window.remainingPercent, total: 100)
                .tint(window.remainingPercent <= 20 ? .red : .teal)
            if let reset = window.resetsAtLocal {
                Text("重置：\(Self.friendlyDate(reset))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private static func friendlyDate(_ raw: String) -> String {
        let parser = ISO8601DateFormatter()
        guard let date = parser.date(from: raw) else { return raw }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }
}

struct TaskRow: View {
    let task: ThreadTask

    private var color: Color {
        switch task.status {
        case "running": return .blue
        case "completed": return .green
        case "failed": return .red
        case "possibly_stuck": return .orange
        default: return .secondary
        }
    }

    private var label: String {
        switch task.status {
        case "running": return "执行中"
        case "completed": return "已完成"
        case "failed": return "失败"
        case "possibly_stuck": return "可能卡住"
        default: return task.status
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Circle().fill(color).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).lineLimit(1).font(.callout.weight(.medium))
                HStack(spacing: 6) {
                    Text(label).foregroundStyle(color)
                    Text(URL(fileURLWithPath: task.cwd).lastPathComponent)
                    Text(Self.compactTokens(task.tokensUsed))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                if let note = task.note {
                    Text(note).font(.caption2).foregroundStyle(.orange).lineLimit(1)
                }
            }
            Spacer()
        }
    }

    private static func compactTokens(_ value: Int) -> String {
        if value >= 1_000_000 { return String(format: "%.1fM tokens", Double(value) / 1_000_000) }
        if value >= 1_000 { return String(format: "%.0fK tokens", Double(value) / 1_000) }
        return "\(value) tokens"
    }
}

struct PulsePanel: View {
    @ObservedObject var model: PulseModel
    @ObservedObject var companion: PetCompanionController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Watchmate for Codex").font(.headline)
                    Text(model.dashboard?.summary ?? "正在读取本地状态…")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.isRefreshing { ProgressView().controlSize(.small) }
            }

            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
            }

            if let alerts = model.dashboard?.alerts, !alerts.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(alerts.prefix(3)) { alert in
                        Label(alert.message, systemImage: "exclamationmark.circle.fill")
                            .font(.caption).foregroundStyle(alert.level == "high" ? .red : .orange)
                    }
                }
            }

            if let windows = model.dashboard?.usage.windows, !windows.isEmpty {
                GroupBox("剩余用量") {
                    VStack(spacing: 10) {
                        ForEach(windows) { UsageRow(window: $0) }
                    }.padding(.top, 3)
                }
            }

            GroupBox("最近任务") {
                VStack(spacing: 8) {
                    let threads = model.dashboard?.tasks.threads ?? []
                    if threads.isEmpty {
                        Text("暂无可显示任务").font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(threads.prefix(6)) { TaskRow(task: $0) }
                    }
                }.padding(.top, 3)
            }

            GroupBox("自定义宠物 · 咩咩") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(
                            companion.installedPets.contains("miemie") ? "咩咩已安装" : "未检测到咩咩",
                            systemImage: companion.installedPets.contains("miemie") ? "checkmark.circle.fill" : "questionmark.circle"
                        )
                        .foregroundStyle(companion.installedPets.contains("miemie") ? .green : .orange)
                        Spacer()
                        if companion.selectedPetID == "miemie" {
                            Text("当前使用").font(.caption).foregroundStyle(.secondary)
                        }
                    }

                    Toggle("启用宠物右键增强", isOn: Binding(
                        get: { companion.enabled },
                        set: { companion.setEnabled($0) }
                    ))

                    Label("迷你对话使用本机 Codex 登录，并固定为只读模式", systemImage: "bubble.left.and.bubble.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        Circle()
                            .fill(companion.petDetected ? Color.green : (companion.codexRunning ? Color.orange : Color.secondary))
                            .frame(width: 8, height: 8)
                        Text(companion.statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    if !companion.permissionGranted {
                        HStack {
                            Button("授予辅助功能权限") { companion.requestAccessibilityPermission() }
                            Button("打开系统设置") { companion.openAccessibilitySettings() }
                        }
                    }

                    HStack {
                        Button("打开宠物目录") { companion.openPetDirectory() }
                        Button("打开 Codex") { companion.openCodex() }
                        Spacer()
                    }
                }
                .padding(.top, 3)
            }

            Divider()
            HStack {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(model.isRefreshing)

                Toggle("登录时启动", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.checkbox)
                .font(.caption)

                Spacer()
                Button("退出") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 370)
    }
}

@main
struct CodexWatchmateApp: App {
    @StateObject private var model = PulseModel()
    @StateObject private var companion = PetCompanionController()

    var body: some Scene {
        MenuBarExtra {
            PulsePanel(model: model, companion: companion)
        } label: {
            Label(model.menuTitle, systemImage: model.menuSymbol)
        }
        .menuBarExtraStyle(.window)
    }
}
