import AppKit
import CoreGraphics
import Foundation

@main
enum CompanionCoreTests {
    static func main() throws {
        try testChineseDeepLinkEncoding()
        testOversizedMainWindowIsRejected()
        testAmbiguousPetCandidatesAreRejected()
        testUniquePetCandidateIsSelected()
        testNamedMascotEffectWins()
        testInvalidWindowGeometryIsRejectedWithoutCrashing()
        testVeryLargeFiniteGeometryIsRejectedWithoutCrashing()
        testQuartzToAppKitCoordinateConversion()
        testComposerPlacementAvoidsPet()
        testComposerPlacementFallsBackToSide()
        try testAppServerMessages()
        testAppServerStreamingEvents()
        testPromptReturnPolicy()
        testStreamingMarkdownBuffer()
        testMarkdownRendering()
        try testSettingsRoundTrip()
        print("CompanionCoreTests passed")
    }

    private static func testChineseDeepLinkEncoding() throws {
        let url = CodexDeepLinkBuilder.prefilledConversation(prompt: "检查任务\n继续执行", limit: 4_000)
        require(url != nil, "Chinese prompt should produce a deep link")
        let components = URLComponents(url: url!, resolvingAgainstBaseURL: false)
        require(components?.queryItems?.first?.value == "检查任务\n继续执行", "Prompt should round-trip exactly")
        require(CodexDeepLinkBuilder.prefilledConversation(prompt: "12345", limit: 4) == nil, "Long prompt should fail")
    }

    private static func testOversizedMainWindowIsRejected() {
        let main = PetWindowCandidate(
            windowID: 1,
            bounds: CGRect(x: 0, y: 0, width: 1_200, height: 800),
            layer: 0,
            alpha: 1,
            title: "Codex"
        )
        require(PetWindowSelector.select([main]) == nil, "Main window must never be selected as a pet")
    }

    private static func testAmbiguousPetCandidatesAreRejected() {
        let first = PetWindowCandidate(
            windowID: 2,
            bounds: CGRect(x: 20, y: 20, width: 220, height: 260),
            layer: 2,
            alpha: 0.99,
            title: ""
        )
        let second = PetWindowCandidate(
            windowID: 3,
            bounds: CGRect(x: 300, y: 20, width: 220, height: 260),
            layer: 2,
            alpha: 0.99,
            title: ""
        )
        require(PetWindowSelector.select([first, second]) == nil, "Ambiguous pet windows must fail open")
    }

    private static func testUniquePetCandidateIsSelected() {
        let pet = PetWindowCandidate(
            windowID: 4,
            bounds: CGRect(x: 20, y: 20, width: 220, height: 260),
            layer: 3,
            alpha: 0.92,
            title: ""
        )
        let weak = PetWindowCandidate(
            windowID: 5,
            bounds: CGRect(x: 500, y: 20, width: 480, height: 600),
            layer: 0,
            alpha: 1,
            title: "Untitled"
        )
        require(PetWindowSelector.select([pet, weak])?.windowID == 4, "Strong unique pet candidate should win")
    }

    private static func testNamedMascotEffectWins() {
        let composition = PetWindowCandidate(
            windowID: 6,
            bounds: CGRect(x: 900, y: -40, width: 768, height: 912),
            layer: 3,
            alpha: 1,
            title: "Codex Pet Composition Surface"
        )
        let effect = PetWindowCandidate(
            windowID: 7,
            bounds: CGRect(x: 1_190, y: 140, width: 243, height: 253),
            layer: 2,
            alpha: 1,
            title: "Codex Pet Mascot Effect"
        )
        require(PetWindowSelector.select([composition, effect])?.windowID == 7, "Named mascot surface should win")
    }

    private static func testInvalidWindowGeometryIsRejectedWithoutCrashing() {
        let invalidCandidates = [
            PetWindowCandidate(
                windowID: 8,
                bounds: CGRect(x: CGFloat.nan, y: 20, width: 220, height: 260),
                layer: 3,
                alpha: 1,
                title: ""
            ),
            PetWindowCandidate(
                windowID: 9,
                bounds: CGRect(x: 20, y: CGFloat.infinity, width: 220, height: 260),
                layer: 3,
                alpha: 1,
                title: ""
            ),
            PetWindowCandidate(
                windowID: 10,
                bounds: CGRect(x: 20, y: 20, width: -CGFloat.infinity, height: 260),
                layer: 3,
                alpha: 1,
                title: ""
            )
        ]
        require(
            PetWindowSelector.select(invalidCandidates) == nil,
            "Non-finite window geometry must be rejected without integer conversion"
        )
    }

    private static func testVeryLargeFiniteGeometryIsRejectedWithoutCrashing() {
        let candidate = PetWindowCandidate(
            windowID: 11,
            bounds: CGRect(x: CGFloat.greatestFiniteMagnitude, y: 20, width: 220, height: 260),
            layer: 3,
            alpha: 1,
            title: ""
        )
        require(
            PetWindowSelector.select([candidate]) == nil,
            "Finite geometry outside the supported pet size must not overflow"
        )
    }

    private static func testQuartzToAppKitCoordinateConversion() {
        let converted = ScreenCoordinateMapper.appKitRect(
            quartzRect: CGRect(x: 3_080, y: 200, width: 360, height: 440),
            quartzScreenBounds: CGRect(x: 2_880, y: 0, width: 2_880, height: 1_800),
            appKitScreenFrame: CGRect(x: 1_440, y: 0, width: 1_440, height: 900)
        )
        require(abs(converted.minX - 1_540) < 0.001, "Quartz X must map into the AppKit screen")
        require(abs(converted.minY - 580) < 0.001, "Quartz top-origin Y must flip into AppKit coordinates")
        require(abs(converted.width - 180) < 0.001, "Quartz width must respect display scaling")
        require(abs(converted.height - 220) < 0.001, "Quartz height must respect display scaling")
    }

    private static func testComposerPlacementAvoidsPet() {
        let panelSize = CGSize(width: 430, height: 560)
        let pet = CGRect(x: 620, y: 640, width: 180, height: 210)
        let visible = CGRect(x: 0, y: 0, width: 1_440, height: 900)
        let origin = ComposerPanelPlacement.origin(
            panelSize: panelSize,
            petBounds: pet,
            visibleFrame: visible
        )
        let panel = CGRect(origin: origin, size: panelSize)
        require(!panel.intersects(pet), "Composer panel must not overlap a pet near the top edge")
        require(visible.insetBy(dx: 8, dy: 8).contains(panel), "Composer panel must stay inside the visible screen")
        require(panel.maxY <= pet.minY - 12, "Below-pet placement should be preferred when it fits")
    }

    private static func testComposerPlacementFallsBackToSide() {
        let panelSize = CGSize(width: 430, height: 560)
        let pet = CGRect(x: 620, y: 350, width: 180, height: 200)
        let visible = CGRect(x: 0, y: 0, width: 1_440, height: 900)
        let origin = ComposerPanelPlacement.origin(
            panelSize: panelSize,
            petBounds: pet,
            visibleFrame: visible
        )
        let panel = CGRect(origin: origin, size: panelSize)
        require(!panel.intersects(pet), "Composer panel must use a side when vertical placements overlap")
        require(visible.insetBy(dx: 8, dy: 8).contains(panel), "Side placement must stay inside the visible screen")
        require(
            panel.minX >= pet.maxX + 12 || panel.maxX <= pet.minX - 12,
            "Side fallback must keep a visible gap from the pet"
        )
    }

    private static func testAppServerMessages() throws {
        let initialize = CodexAppServerProtocol.initializeRequest(id: 12)
        require(initialize["method"] as? String == "initialize", "App-server must initialize before chat")

        let thread = CodexAppServerProtocol.threadStartRequest(id: 11, cwd: "/tmp")
        let threadParams = thread["params"] as? [String: Any]
        require(threadParams?["ephemeral"] as? Bool == true, "Mini chat must not persist its thread")

        let turn = CodexAppServerProtocol.turnStartRequest(
            id: 13,
            threadID: "thr_test",
            prompt: "你好\n继续聊",
            cwd: "/tmp"
        )
        let params = turn["params"] as? [String: Any]
        let input = params?["input"] as? [[String: Any]]
        require(params?["threadId"] as? String == "thr_test", "Turn must target the current thread")
        require(input?.first?["text"] as? String == "你好\n继续聊", "Prompt must round-trip exactly")
        let sandbox = params?["sandboxPolicy"] as? [String: Any]
        require(sandbox?["type"] as? String == "readOnly", "Mini chat must remain read-only")
        require(params?["approvalPolicy"] as? String == "never", "Mini chat must not surface hidden approvals")

        let encoded = try CodexAppServerProtocol.encode(turn)
        require(encoded.last == 0x0A, "App-server transport must use JSONL")
        let decoded = CodexAppServerProtocol.decode(Data(encoded.dropLast()))
        require(decoded?["method"] as? String == "turn/start", "Encoded app-server request must decode")
    }

    private static func testAppServerStreamingEvents() {
        let delta: [String: Any] = [
            "method": "item/agentMessage/delta",
            "params": [
                "threadId": "thr_test",
                "turnId": "turn_test",
                "itemId": "item_test",
                "delta": "正在回复"
            ]
        ]
        require(
            CodexAppServerProtocol.agentDelta(in: delta) == "正在回复",
            "Agent message deltas must be extracted"
        )

        let response: [String: Any] = [
            "id": 1,
            "result": ["thread": ["id": "thr_test"]]
        ]
        require(CodexAppServerProtocol.threadID(in: response) == "thr_test", "Thread ID must be extracted")

        let completed: [String: Any] = [
            "method": "turn/completed",
            "params": [
                "threadId": "thr_test",
                "turn": [
                    "id": "turn_test",
                    "status": "completed",
                    "items": []
                ]
            ]
        ]
        require(
            CodexAppServerProtocol.turnCompletion(in: completed)?.status == "completed",
            "Turn completion must be detected"
        )
    }

    private static func testMarkdownRendering() {
        let rendered = MarkdownTextRenderer.render(
            """
            # 标题
            - **重点** 与 `code`
              - 子项
            - [x] 已完成
            > 引用内容
            [OpenAI](https://openai.com)

            | 名称 | 状态 |
            | --- | --- |
            | Markdown | 正常 |

            ```swift
            print("hello")
            ```
            """
        )
        require(rendered.string.contains("标题"), "Markdown heading text must remain visible")
        require(rendered.string.contains("• 重点 与 code"), "Markdown list and inline syntax must be rendered")
        require(rendered.string.contains("• 子项"), "Nested Markdown lists must remain structured")
        require(rendered.string.contains("• ☑ 已完成"), "Task list markers must render as readable symbols")
        require(rendered.string.contains("▌ 引用内容"), "Markdown quote must use a readable visual marker")
        require(rendered.string.contains("名称  │  状态"), "Markdown tables must use readable column separators")
        require(!rendered.string.contains("**"), "Bold Markdown markers must not remain visible")
        require(!rendered.string.contains("`code`"), "Inline code markers must not remain visible")
        require(!rendered.string.contains("```"), "Code fences must not remain visible")

        let linkRange = (rendered.string as NSString).range(of: "OpenAI")
        require(linkRange.location != NSNotFound, "Rendered link text must exist")
        let link = rendered.attribute(.link, at: linkRange.location, effectiveRange: nil) as? URL
        require(link?.absoluteString == "https://openai.com", "Markdown links must remain clickable")

        let headingRange = (rendered.string as NSString).range(of: "标题")
        let headingFont = rendered.attribute(.font, at: headingRange.location, effectiveRange: nil) as? NSFont
        require((headingFont?.pointSize ?? 0) > 13, "Markdown headings must be visually larger than body text")

        let boldRange = (rendered.string as NSString).range(of: "重点")
        let boldFont = rendered.attribute(.font, at: boldRange.location, effectiveRange: nil) as? NSFont
        require(
            boldFont?.fontDescriptor.symbolicTraits.contains(.bold) == true,
            "Strong Markdown must use a bold font trait"
        )

        let inlineCodeRange = (rendered.string as NSString).range(of: "code")
        let inlineCodeFont = rendered.attribute(.font, at: inlineCodeRange.location, effectiveRange: nil) as? NSFont
        require(
            inlineCodeFont?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true,
            "Inline code must use a monospaced font"
        )

        let codeBlockRange = (rendered.string as NSString).range(of: "print(\"hello\")")
        let codeStyle = rendered.attribute(
            .paragraphStyle,
            at: codeBlockRange.location,
            effectiveRange: nil
        ) as? NSParagraphStyle
        require(
            !(codeStyle?.textBlocks.isEmpty ?? true),
            "Fenced code blocks must use a visible block container"
        )
    }

    private static func testPromptReturnPolicy() {
        require(
            PromptReturnPolicy.action(
                hasMarkedText: true,
                shiftPressed: false,
                optionPressed: false
            ) == .passThrough,
            "Return must be passed to the active input method while text is marked"
        )
        require(
            PromptReturnPolicy.action(
                hasMarkedText: false,
                shiftPressed: true,
                optionPressed: false
            ) == .insertNewline,
            "Shift+Return must insert a newline"
        )
        require(
            PromptReturnPolicy.action(
                hasMarkedText: false,
                shiftPressed: false,
                optionPressed: true
            ) == .insertNewline,
            "Option+Return must insert a newline"
        )
        require(
            PromptReturnPolicy.action(
                hasMarkedText: false,
                shiftPressed: false,
                optionPressed: false
            ) == .submit,
            "Plain Return must submit when no input method composition is active"
        )
    }

    private static func testStreamingMarkdownBuffer() {
        var buffer = StreamingMarkdownBuffer()
        buffer.append("# 标")
        buffer.append("题\n\n- 项目")
        require(
            buffer.renderableContent == "# 标题\n\n- 项目",
            "Partial streaming Markdown must be exposed for incremental rendering"
        )
        require(buffer.characterCount == "# 标题\n\n- 项目".count, "Streaming character count must accumulate")
        require(
            buffer.complete() == "# 标题\n\n- 项目",
            "Completion must return the exact assembled Markdown"
        )
        require(
            buffer.renderableContent == "# 标题\n\n- 项目",
            "Completed Markdown must remain renderable"
        )
        buffer.append("\n- late")
        require(
            buffer.renderableContent == "# 标题\n\n- 项目",
            "Late deltas must not mutate a completed reply"
        )
        buffer.reset()
        require(buffer.renderableContent.isEmpty && buffer.content.isEmpty, "Reset must clear the reply")
    }

    private static func testSettingsRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-watchmate-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CompanionSettingsStore(baseDirectory: directory)
        var settings = CompanionSettings.defaults
        settings.enabled = false
        settings.privacyMode = "open-only"
        try store.save(settings)
        require(store.load() == settings, "Settings should round-trip")
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }
}
