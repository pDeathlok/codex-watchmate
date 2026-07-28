import CoreGraphics
import Foundation

struct CompanionSettings: Codable, Equatable {
    var schemaVersion = 1
    var enabled = true
    var rightClickAction = "quick-composer"
    var launchAtLogin = true
    var promptCharacterLimit = 4_000
    var showOriginalMenuAction = true
    var privacyMode = "prefill-in-codex"
    var enablePinnedPrompts = false
    var preferOfficialQuickChat = false

    static let defaults = CompanionSettings()
}

struct PetWindowCandidate: Equatable {
    let windowID: CGWindowID
    let bounds: CGRect
    let layer: Int
    let alpha: Double
    let title: String

    var hasValidBounds: Bool {
        let values = [
            bounds.origin.x,
            bounds.origin.y,
            bounds.width,
            bounds.height
        ]
        return values.allSatisfy { $0.isFinite && abs($0) <= 1_000_000 }
            && bounds.width > 0
            && bounds.height > 0
    }

    var deduplicationKey: String? {
        guard hasValidBounds else { return nil }
        let geometry = [
            bounds.origin.x,
            bounds.origin.y,
            bounds.width,
            bounds.height
        ].map { $0.rounded().description }
        return ([title] + geometry).joined(separator: "|")
    }

    var score: Int {
        guard hasValidBounds else { return -100 }
        let width = bounds.width
        let height = bounds.height
        let lowered = title.lowercased()
        if lowered == "codex pet mascot effect" {
            return width >= 120 && width <= 420 && height >= 120 && height <= 420 ? 100 : -100
        }
        if lowered == "codex", layer > 0, width >= 100, width <= 480, height >= 80, height <= 280 {
            return 30
        }
        guard width >= 80, height >= 80, width <= 520, height <= 620 else { return -100 }
        if ["settings", "debug", "preferences", "composition surface", "activity stack", "voice controls"].contains(where: lowered.contains) {
            return -100
        }
        var value = 0
        if title.isEmpty { value += 2 }
        if width <= 420 && height <= 520 { value += 3 }
        if width >= 120 && height >= 120 { value += 1 }
        if layer > 0 { value += 2 }
        if alpha > 0 && alpha < 1 { value += 1 }
        let ratio = width / max(height, 1)
        if ratio >= 0.45 && ratio <= 2.2 { value += 1 }
        return value
    }
}

enum PetWindowSelector {
    static func select(_ candidates: [PetWindowCandidate]) -> PetWindowCandidate? {
        let validCandidates = candidates.filter { $0.deduplicationKey != nil }
        let unique = Dictionary(grouping: validCandidates) {
            $0.deduplicationKey!
        }.compactMap { $0.value.first }
        let ranked = unique
            .filter { $0.score >= 6 }
            .sorted {
                if $0.score == $1.score { return $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
                return $0.score > $1.score
            }
        guard let first = ranked.first else { return nil }
        if ranked.count > 1, ranked[1].score == first.score { return nil }
        return first
    }
}

enum ScreenCoordinateMapper {
    static func appKitRect(
        quartzRect: CGRect,
        quartzScreenBounds: CGRect,
        appKitScreenFrame: CGRect
    ) -> CGRect {
        guard quartzScreenBounds.width > 0,
              quartzScreenBounds.height > 0,
              appKitScreenFrame.width > 0,
              appKitScreenFrame.height > 0
        else {
            return quartzRect
        }

        let scaleX = appKitScreenFrame.width / quartzScreenBounds.width
        let scaleY = appKitScreenFrame.height / quartzScreenBounds.height
        return CGRect(
            x: appKitScreenFrame.minX
                + (quartzRect.minX - quartzScreenBounds.minX) * scaleX,
            y: appKitScreenFrame.maxY
                - (quartzRect.maxY - quartzScreenBounds.minY) * scaleY,
            width: quartzRect.width * scaleX,
            height: quartzRect.height * scaleY
        )
    }
}

enum ComposerPanelPlacement {
    static func origin(
        panelSize: CGSize,
        petBounds: CGRect,
        visibleFrame: CGRect,
        gap: CGFloat = 12,
        edgeInset: CGFloat = 8
    ) -> CGPoint {
        let candidates = [
            CGPoint(
                x: petBounds.midX - panelSize.width / 2,
                y: petBounds.minY - panelSize.height - gap
            ),
            CGPoint(
                x: petBounds.midX - panelSize.width / 2,
                y: petBounds.maxY + gap
            ),
            CGPoint(
                x: petBounds.maxX + gap,
                y: petBounds.midY - panelSize.height / 2
            ),
            CGPoint(
                x: petBounds.minX - panelSize.width - gap,
                y: petBounds.midY - panelSize.height / 2
            )
        ]

        let clampedCandidates = candidates.map {
            clamped(
                $0,
                panelSize: panelSize,
                visibleFrame: visibleFrame,
                edgeInset: edgeInset
            )
        }
        if let nonOverlapping = clampedCandidates.first(where: {
            !CGRect(origin: $0, size: panelSize).intersects(petBounds)
        }) {
            return nonOverlapping
        }

        return clampedCandidates.min {
            intersectionArea(
                CGRect(origin: $0, size: panelSize),
                petBounds
            ) < intersectionArea(
                CGRect(origin: $1, size: panelSize),
                petBounds
            )
        } ?? visibleFrame.origin
    }

    private static func clamped(
        _ origin: CGPoint,
        panelSize: CGSize,
        visibleFrame: CGRect,
        edgeInset: CGFloat
    ) -> CGPoint {
        let minX = visibleFrame.minX + edgeInset
        let minY = visibleFrame.minY + edgeInset
        let maxX = max(minX, visibleFrame.maxX - edgeInset - panelSize.width)
        let maxY = max(minY, visibleFrame.maxY - edgeInset - panelSize.height)
        return CGPoint(
            x: min(max(origin.x, minX), maxX),
            y: min(max(origin.y, minY), maxY)
        )
    }

    private static func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull else { return 0 }
        return max(0, intersection.width) * max(0, intersection.height)
    }
}

enum CodexDeepLinkBuilder {
    static let blankConversation = URL(string: "codex://threads/new")!

    static func prefilledConversation(prompt: String, limit: Int) -> URL? {
        guard !prompt.isEmpty, prompt.count <= limit else { return nil }
        var components = URLComponents()
        components.scheme = "codex"
        components.host = "new"
        components.queryItems = [URLQueryItem(name: "prompt", value: prompt)]
        return components.url
    }
}

enum CodexAppServerProtocol {
    static func initializeRequest(id: Int) -> [String: Any] {
        [
            "method": "initialize",
            "id": id,
            "params": [
                "clientInfo": [
                    "name": "codex_watchmate",
                    "title": "Watchmate for Codex",
                    "version": "0.6.3"
                ]
            ]
        ]
    }

    static let initializedNotification: [String: Any] = [
        "method": "initialized",
        "params": [:]
    ]

    static func threadStartRequest(id: Int, cwd: String) -> [String: Any] {
        [
            "method": "thread/start",
            "id": id,
            "params": [
                "cwd": cwd,
                "approvalPolicy": "never",
                "sandbox": "read-only",
                "ephemeral": true,
                "developerInstructions": """
                You are the compact Codex assistant inside the Watchmate for Codex pet window.
                Reply in the user's language, keep answers concise, and preserve conversation context.
                Use standard CommonMark for structured answers: headings, lists, links, and fenced code blocks.
                Do not wrap the entire answer in a code fence and do not emit HTML for presentation.
                This surface is read-only: do not modify files and do not request approvals.
                If the user asks for changes or actions that require approval, explain that they should continue in the full Codex app.
                """
            ]
        ]
    }

    static func turnStartRequest(id: Int, threadID: String, prompt: String, cwd: String) -> [String: Any] {
        [
            "method": "turn/start",
            "id": id,
            "params": [
                "threadId": threadID,
                "cwd": cwd,
                "approvalPolicy": "never",
                "sandboxPolicy": [
                    "type": "readOnly",
                    "networkAccess": false
                ],
                "input": [[
                    "type": "text",
                    "text": prompt
                ]]
            ]
        ]
    }

    static func response(id: Any, result: [String: Any]) -> [String: Any] {
        ["id": id, "result": result]
    }

    static func unsupportedRequestResponse(id: Any) -> [String: Any] {
        [
            "id": id,
            "error": [
                "code": -32601,
                "message": "Watchmate for Codex mini chat cannot handle interactive requests"
            ]
        ]
    }

    static func encode(_ message: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: message, options: [])
        data.append(0x0A)
        return data
    }

    static func decode(_ data: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func method(in message: [String: Any]) -> String? {
        message["method"] as? String
    }

    static func agentDelta(in message: [String: Any]) -> String? {
        guard method(in: message) == "item/agentMessage/delta",
              let params = message["params"] as? [String: Any]
        else {
            return nil
        }
        return params["delta"] as? String
    }

    static func threadID(in response: [String: Any]) -> String? {
        guard let result = response["result"] as? [String: Any],
              let thread = result["thread"] as? [String: Any]
        else {
            return nil
        }
        return thread["id"] as? String
    }

    static func turnCompletion(in message: [String: Any]) -> (status: String, error: String?)? {
        guard method(in: message) == "turn/completed",
              let params = message["params"] as? [String: Any],
              let turn = params["turn"] as? [String: Any],
              let status = turn["status"] as? String
        else {
            return nil
        }
        let error = (turn["error"] as? [String: Any])?["message"] as? String
        return (status, error)
    }
}

enum PromptReturnAction: Equatable {
    case passThrough
    case submit
    case insertNewline
}

enum PromptReturnPolicy {
    static func action(
        hasMarkedText: Bool,
        shiftPressed: Bool,
        optionPressed: Bool
    ) -> PromptReturnAction {
        if hasMarkedText {
            return .passThrough
        }
        if shiftPressed || optionPressed {
            return .insertNewline
        }
        return .submit
    }
}

struct StreamingMarkdownBuffer: Equatable {
    private(set) var content = ""
    private(set) var isComplete = false

    var characterCount: Int { content.count }
    var renderableContent: String { content }

    mutating func reset() {
        content = ""
        isComplete = false
    }

    mutating func append(_ delta: String) {
        guard !delta.isEmpty, !isComplete else { return }
        content += delta
    }

    @discardableResult
    mutating func complete() -> String {
        isComplete = true
        return content
    }
}

final class CompanionSettingsStore {
    private let fileURL: URL

    init(baseDirectory: URL? = nil) {
        let root = baseDirectory ?? FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!.appendingPathComponent("CodexWatchmate", isDirectory: true)
        fileURL = root.appendingPathComponent("settings.json")
    }

    func load() -> CompanionSettings {
        guard let data = try? Data(contentsOf: fileURL),
              let settings = try? JSONDecoder().decode(CompanionSettings.self, from: data)
        else {
            return .defaults
        }
        return settings
    }

    func save(_ settings: CompanionSettings) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: fileURL, options: .atomic)
    }
}
