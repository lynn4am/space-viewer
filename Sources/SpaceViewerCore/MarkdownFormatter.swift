import Foundation

public struct MarkdownFrontmatterEntry: Sendable, Equatable {
    public let key: String
    public let value: String
    public let tags: [String]

    public init(key: String, value: String, tags: [String] = []) {
        self.key = key
        self.value = value
        self.tags = tags
    }
}

public struct MarkdownPreviewData: Sendable {
    public let fileName: String
    public let totalFileSize: UInt64
    public let bytesRead: Int
    public let frontmatter: [MarkdownFrontmatterEntry]
    public let bodyHTML: String
    public let isEmpty: Bool
    public let usedPlainTextFallback: Bool
    public let stoppedBySizeLimit: Bool
    public let hasMoreData: Bool
}

public enum MarkdownFormatter {
    public static func loadAndRender(
        url: URL,
        config: EffectivePreviewConfig
    ) throws -> MarkdownPreviewData {
        let head = try StreamReader.readHeadText(
            url: url,
            maxTotalBytes: config.maxSizeBytes
        )
        return render(
            markdown: head.text,
            fileName: url.lastPathComponent,
            totalFileSize: head.totalFileSize,
            bytesRead: head.bytesRead,
            stoppedBySizeLimit: head.stoppedBySizeLimit,
            hasMoreData: head.hasMoreData
        )
    }

    public static func render(
        markdown rawText: String,
        fileName: String,
        totalFileSize: UInt64? = nil,
        bytesRead: Int? = nil,
        stoppedBySizeLimit: Bool = false,
        hasMoreData: Bool = false
    ) -> MarkdownPreviewData {
        let normalized: String
        if rawText.utf8.contains(UInt8(ascii: "\r")) {
            normalized = rawText
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        } else {
            normalized = rawText
        }

        let byteCount = bytesRead ?? normalized.utf8.count
        let totalSize = totalFileSize ?? UInt64(byteCount)

        if normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return MarkdownPreviewData(
                fileName: fileName,
                totalFileSize: totalSize,
                bytesRead: byteCount,
                frontmatter: [],
                bodyHTML: "",
                isEmpty: true,
                usedPlainTextFallback: false,
                stoppedBySizeLimit: stoppedBySizeLimit,
                hasMoreData: hasMoreData
            )
        }

        let (frontmatter, bodySource) = extractFrontmatter(from: normalized)
        let parseInput = stoppedBySizeLimit ? closeUnclosedCodeFence(in: bodySource) : bodySource

        if parseInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return MarkdownPreviewData(
                fileName: fileName,
                totalFileSize: totalSize,
                bytesRead: byteCount,
                frontmatter: frontmatter,
                bodyHTML: "",
                isEmpty: frontmatter.isEmpty,
                usedPlainTextFallback: false,
                stoppedBySizeLimit: stoppedBySizeLimit,
                hasMoreData: hasMoreData
            )
        }

        do {
            let options = AttributedString.MarkdownParsingOptions(
                allowsExtendedAttributes: false,
                interpretedSyntax: .full,
                failurePolicy: .returnPartiallyParsedIfPossible
            )
            let attributed = try AttributedString(markdown: parseInput, options: options)
            let html = emitHTML(from: attributed)
            return MarkdownPreviewData(
                fileName: fileName,
                totalFileSize: totalSize,
                bytesRead: byteCount,
                frontmatter: frontmatter,
                bodyHTML: html,
                isEmpty: false,
                usedPlainTextFallback: false,
                stoppedBySizeLimit: stoppedBySizeLimit,
                hasMoreData: hasMoreData
            )
        } catch {
            let escaped = HTMLUtil.escape(bodySource)
            return MarkdownPreviewData(
                fileName: fileName,
                totalFileSize: totalSize,
                bytesRead: byteCount,
                frontmatter: frontmatter,
                bodyHTML: "<pre class=\"code-fallback\">\(escaped)</pre>",
                isEmpty: false,
                usedPlainTextFallback: true,
                stoppedBySizeLimit: stoppedBySizeLimit,
                hasMoreData: hasMoreData
            )
        }
    }

    // MARK: - Frontmatter Extraction

    /// Extracts leading YAML frontmatter (`---` ... `---` / `...`) if it contains valid `key: value` pairs.
    public static func extractFrontmatter(from text: String) -> ([MarkdownFrontmatterEntry], String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 3 else { return ([], text) }
        guard lines[0].trimmingCharacters(in: .whitespaces) == "---" else {
            return ([], text)
        }

        let maxFrontmatterLines = min(lines.count, 80)
        var closingIndex: Int?
        var scannedChars = 0
        for idx in 1..<maxFrontmatterLines {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                closingIndex = idx
                break
            }
            scannedChars += lines[idx].count + 1
            if scannedChars > 8192 {
                return ([], text)
            }
        }

        guard let endIdx = closingIndex, endIdx > 1 else {
            return ([], text)
        }

        let yamlLines = Array(lines[1..<endIdx])
        let entries = parseFrontmatterLines(yamlLines)
        guard !entries.isEmpty else {
            return ([], text)
        }

        let remainderStart = endIdx + 1
        let remainder: String
        if remainderStart < lines.count {
            remainder = lines[remainderStart...].joined(separator: "\n")
        } else {
            remainder = ""
        }
        return (entries, remainder)
    }

    private static func parseFrontmatterLines(_ lines: [Substring]) -> [MarkdownFrontmatterEntry] {
        var entries: [MarkdownFrontmatterEntry] = []
        var idx = 0

        while idx < lines.count {
            let rawLine = String(lines[idx])
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                idx += 1
                continue
            }

            // Top-level keys should not be indented
            if rawLine.hasPrefix(" ") || rawLine.hasPrefix("\t") {
                idx += 1
                continue
            }

            guard let colonIdx = rawLine.firstIndex(of: ":") else {
                // Non-key top-level content means this block is unlikely to be YAML frontmatter
                return []
            }

            let key = rawLine[..<colonIdx].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, isPlausibleYAMLKey(key) else {
                return []
            }

            let afterColon = rawLine[rawLine.index(after: colonIdx)...]
                .trimmingCharacters(in: .whitespaces)

            if afterColon.isEmpty || afterColon == "|" || afterColon == ">" || afterColon == "|-" || afterColon == ">-" {
                var listItems: [String] = []
                var multilineParts: [String] = []
                idx += 1
                while idx < lines.count {
                    let sub = String(lines[idx])
                    let subTrimmed = sub.trimmingCharacters(in: .whitespaces)
                    if subTrimmed.isEmpty {
                        idx += 1
                        continue
                    }
                    let isIndented = sub.hasPrefix(" ") || sub.hasPrefix("\t")
                    let isDashList = subTrimmed.hasPrefix("- ")
                    if !isIndented && !isDashList {
                        break
                    }
                    if isDashList && multilineParts.isEmpty {
                        let item = cleanYAMLScalar(String(subTrimmed.dropFirst(2)))
                        if !item.isEmpty {
                            listItems.append(item)
                        }
                    } else {
                        multilineParts.append(subTrimmed)
                    }
                    idx += 1
                }
                if !listItems.isEmpty {
                    entries.append(MarkdownFrontmatterEntry(key: key, value: "", tags: listItems))
                } else if !multilineParts.isEmpty {
                    entries.append(MarkdownFrontmatterEntry(key: key, value: multilineParts.joined(separator: " ")))
                }
            } else if afterColon.hasPrefix("[") && afterColon.hasSuffix("]") {
                let inner = afterColon.dropFirst().dropLast()
                let tags = inner
                    .split(separator: ",")
                    .map { cleanYAMLScalar(String($0)) }
                    .filter { !$0.isEmpty }
                if tags.isEmpty {
                    entries.append(MarkdownFrontmatterEntry(key: key, value: String(afterColon)))
                } else {
                    entries.append(MarkdownFrontmatterEntry(key: key, value: "", tags: tags))
                }
                idx += 1
            } else {
                entries.append(MarkdownFrontmatterEntry(key: key, value: cleanYAMLScalar(afterColon)))
                idx += 1
            }
        }

        return entries
    }

    private static func isPlausibleYAMLKey(_ key: String) -> Bool {
        for scalar in key.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-" || scalar == "." || scalar == " " {
                continue
            }
            return false
        }
        return true
    }

    private static func cleanYAMLScalar(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.count >= 2 {
            if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
                return String(s.dropFirst().dropLast())
            }
        }
        return s
    }

    // MARK: - Truncated Code Fence Healer

    /// If truncation cut off an open fenced code block (``` or ~~~), append a matching closing fence.
    static func closeUnclosedCodeFence(in text: String) -> String {
        var openMarker: Character?
        var openCount = 0

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            // Strip up to 3 leading spaces (CommonMark fence rule)
            var s = line[...]
            var spaces = 0
            while spaces < 3, s.first == " " {
                s = s.dropFirst()
                spaces += 1
            }
            guard let first = s.first, first == "`" || first == "~" else {
                continue
            }
            var count = 0
            var rest = s
            while rest.first == first {
                count += 1
                rest = rest.dropFirst()
            }
            guard count >= 3 else { continue }

            if let active = openMarker {
                if first == active && count >= openCount && rest.trimmingCharacters(in: .whitespaces).isEmpty {
                    openMarker = nil
                    openCount = 0
                }
            } else {
                // Backtick info strings cannot contain backticks
                if first == "`" && rest.contains("`") {
                    continue
                }
                openMarker = first
                openCount = count
            }
        }

        if let active = openMarker {
            let closing = String(repeating: active, count: openCount)
            if text.hasSuffix("\n") {
                return text + closing + "\n"
            } else {
                return text + "\n" + closing + "\n"
            }
        }
        return text
    }

    // MARK: - PresentationIntent AST Builder

    private final class BlockNode {
        let identity: Int
        let kind: PresentationIntent.Kind?
        var children: [NodeChild] = []

        init(identity: Int, kind: PresentationIntent.Kind?) {
            self.identity = identity
            self.kind = kind
        }
    }

    private struct InlineRun {
        var text: String
        let inlineIntent: InlinePresentationIntent
        let link: URL?
        let imageURL: URL?
    }

    private enum NodeChild {
        case block(BlockNode)
        case inline(InlineRun)
    }

    private static func buildTree(from attributed: AttributedString) -> BlockNode {
        let root = BlockNode(identity: -1, kind: nil)

        for run in attributed.runs {
            let text = String(attributed[run.range].characters)
            let inlineIntent = run.inlinePresentationIntent ?? []
            let inlineRun = InlineRun(
                text: text,
                inlineIntent: inlineIntent,
                link: run.link,
                imageURL: run.imageURL
            )

            let path = run.presentationIntent?.components.reversed() ?? []
            var current = root
            for component in path {
                if case .block(let existing)? = current.children.last,
                   existing.identity == component.identity {
                    current = existing
                } else {
                    let created = BlockNode(identity: component.identity, kind: component.kind)
                    current.children.append(.block(created))
                    current = created
                }
            }
            current.children.append(.inline(inlineRun))
        }

        return root
    }

    // MARK: - Semantic HTML Emitter

    private static func emitHTML(from attributed: AttributedString) -> String {
        let root = buildTree(from: attributed)
        var out = String()
        out.reserveCapacity(attributed.characters.count * 2 + 512)
        emitChildren(root.children, into: &out, insideUnorderedList: false)
        return out
    }

    private static func emitChildren(
        _ children: [NodeChild],
        into out: inout String,
        insideUnorderedList: Bool
    ) {
        var inlineBuffer: [InlineRun] = []

        func flushInlineBuffer() {
            guard !inlineBuffer.isEmpty else { return }
            emitInlineRuns(inlineBuffer, into: &out, isTopLevel: true)
            inlineBuffer.removeAll(keepingCapacity: true)
        }

        for child in children {
            switch child {
            case .inline(let run):
                inlineBuffer.append(run)
            case .block(let node):
                flushInlineBuffer()
                emitBlock(node, into: &out, insideUnorderedList: insideUnorderedList)
            }
        }
        flushInlineBuffer()
    }

    private static func emitBlock(
        _ node: BlockNode,
        into out: inout String,
        insideUnorderedList: Bool
    ) {
        guard let kind = node.kind else {
            emitChildren(node.children, into: &out, insideUnorderedList: false)
            return
        }

        switch kind {
        case .header(let level):
            let clamped = min(max(level, 1), 6)
            out.append("<h\(clamped)>")
            emitInlineRuns(collectDirectInlineRuns(node), into: &out, isTopLevel: false)
            out.append("</h\(clamped)>\n")

        case .paragraph:
            emitParagraph(node, into: &out)

        case .blockQuote:
            emitBlockQuote(node, into: &out)

        case .unorderedList:
            let hasTask = node.children.contains { child in
                if case .block(let item) = child, case .listItem = item.kind {
                    return detectTaskMarker(in: item) != nil
                }
                return false
            }
            out.append(hasTask ? "<ul class=\"task-list\">\n" : "<ul>\n")
            emitChildren(node.children, into: &out, insideUnorderedList: true)
            out.append("</ul>\n")

        case .orderedList:
            var startOrdinal = 1
            for child in node.children {
                if case .block(let item) = child, case .listItem(let ordinal) = item.kind {
                    startOrdinal = ordinal
                    break
                }
            }
            if startOrdinal != 1 {
                out.append("<ol start=\"\(startOrdinal)\">\n")
            } else {
                out.append("<ol>\n")
            }
            emitChildren(node.children, into: &out, insideUnorderedList: false)
            out.append("</ol>\n")

        case .listItem:
            emitListItem(node, into: &out, insideUnorderedList: insideUnorderedList)

        case .codeBlock(let languageHint):
            emitCodeBlock(node, languageHint: languageHint, into: &out)

        case .thematicBreak:
            out.append("<hr>\n")

        case .table(let columns):
            emitTable(node, columns: columns, into: &out)

        case .tableHeaderRow, .tableRow, .tableCell:
            // Handled inside emitTable; fallback safely if encountered standalone
            emitChildren(node.children, into: &out, insideUnorderedList: false)

        @unknown default:
            emitChildren(node.children, into: &out, insideUnorderedList: false)
        }
    }

    // MARK: - Paragraph & Standalone Image Cards

    private static func emitParagraph(_ node: BlockNode, into out: inout String) {
        let runs = collectDirectInlineRuns(node)
        guard !runs.isEmpty else { return }

        // Check if this paragraph consists exclusively of image run(s) (and optional whitespace/breaks)
        let significant = runs.filter { run in
            if run.imageURL != nil { return true }
            if run.inlineIntent.contains(.softBreak) || run.inlineIntent.contains(.lineBreak) { return false }
            return !run.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        if !significant.isEmpty && significant.allSatisfy({ $0.imageURL != nil }) {
            for imgRun in significant {
                if let url = imgRun.imageURL {
                    let alt = cleanAltText(imgRun.text)
                    emitBlockImage(urlString: url.absoluteString, alt: alt, into: &out)
                }
            }
            return
        }

        out.append("<p>")
        emitInlineRuns(runs, into: &out, isTopLevel: false)
        out.append("</p>\n")
    }

    // MARK: - Blockquote & GitHub/Obsidian Callouts

    private enum CalloutKind: String {
        case note = "NOTE"
        case tip = "TIP"
        case important = "IMPORTANT"
        case warning = "WARNING"
        case caution = "CAUTION"

        var displayTitle: String {
            switch self {
            case .note: return "Note"
            case .tip: return "Tip"
            case .important: return "Important"
            case .warning: return "Warning"
            case .caution: return "Caution"
            }
        }

        var cssSlug: String {
            rawValue.lowercased()
        }

        var svgIcon: String {
            switch self {
            case .note:
                return """
                <svg class="callout-icon" viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><line x1="12" y1="10" x2="12" y2="16"/><circle cx="12" cy="7.5" r="0.5" fill="currentColor"/></svg>
                """
            case .tip:
                return """
                <svg class="callout-icon" viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 18h6"/><path d="M10 21h4"/><path d="M12 3a6 6 0 0 0-3.5 10.87c.58.43.95 1.1.95 1.83V16h5.1v-.3c0-.73.37-1.4.95-1.83A6 6 0 0 0 12 3z"/></svg>
                """
            case .important:
                return """
                <svg class="callout-icon" viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/><line x1="12" y1="8" x2="12" y2="12"/><circle cx="12" cy="14.5" r="0.5" fill="currentColor"/></svg>
                """
            case .warning:
                return """
                <svg class="callout-icon" viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M10.29 3.86L1.82 18a2 2 0 0 0 1.71 3h16.94a2 2 0 0 0 1.71-3L13.71 3.86a2 2 0 0 0-3.42 0z"/><line x1="12" y1="9" x2="12" y2="13.5"/><circle cx="12" cy="17" r="0.5" fill="currentColor"/></svg>
                """
            case .caution:
                return """
                <svg class="callout-icon" viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="7.86 2 16.14 2 22 7.86 22 16.14 16.14 22 7.86 22 2 16.14 2 7.86 7.86 2"/><line x1="12" y1="8" x2="12" y2="13"/><circle cx="12" cy="16.5" r="0.5" fill="currentColor"/></svg>
                """
            }
        }
    }

    private static func emitBlockQuote(_ node: BlockNode, into out: inout String) {
        if let callout = extractCallout(from: node) {
            out.append("<aside class=\"callout callout-\(callout.kind.cssSlug)\">\n")
            out.append("<div class=\"callout-title\">\(callout.kind.svgIcon)<span>\(HTMLUtil.escape(callout.title))</span></div>\n")
            if !callout.firstParagraphRemainingRuns.isEmpty {
                out.append("<p>")
                emitInlineRuns(callout.firstParagraphRemainingRuns, into: &out, isTopLevel: false)
                out.append("</p>\n")
            }
            if callout.remainingBlockChildren.count > 0 {
                emitChildren(callout.remainingBlockChildren, into: &out, insideUnorderedList: false)
            }
            out.append("</aside>\n")
            return
        }

        out.append("<blockquote>\n")
        emitChildren(node.children, into: &out, insideUnorderedList: false)
        out.append("</blockquote>\n")
    }

    private struct ExtractedCallout {
        let kind: CalloutKind
        let title: String
        let firstParagraphRemainingRuns: [InlineRun]
        let remainingBlockChildren: [NodeChild]
    }

    private static func extractCallout(from quoteNode: BlockNode) -> ExtractedCallout? {
        guard let firstChild = quoteNode.children.first,
              case .block(let firstPara) = firstChild,
              case .paragraph = firstPara.kind else {
            return nil
        }

        let runs = collectDirectInlineRuns(firstPara)
        guard let firstRun = runs.first,
              firstRun.link == nil,
              firstRun.imageURL == nil,
              firstRun.inlineIntent.isEmpty else {
            return nil
        }

        let trimmed = firstRun.text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[!"), let closeBracket = trimmed.firstIndex(of: "]") else {
            return nil
        }

        let tokenStart = trimmed.index(trimmed.startIndex, offsetBy: 2)
        let rawToken = String(trimmed[tokenStart..<closeBracket]).uppercased()
        guard let kind = CalloutKind(rawValue: rawToken) else {
            return nil
        }

        let afterBracket = String(trimmed[trimmed.index(after: closeBracket)...])
            .trimmingCharacters(in: .whitespaces)
        let title = afterBracket.isEmpty ? kind.displayTitle : afterBracket

        // Drop the marker run and any single immediate soft/line break separating title from body
        var remainingRuns = Array(runs.dropFirst())
        if let next = remainingRuns.first,
           next.inlineIntent.contains(.softBreak) || next.inlineIntent.contains(.lineBreak) {
            remainingRuns.removeFirst()
        }

        let remainingChildren = Array(quoteNode.children.dropFirst())
        return ExtractedCallout(
            kind: kind,
            title: title,
            firstParagraphRemainingRuns: remainingRuns,
            remainingBlockChildren: remainingChildren
        )
    }

    // MARK: - List Items & Task Checkboxes

    private struct TaskMarker {
        let checked: Bool
        let prefixLength: Int
    }

    private static func detectTaskMarker(in listItem: BlockNode) -> TaskMarker? {
        guard case .block(let firstPara)? = listItem.children.first,
              case .paragraph = firstPara.kind,
              case .inline(let firstRun)? = firstPara.children.first,
              firstRun.link == nil,
              firstRun.imageURL == nil,
              firstRun.inlineIntent.isEmpty else {
            return nil
        }

        let s = firstRun.text
        if s.hasPrefix("[x] ") || s.hasPrefix("[X] ") {
            return TaskMarker(checked: true, prefixLength: 4)
        }
        if s.hasPrefix("[ ] ") {
            return TaskMarker(checked: false, prefixLength: 4)
        }
        if s == "[x]" || s == "[X]" {
            return TaskMarker(checked: true, prefixLength: 3)
        }
        if s == "[ ]" {
            return TaskMarker(checked: false, prefixLength: 3)
        }
        return nil
    }

    private static func emitListItem(
        _ node: BlockNode,
        into out: inout String,
        insideUnorderedList: Bool
    ) {
        if insideUnorderedList, let task = detectTaskMarker(in: node),
           case .block(let firstPara)? = node.children.first {
            let itemClass = task.checked ? "task-item is-checked" : "task-item"
            out.append("<li class=\"\(itemClass)\">")

            var runs = collectDirectInlineRuns(firstPara)
            if !runs.isEmpty {
                let remainingText = String(runs[0].text.dropFirst(task.prefixLength))
                if remainingText.isEmpty {
                    runs.removeFirst()
                } else {
                    runs[0].text = remainingText
                }
            }

            let checkboxSVG = task.checked ? Self.checkedBoxSVG : Self.uncheckedBoxSVG
            out.append("<p class=\"task-line\">\(checkboxSVG)<span class=\"task-text\">")
            emitInlineRuns(runs, into: &out, isTopLevel: false)
            out.append("</span></p>\n")

            if node.children.count > 1 {
                emitChildren(Array(node.children.dropFirst()), into: &out, insideUnorderedList: false)
            }
            out.append("</li>\n")
            return
        }

        out.append("<li>")
        emitChildren(node.children, into: &out, insideUnorderedList: false)
        out.append("</li>\n")
    }

    // MARK: - Code Blocks

    private static func emitCodeBlock(
        _ node: BlockNode,
        languageHint: String?,
        into out: inout String
    ) {
        var raw = String()
        for run in collectDirectInlineRuns(node) {
            raw.append(run.text)
        }
        if raw.hasSuffix("\n") {
            raw.removeLast()
        }

        let cleanLang = languageHint?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)

        out.append("<div class=\"code-block\">")
        if let lang = cleanLang, !lang.isEmpty {
            out.append("<div class=\"code-lang\">\(HTMLUtil.escape(lang))</div>")
        }
        out.append("<pre><code>")
        out.append(HTMLUtil.escape(raw))
        out.append("</code></pre></div>\n")
    }

    // MARK: - GFM Tables (with empty cell padding)

    private static func emitTable(
        _ node: BlockNode,
        columns: [PresentationIntent.TableColumn],
        into out: inout String
    ) {
        var headerRows: [BlockNode] = []
        var bodyRows: [BlockNode] = []

        for child in node.children {
            guard case .block(let rowNode) = child else { continue }
            switch rowNode.kind {
            case .tableHeaderRow:
                headerRows.append(rowNode)
            case .tableRow:
                bodyRows.append(rowNode)
            default:
                break
            }
        }

        let columnCount = max(columns.count, maxColumnCount(in: headerRows + bodyRows))
        guard columnCount > 0 else { return }

        out.append("<div class=\"table-wrap\"><table>\n")

        if !headerRows.isEmpty {
            out.append("<thead>\n")
            for row in headerRows {
                emitTableRow(row, tag: "th", columnCount: columnCount, columns: columns, into: &out)
            }
            out.append("</thead>\n")
        }

        if !bodyRows.isEmpty {
            out.append("<tbody>\n")
            for row in bodyRows {
                emitTableRow(row, tag: "td", columnCount: columnCount, columns: columns, into: &out)
            }
            out.append("</tbody>\n")
        }

        out.append("</table></div>\n")
    }

    private static func maxColumnCount(in rows: [BlockNode]) -> Int {
        var maxIdx = 0
        for row in rows {
            for child in row.children {
                if case .block(let cell) = child, case .tableCell(let colIdx) = cell.kind {
                    maxIdx = max(maxIdx, colIdx + 1)
                }
            }
        }
        return maxIdx
    }

    private static func emitTableRow(
        _ row: BlockNode,
        tag: String,
        columnCount: Int,
        columns: [PresentationIntent.TableColumn],
        into out: inout String
    ) {
        var cellsByColumn: [Int: BlockNode] = [:]
        for child in row.children {
            if case .block(let cell) = child, case .tableCell(let colIdx) = cell.kind {
                cellsByColumn[colIdx] = cell
            }
        }

        out.append("<tr>")
        for colIdx in 0..<columnCount {
            let alignAttr = alignmentAttribute(for: colIdx, in: columns)
            out.append("<\(tag)\(alignAttr)>")
            if let cell = cellsByColumn[colIdx] {
                emitInlineRuns(collectDirectInlineRuns(cell), into: &out, isTopLevel: false)
            }
            out.append("</\(tag)>")
        }
        out.append("</tr>\n")
    }

    private static func alignmentAttribute(
        for colIdx: Int,
        in columns: [PresentationIntent.TableColumn]
    ) -> String {
        guard colIdx < columns.count else { return "" }
        switch columns[colIdx].alignment {
        case .center:
            return " style=\"text-align:center\""
        case .right:
            return " style=\"text-align:right\""
        case .left:
            return ""
        @unknown default:
            return ""
        }
    }

    // MARK: - Inline Emitter

    private static func collectDirectInlineRuns(_ node: BlockNode) -> [InlineRun] {
        var result: [InlineRun] = []
        for child in node.children {
            if case .inline(let run) = child {
                result.append(run)
            }
        }
        return result
    }

    private static func emitInlineRuns(
        _ runs: [InlineRun],
        into out: inout String,
        isTopLevel: Bool
    ) {
        var activeLink: String? = nil

        func closeLinkIfNeeded() {
            if activeLink != nil {
                out.append("</a>")
                activeLink = nil
            }
        }

        for run in runs {
            // Top-level raw HTML blocks (comments, <hr>, centered <img> banners, etc.)
            if run.inlineIntent.contains(.blockHTML) {
                closeLinkIfNeeded()
                emitBlockHTML(run.text, into: &out)
                continue
            }

            // Manage link spans (merge adjacent runs sharing the same safe href)
            let desiredHref = run.link.flatMap { sanitizedLinkHref($0.absoluteString) }
            if desiredHref != activeLink {
                closeLinkIfNeeded()
                if let href = desiredHref {
                    out.append("<a href=\"\(HTMLUtil.escape(href))\">")
                    activeLink = href
                }
            }

            if let imageURL = run.imageURL {
                let alt = cleanAltText(run.text)
                if isTopLevel {
                    emitBlockImage(urlString: imageURL.absoluteString, alt: alt, into: &out)
                } else {
                    emitInlineImage(urlString: imageURL.absoluteString, alt: alt, into: &out)
                }
                continue
            }

            if run.inlineIntent.contains(.lineBreak) {
                out.append("<br>")
                continue
            }

            if run.inlineIntent.contains(.softBreak) {
                out.append("\n")
                continue
            }

            if run.inlineIntent.contains(.inlineHTML) {
                emitInlineHTML(run.text, into: &out)
                continue
            }

            emitFormattedText(run.text, intent: run.inlineIntent, into: &out)
        }

        closeLinkIfNeeded()
    }

    private static func emitFormattedText(
        _ text: String,
        intent: InlinePresentationIntent,
        into out: inout String
    ) {
        let escaped = HTMLUtil.escape(text)

        if intent.contains(.code) {
            out.append("<code>\(escaped)</code>")
            return
        }

        var prefix = ""
        var suffix = ""

        if intent.contains(.strikethrough) {
            prefix += "<del>"
            suffix = "</del>" + suffix
        }
        if intent.contains(.stronglyEmphasized) {
            prefix += "<strong>"
            suffix = "</strong>" + suffix
        }
        if intent.contains(.emphasized) {
            prefix += "<em>"
            suffix = "</em>" + suffix
        }

        out.append(prefix)
        out.append(escaped)
        out.append(suffix)
    }

    // MARK: - Raw HTML Handling (Safe Allowlist + Comment Strip + <img> Card Extraction)

    private static let safeInlineHTMLTags: Set<String> = [
        "br", "kbd", "sub", "sup", "mark", "del", "ins", "u", "s", "b", "i", "em", "strong", "code"
    ]

    private static func emitInlineHTML(_ raw: String, into out: inout String) {
        let stripped = stripHTMLComments(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return }

        let lowered = stripped.lowercased()
        if lowered == "<br>" || lowered == "<br/>" || lowered == "<br />" {
            out.append("<br>")
            return
        }

        if let safeTag = parseBareSafeTag(stripped) {
            out.append(safeTag)
            return
        }

        // Convert inline raw <img ...> tags into crisp inline placeholders instead of broken images or raw markup
        if lowered.hasPrefix("<img"), let extracted = extractImageAttributes(from: stripped).first {
            emitInlineImage(urlString: extracted.src, alt: extracted.alt, into: &out)
            return
        }

        out.append(HTMLUtil.escape(stripped))
    }

    private static func emitBlockHTML(_ raw: String, into out: inout String) {
        let withoutComments = stripHTMLComments(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !withoutComments.isEmpty else { return }

        let lowered = withoutComments.lowercased()
        if lowered == "<hr>" || lowered == "<hr/>" || lowered == "<hr />" {
            out.append("<hr>\n")
            return
        }

        // GitHub READMEs frequently wrap banner images in <p align="center"><img ...></p> or <div><img ...></div>.
        let images = extractImageAttributes(from: withoutComments)
        if !images.isEmpty {
            for img in images {
                emitBlockImage(urlString: img.src, alt: img.alt, into: &out)
            }
            return
        }

        // Escape any remaining arbitrary block HTML so untrusted markup never executes or breaks layout.
        out.append("<pre class=\"raw-html\">\(HTMLUtil.escape(withoutComments))</pre>\n")
    }

    private static func stripHTMLComments(_ input: String) -> String {
        guard let firstStart = input.range(of: "<!--", options: .literal) else {
            return input
        }

        var result = String()
        result.reserveCapacity(input.utf8.count)

        var cursor = input.startIndex
        var start: Range<String.Index>? = firstStart
        while let commentStart = start {
            result.append(contentsOf: input[cursor..<commentStart.lowerBound])
            guard let commentEnd = input.range(
                of: "-->",
                options: .literal,
                range: commentStart.upperBound..<input.endIndex
            ) else {
                return result
            }
            cursor = commentEnd.upperBound
            start = input.range(of: "<!--", options: .literal, range: cursor..<input.endIndex)
        }

        if cursor < input.endIndex {
            result.append(contentsOf: input[cursor..<input.endIndex])
        }
        return result
    }

    /// Accepts strictly bare `<tag>` or `</tag>` with zero attributes from `safeInlineHTMLTags`.
    private static func parseBareSafeTag(_ raw: String) -> String? {
        guard raw.hasPrefix("<"), raw.hasSuffix(">"), raw.count >= 3 else { return nil }
        var inner = raw.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
        var isClosing = false
        if inner.hasPrefix("/") {
            isClosing = true
            inner = String(inner.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        let tagName = inner.lowercased()
        guard safeInlineHTMLTags.contains(tagName) else { return nil }
        if tagName == "br" {
            return isClosing ? "" : "<br>"
        }
        return isClosing ? "</\(tagName)>" : "<\(tagName)>"
    }

    private struct ExtractedHTMLImage {
        let src: String
        let alt: String
    }

    private static let imgRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"<img\b[^>]*>"#,
        options: [.caseInsensitive]
    )

    private static let attrRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b(src|alt)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#,
        options: [.caseInsensitive]
    )

    private static func extractImageAttributes(from html: String) -> [ExtractedHTMLImage] {
        guard let imgRegex = Self.imgRegex, let attrRegex = Self.attrRegex else {
            return []
        }

        let nsHTML = html as NSString
        let matches = imgRegex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        var results: [ExtractedHTMLImage] = []

        for match in matches {
            let tag = nsHTML.substring(with: match.range)
            let nsTag = tag as NSString
            let attrs = attrRegex.matches(in: tag, range: NSRange(location: 0, length: nsTag.length))
            var src: String?
            var alt = ""

            for attr in attrs {
                let name = nsTag.substring(with: attr.range(at: 1)).lowercased()
                let value: String
                if attr.range(at: 2).location != NSNotFound {
                    value = nsTag.substring(with: attr.range(at: 2))
                } else if attr.range(at: 3).location != NSNotFound {
                    value = nsTag.substring(with: attr.range(at: 3))
                } else if attr.range(at: 4).location != NSNotFound {
                    value = nsTag.substring(with: attr.range(at: 4))
                } else {
                    value = ""
                }
                if name == "src" {
                    src = value
                } else if name == "alt" {
                    alt = value
                }
            }

            if let src, !src.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                results.append(ExtractedHTMLImage(src: src, alt: cleanAltText(alt)))
            }
        }

        return results
    }

    // MARK: - Image Rendering (Inline Data URI + Elegant Sandboxed Placeholders)

    private static func cleanAltText(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isSafeDataImageURI(_ urlString: String) -> Bool {
        let lower = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowedPrefixes = [
            "data:image/png;",
            "data:image/jpeg;",
            "data:image/jpg;",
            "data:image/gif;",
            "data:image/webp;",
            "data:image/svg+xml;",
            "data:image/avif;"
        ]
        return allowedPrefixes.contains { lower.hasPrefix($0) }
    }

    private static func isRemoteURL(_ urlString: String) -> Bool {
        let lower = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }

    private static func describeImageTarget(_ urlString: String) -> (fileName: String, displayPath: String, kindLabel: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let decoded = trimmed.removingPercentEncoding ?? trimmed

        if isRemoteURL(trimmed), let url = URL(string: trimmed) {
            let host = url.host ?? ""
            let path = (url.path.removingPercentEncoding ?? url.path)
            let lastComponent = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
            let cleanName = (lastComponent.isEmpty || lastComponent == "/") ? host : lastComponent
            let compactPath = host.isEmpty ? decoded : "\(host)\(path)"
            return (
                fileName: cleanName.isEmpty ? "Remote image" : cleanName,
                displayPath: compactPath,
                kindLabel: "Remote image"
            )
        }

        // Local relative or file:// path
        let normalizedPath: String
        if decoded.lowercased().hasPrefix("file://"), let url = URL(string: trimmed) {
            normalizedPath = url.path
        } else {
            normalizedPath = decoded
        }

        let withoutQuery = normalizedPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? normalizedPath
        let lastComponent = (withoutQuery as NSString).lastPathComponent
        let fileName = lastComponent.isEmpty ? normalizedPath : lastComponent
        return (
            fileName: fileName.isEmpty ? "Local image" : fileName,
            displayPath: normalizedPath,
            kindLabel: "Local image"
        )
    }

    private static func emitBlockImage(urlString: String, alt: String, into out: inout String) {
        if isSafeDataImageURI(urlString) {
            out.append("<figure class=\"img-figure\">")
            out.append("<img src=\"\(HTMLUtil.escape(urlString))\" alt=\"\(HTMLUtil.escape(alt))\">")
            if !alt.isEmpty {
                out.append("<figcaption>\(HTMLUtil.escape(alt))</figcaption>")
            }
            out.append("</figure>\n")
            return
        }

        let info = describeImageTarget(urlString)
        let title = alt.isEmpty ? info.fileName : alt
        let showPath = !info.displayPath.isEmpty && info.displayPath != title

        out.append("<figure class=\"img-card\">")
        out.append("<div class=\"img-card-icon\" aria-hidden=\"true\">\(Self.photoCardSVG)</div>")
        out.append("<div class=\"img-card-body\">")
        out.append("<div class=\"img-card-title\">\(HTMLUtil.escape(title))</div>")
        out.append("<div class=\"img-card-meta\">")
        if showPath {
            out.append("<span class=\"img-card-path\">\(HTMLUtil.escape(info.displayPath))</span>")
            out.append("<span class=\"img-card-sep\">·</span>")
        }
        out.append("<span class=\"img-card-kind\">\(HTMLUtil.escape(info.kindLabel))</span>")
        out.append("</div></div></figure>\n")
    }

    private static func emitInlineImage(urlString: String, alt: String, into out: inout String) {
        if isSafeDataImageURI(urlString) {
            out.append("<img class=\"img-inline\" src=\"\(HTMLUtil.escape(urlString))\" alt=\"\(HTMLUtil.escape(alt))\">")
            return
        }

        let info = describeImageTarget(urlString)
        let label = alt.isEmpty ? info.fileName : alt
        out.append("<span class=\"img-chip\" title=\"\(HTMLUtil.escape(info.displayPath))\">")
        out.append(Self.photoChipSVG)
        out.append("<span class=\"img-chip-label\">\(HTMLUtil.escape(label))</span>")
        out.append("</span>")
    }

    // MARK: - Link Sanitization

    private static let allowedLinkSchemes: Set<String> = ["http", "https", "mailto"]

    private static func sanitizedLinkHref(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("#") {
            guard let components = URLComponents(string: trimmed), components.scheme == nil else {
                return nil
            }
            return trimmed
        }

        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              allowedLinkSchemes.contains(scheme) else {
            return nil
        }
        return trimmed
    }

    // MARK: - Minimal Monochrome Inline SVGs

    private static let photoCardSVG = """
    <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="4" width="18" height="16" rx="3"/><circle cx="8.5" cy="9.5" r="1.5"/><path d="M21 15.5l-4.5-4.5a1.5 1.5 0 0 0-2.12 0L6.5 19.5"/></svg>
    """

    private static let photoChipSVG = """
    <svg class="img-chip-icon" viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="4" width="18" height="16" rx="3"/><circle cx="8.5" cy="9.5" r="1.5"/><path d="M21 15.5l-4.5-4.5a1.5 1.5 0 0 0-2.12 0L6.5 19.5"/></svg>
    """

    private static let uncheckedBoxSVG = """
    <svg class="task-box" viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.4" role="img" aria-label="Incomplete"><rect x="2" y="2" width="12" height="12" rx="3"/></svg>
    """

    private static let checkedBoxSVG = """
    <svg class="task-box is-checked" viewBox="0 0 16 16" width="14" height="14" fill="none" role="img" aria-label="Completed"><rect x="2" y="2" width="12" height="12" rx="3" fill="currentColor" fill-opacity="0.12" stroke="currentColor" stroke-opacity="0.5" stroke-width="1.3"/><path d="M5.2 8.2L7.1 10.1L11 6.1" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round"/></svg>
    """
}
