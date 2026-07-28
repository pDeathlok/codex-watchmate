import AppKit
import Foundation

enum MarkdownTextRenderer {
    private enum ListKind {
        case ordered
        case unordered
    }

    private struct BlockContext: Equatable {
        let identity: Int
        let headingLevel: Int?
        let codeLanguage: String?
        let isCodeBlock: Bool
        let isThematicBreak: Bool
        let quoteDepth: Int
        let listItemIdentity: Int?
        let listOrdinal: Int?
        let listKind: ListKind?
        let listDepth: Int
        let tableRow: Int?
        let tableColumn: Int?
        let isTableHeader: Bool

        init(intent: PresentationIntent?) {
            let components = intent?.components ?? []
            var blockIdentity = components.first?.identity ?? 0

            var headingLevel: Int?
            var codeLanguage: String?
            var isCodeBlock = false
            var isThematicBreak = false
            var quoteDepth = 0
            var listItemIdentity: Int?
            var listOrdinal: Int?
            var listKind: ListKind?
            var listDepth = 0
            var tableRow: Int?
            var tableColumn: Int?
            var isTableHeader = false

            for (index, component) in components.enumerated() {
                switch component.kind {
                case .header(let level):
                    headingLevel = level
                case .codeBlock(let languageHint):
                    isCodeBlock = true
                    codeLanguage = languageHint
                case .thematicBreak:
                    isThematicBreak = true
                case .blockQuote:
                    quoteDepth += 1
                case .orderedList, .unorderedList:
                    listDepth += 1
                case .listItem(let ordinal):
                    if listItemIdentity == nil {
                        listItemIdentity = component.identity
                        listOrdinal = ordinal
                        if components.indices.contains(index + 1) {
                            switch components[index + 1].kind {
                            case .orderedList:
                                listKind = .ordered
                            case .unorderedList:
                                listKind = .unordered
                            default:
                                break
                            }
                        }
                    }
                case .tableHeaderRow:
                    isTableHeader = true
                    tableRow = 0
                case .tableRow(let rowIndex):
                    tableRow = rowIndex
                case .tableCell(let columnIndex):
                    tableColumn = columnIndex
                case .paragraph, .table:
                    break
                @unknown default:
                    break
                }
            }

            if let cell = components.first(where: {
                if case .tableCell = $0.kind { return true }
                return false
            }) {
                blockIdentity = cell.identity
            }

            identity = blockIdentity
            self.headingLevel = headingLevel
            self.codeLanguage = codeLanguage
            self.isCodeBlock = isCodeBlock
            self.isThematicBreak = isThematicBreak
            self.quoteDepth = quoteDepth
            self.listItemIdentity = listItemIdentity
            self.listOrdinal = listOrdinal
            self.listKind = listKind
            self.listDepth = listDepth
            self.tableRow = tableRow
            self.tableColumn = tableColumn
            self.isTableHeader = isTableHeader
        }
    }

    static func render(
        _ markdown: String,
        baseFont: NSFont = .systemFont(ofSize: 13),
        textColor: NSColor = .labelColor
    ) -> NSAttributedString {
        let source = normalizeTaskLists(in: markdown)
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: source, options: options) else {
            return fallback(markdown, baseFont: baseFont, textColor: textColor)
        }

        let output = NSMutableAttributedString()
        var currentContext: BlockContext?
        var currentStyle: NSParagraphStyle?
        var seenListItems = Set<Int>()
        var activeTableRow: Int?

        for run in parsed.runs {
            let context = BlockContext(intent: run.presentationIntent)
            if currentContext?.identity != context.identity {
                beginBlock(
                    context,
                    previous: currentContext,
                    activeTableRow: &activeTableRow,
                    seenListItems: &seenListItems,
                    output: output,
                    baseFont: baseFont,
                    textColor: textColor
                )
                currentContext = context
                currentStyle = paragraphStyle(for: context)
            }

            guard !context.isThematicBreak else { continue }
            appendRun(
                parsed,
                run: run,
                context: context,
                paragraphStyle: currentStyle ?? paragraphStyle(for: context),
                output: output,
                baseFont: baseFont,
                textColor: textColor
            )
        }

        if output.length == 0, !markdown.isEmpty {
            return fallback(markdown, baseFont: baseFont, textColor: textColor)
        }
        return output
    }

    private static func beginBlock(
        _ context: BlockContext,
        previous: BlockContext?,
        activeTableRow: inout Int?,
        seenListItems: inout Set<Int>,
        output: NSMutableAttributedString,
        baseFont: NSFont,
        textColor: NSColor
    ) {
        let style = paragraphStyle(for: context)

        if context.isThematicBreak {
            appendBlockBoundary(to: output)
            output.append(NSAttributedString(
                string: "────────────────────────\n",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 10),
                    .foregroundColor: NSColor.separatorColor,
                    .paragraphStyle: style
                ]
            ))
            activeTableRow = nil
            return
        }

        if let row = context.tableRow, context.tableColumn != nil {
            if let activeTableRow {
                if activeTableRow == row {
                    output.append(NSAttributedString(
                        string: "  │  ",
                        attributes: tableSeparatorAttributes(style: style)
                    ))
                } else {
                    appendBlockBoundary(to: output)
                }
            } else {
                appendBlockBoundary(to: output)
            }
            activeTableRow = row
        } else {
            if previous != nil {
                appendBlockBoundary(to: output)
            }
            activeTableRow = nil
        }

        if context.quoteDepth > 0 {
            output.append(NSAttributedString(
                string: String(repeating: "▌ ", count: context.quoteDepth),
                attributes: [
                    .font: baseFont,
                    .foregroundColor: NSColor.systemTeal,
                    .paragraphStyle: style
                ]
            ))
        }

        if let listItemIdentity = context.listItemIdentity,
           !seenListItems.contains(listItemIdentity) {
            seenListItems.insert(listItemIdentity)
            let marker: String
            switch context.listKind {
            case .ordered:
                marker = "\(context.listOrdinal ?? 1)."
            case .unordered, .none:
                marker = "•"
            }
            output.append(NSAttributedString(
                string: "\(marker) ",
                attributes: [
                    .font: NSFont.systemFont(ofSize: baseFont.pointSize, weight: .semibold),
                    .foregroundColor: NSColor.systemTeal,
                    .paragraphStyle: style
                ]
            ))
        }

    }

    private static func appendRun(
        _ parsed: AttributedString,
        run: AttributedString.Runs.Run,
        context: BlockContext,
        paragraphStyle: NSParagraphStyle,
        output: NSMutableAttributedString,
        baseFont: NSFont,
        textColor: NSColor
    ) {
        let text = String(parsed[run.range].characters)
        var font = blockFont(for: context, baseFont: baseFont)
        var foregroundColor = context.quoteDepth > 0 ? NSColor.secondaryLabelColor : textColor

        if let intent = run.inlinePresentationIntent {
            if intent.contains(.code) {
                font = .monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
                foregroundColor = .systemPink
            } else {
                var traits: NSFontTraitMask = []
                if intent.contains(.stronglyEmphasized) { traits.insert(.boldFontMask) }
                if intent.contains(.emphasized) { traits.insert(.italicFontMask) }
                if !traits.isEmpty {
                    font = NSFontManager.shared.convert(font, toHaveTrait: traits)
                }
            }
        }

        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: foregroundColor,
            .paragraphStyle: paragraphStyle
        ]
        if run.inlinePresentationIntent?.contains(.code) == true {
            attributes[.backgroundColor] = NSColor.quaternaryLabelColor.withAlphaComponent(0.16)
        }
        if context.tableColumn != nil {
            attributes[.backgroundColor] = NSColor.controlBackgroundColor
        }
        if run.inlinePresentationIntent?.contains(.strikethrough) == true {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        if let link = run.link {
            attributes[.link] = link
            attributes[.foregroundColor] = NSColor.linkColor
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        output.append(NSAttributedString(string: text, attributes: attributes))
    }

    private static func blockFont(for context: BlockContext, baseFont: NSFont) -> NSFont {
        if context.isCodeBlock {
            return .monospacedSystemFont(ofSize: 12, weight: .regular)
        }
        if let level = context.headingLevel {
            switch level {
            case 1: return .systemFont(ofSize: 19, weight: .bold)
            case 2: return .systemFont(ofSize: 17, weight: .bold)
            case 3: return .systemFont(ofSize: 15, weight: .semibold)
            default: return .systemFont(ofSize: 13.5, weight: .semibold)
            }
        }
        if context.isTableHeader {
            return .monospacedSystemFont(ofSize: 11.5, weight: .semibold)
        }
        if context.tableColumn != nil {
            return .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        }
        return baseFont
    }

    private static func paragraphStyle(for context: BlockContext) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = context.isCodeBlock ? 3 : 2
        style.paragraphSpacing = context.headingLevel != nil ? 7 : 5

        if context.listItemIdentity != nil {
            let nesting = max(1, context.listDepth)
            let baseIndent = CGFloat((nesting - 1) * 18 + context.quoteDepth * 12)
            style.firstLineHeadIndent = baseIndent + 4
            style.headIndent = baseIndent + 23
            style.tailIndent = -6
        } else if context.quoteDepth > 0 {
            style.firstLineHeadIndent = CGFloat(context.quoteDepth * 9)
            style.headIndent = CGFloat(context.quoteDepth * 9)
            style.tailIndent = -8
        }

        if context.tableColumn != nil {
            style.firstLineHeadIndent = 6
            style.headIndent = 6
            style.tailIndent = -6
            style.paragraphSpacing = 2
        }

        if context.isCodeBlock {
            let block = NSTextBlock()
            block.backgroundColor = NSColor.controlBackgroundColor
            block.setContentWidth(100, type: .percentageValueType)
            block.setBorderColor(NSColor.separatorColor)
            block.setWidth(1, type: .absoluteValueType, for: .border)
            block.setWidth(9, type: .absoluteValueType, for: .padding)
            block.setWidth(5, type: .absoluteValueType, for: .margin)
            style.textBlocks = [block]
            style.paragraphSpacing = 8
        }
        return style
    }

    private static func tableSeparatorAttributes(style: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
            .backgroundColor: NSColor.controlBackgroundColor,
            .paragraphStyle: style
        ]
    }

    private static func appendBlockBoundary(to output: NSMutableAttributedString) {
        guard output.length > 0, !output.string.hasSuffix("\n") else { return }
        output.append(NSAttributedString(string: "\n"))
    }

    private static func normalizeTaskLists(in markdown: String) -> String {
        markdown
            .components(separatedBy: .newlines)
            .map { line in
                let leading = line.prefix(while: { $0 == " " || $0 == "\t" })
                let body = line.dropFirst(leading.count)
                if body.lowercased().hasPrefix("- [x] ") {
                    return leading + "- ☑ " + body.dropFirst(6)
                }
                if body.hasPrefix("- [ ] ") {
                    return leading + "- ☐ " + body.dropFirst(6)
                }
                return line[...]
            }
            .map(String.init)
            .joined(separator: "\n")
    }

    private static func fallback(
        _ markdown: String,
        baseFont: NSFont,
        textColor: NSColor
    ) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        style.paragraphSpacing = 5
        return NSAttributedString(
            string: markdown,
            attributes: [
                .font: baseFont,
                .foregroundColor: textColor,
                .paragraphStyle: style
            ]
        )
    }
}
