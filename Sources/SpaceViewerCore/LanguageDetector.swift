import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

public enum LanguageDetector {
    /// Maximum UTF-8 byte length sampled for language detection to keep Quick Look latency < 5 ms.
    public static let maxSampleBytes = 2048

    /// Maximum raw HTML/JSONL UTF-8 bytes scanned when extracting a plain-text sample.
    private static let maxRawScanBytes = 32 * 1024

    /// Minimum recognizer confidence required to emit an inner BCP 47 `lang` attribute.
    public static let defaultConfidenceThreshold: Double = 0.8

    /// Detects a high-confidence non-English BCP 47 language tag from a bounded plain-text prefix.
    /// Returns `nil` for English, empty/short strings, code-heavy content, low-confidence detections,
    /// or invalid language tags.
    public static func detectNonEnglishLanguage(
        in text: String,
        confidenceThreshold: Double = defaultConfidenceThreshold
    ) -> String? {
        let sample = boundedPrefix(text, maxBytes: maxSampleBytes)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasProseSignal(sample) else {
            return nil
        }

        #if canImport(NaturalLanguage)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let (language, confidence) = recognizer
            .languageHypotheses(withMaximum: 1)
            .max(by: { $0.value < $1.value }),
              language != .undetermined,
              confidence >= confidenceThreshold else {
            return nil
        }

        let tag = language.rawValue
        let lower = tag.lowercased()
        if language == .english || lower == "en" || lower.hasPrefix("en-") {
            return nil
        }
        guard isValidBCP47Tag(tag) else {
            return nil
        }
        return tag
        #else
        return nil
        #endif
    }

    /// Validates that a string is a safe, non-empty BCP 47 language tag (excluding `"und"`).
    public static func isValidBCP47Tag(_ tag: String) -> Bool {
        guard !tag.isEmpty, tag.utf8.count <= 35 else { return false }
        let parts = tag.split(separator: "-", omittingEmptySubsequences: false)
        guard let primary = parts.first else { return false }
        guard primary.count >= 2, primary.count <= 3,
              primary.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return false
        }
        if primary.lowercased() == "und" {
            return false
        }
        for subtag in parts.dropFirst() {
            guard !subtag.isEmpty, subtag.count <= 8,
                  subtag.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                return false
            }
        }
        return true
    }

    /// Extracts a bounded plain-text prefix from rendered Markdown HTML, excluding code blocks,
    /// inline code, SVG icons, and English UI chrome badges.
    public static func extractMarkdownPlainText(
        from bodyHTML: String,
        includePreformatted: Bool = false,
        maxBytes: Int = maxSampleBytes
    ) -> String {
        guard maxBytes > 0, !bodyHTML.isEmpty else { return "" }

        var out = String()
        out.reserveCapacity(min(maxBytes, 1024))
        var outBytes = 0
        var scannedBytes = 0
        var lastWasSpace = true

        var skipTagName: String?
        var skipTagNesting = 0

        let skippedTags: Set<String> = includePreformatted
            ? ["code", "svg", "style", "script"]
            : ["pre", "code", "svg", "style", "script"]

        var index = bodyHTML.startIndex
        let end = bodyHTML.endIndex

        func appendChar(_ ch: Character) {
            if ch.isWhitespace {
                if !lastWasSpace && outBytes < maxBytes {
                    out.append(" ")
                    outBytes += 1
                    lastWasSpace = true
                }
                return
            }
            let chBytes = ch.utf8.count
            guard outBytes + chBytes <= maxBytes else {
                outBytes = maxBytes
                return
            }
            out.append(ch)
            outBytes += chBytes
            lastWasSpace = false
        }

        while index < end && outBytes < maxBytes && scannedBytes < maxRawScanBytes {
            let ch = bodyHTML[index]
            scannedBytes += ch.utf8.count

            if ch == "<" {
                guard let closeIdx = bodyHTML[index..<end].firstIndex(of: ">") else {
                    break
                }
                let rawTag = bodyHTML[bodyHTML.index(after: index)..<closeIdx]
                scannedBytes += rawTag.utf8.count + 1
                index = bodyHTML.index(after: closeIdx)

                let trimmedTag = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedTag.isEmpty || trimmedTag.hasPrefix("!") || trimmedTag.hasPrefix("?") {
                    continue
                }

                let isClosing = trimmedTag.hasPrefix("/")
                let isSelfClosing = !isClosing && trimmedTag.hasSuffix("/")
                let tagBody: Substring = isClosing ? trimmedTag.dropFirst() : trimmedTag[...]
                let nameEnd = tagBody.firstIndex(where: { $0.isWhitespace || $0 == "/" }) ?? tagBody.endIndex
                let tagName = tagBody[..<nameEnd].lowercased()

                if let activeSkip = skipTagName {
                    if tagName == activeSkip {
                        if isClosing {
                            skipTagNesting -= 1
                            if skipTagNesting <= 0 {
                                skipTagName = nil
                                skipTagNesting = 0
                            }
                        } else if !isSelfClosing {
                            skipTagNesting += 1
                        }
                    }
                    continue
                }

                if !isClosing && !isSelfClosing {
                    let isChromeBadge = (tagName == "div" && rawTag.contains("code-lang"))
                        || (tagName == "span" && rawTag.contains("img-card-kind"))
                    if skippedTags.contains(tagName) || isChromeBadge {
                        skipTagName = tagName
                        skipTagNesting = 1
                        appendChar(" ")
                        continue
                    }
                }

                appendChar(" ")
                continue
            }

            if skipTagName != nil {
                index = bodyHTML.index(after: index)
                continue
            }

            if ch == "&" {
                if let semiIdx = bodyHTML[index..<end].firstIndex(of: ";") {
                    let entity = bodyHTML[index...semiIdx]
                    if entity.count <= 10 {
                        scannedBytes += entity.utf8.count - 1
                        index = bodyHTML.index(after: semiIdx)
                        if let decoded = decodeBasicEntity(entity) {
                            appendChar(decoded)
                        }
                        continue
                    }
                }
            }

            appendChar(ch)
            index = bodyHTML.index(after: index)
        }

        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extracts a bounded plain-text prefix from CSV headers and rows, skipping URLs and non-letter cells.
    public static func extractCSVPlainText(
        headers: [CSVCell]?,
        rows: [[CSVCell]],
        maxBytes: Int = maxSampleBytes
    ) -> String {
        guard maxBytes > 0 else { return "" }

        var out = String()
        out.reserveCapacity(min(maxBytes, 1024))
        var outBytes = 0

        func appendCell(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !looksLikeURL(trimmed), trimmed.contains(where: \.isLetter) else {
                return
            }
            if !out.isEmpty {
                guard outBytes + 1 < maxBytes else {
                    outBytes = maxBytes
                    return
                }
                out.append(" ")
                outBytes += 1
            }
            for ch in trimmed {
                let normalized: Character = ch.isWhitespace ? " " : ch
                let chBytes = normalized.utf8.count
                if outBytes + chBytes > maxBytes {
                    outBytes = maxBytes
                    break
                }
                out.append(normalized)
                outBytes += chBytes
            }
        }

        if let headers {
            for cell in headers where outBytes < maxBytes {
                appendCell(cell.displayText)
            }
        }
        for row in rows where outBytes < maxBytes {
            for cell in row where outBytes < maxBytes {
                appendCell(cell.displayText)
            }
        }

        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extracts a bounded plain-text prefix from JSONL records, sampling JSON string values
    /// (excluding object keys and URLs) so English schema keys do not dilute multilingual values.
    public static func extractJSONLPlainText(
        records: [FormattedJSONLine],
        maxBytes: Int = maxSampleBytes
    ) -> String {
        guard maxBytes > 0 else { return "" }

        var out = String()
        out.reserveCapacity(min(maxBytes, 1024))
        var outBytes = 0
        var scannedBytes = 0

        func appendToken(_ token: String) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !looksLikeURL(trimmed), trimmed.contains(where: \.isLetter) else {
                return
            }
            if !out.isEmpty {
                guard outBytes + 1 < maxBytes else {
                    outBytes = maxBytes
                    return
                }
                out.append(" ")
                outBytes += 1
            }
            for ch in trimmed {
                let normalized: Character = ch.isWhitespace ? " " : ch
                let chBytes = normalized.utf8.count
                if outBytes + chBytes > maxBytes {
                    outBytes = maxBytes
                    break
                }
                out.append(normalized)
                outBytes += chBytes
            }
        }

        for record in records where outBytes < maxBytes && scannedBytes < maxRawScanBytes {
            let text = record.text
            if !record.isValidJSON {
                scannedBytes += text.utf8.count
                appendToken(boundedPrefix(text, maxBytes: maxBytes - outBytes))
                continue
            }

            var idx = text.startIndex
            let end = text.endIndex
            while idx < end && outBytes < maxBytes && scannedBytes < maxRawScanBytes {
                let ch = text[idx]
                scannedBytes += ch.utf8.count
                if ch != "\"" {
                    idx = text.index(after: idx)
                    continue
                }

                // Parse JSON string literal
                idx = text.index(after: idx)
                var literal = String()
                var escaped = false
                while idx < end && scannedBytes < maxRawScanBytes {
                    let c = text[idx]
                    scannedBytes += c.utf8.count
                    idx = text.index(after: idx)
                    if escaped {
                        escaped = false
                        switch c {
                        case "n", "r", "t": literal.append(" ")
                        default: literal.append(c)
                        }
                        continue
                    }
                    if c == "\\" {
                        escaped = true
                        continue
                    }
                    if c == "\"" {
                        break
                    }
                    if literal.utf8.count < maxBytes {
                        literal.append(c)
                    }
                }

                // Peek past whitespace to see if this string is an object key (followed by ':')
                var lookahead = idx
                while lookahead < end && text[lookahead].isWhitespace {
                    lookahead = text.index(after: lookahead)
                }
                let isObjectKey = lookahead < end && text[lookahead] == ":"
                if !isObjectKey {
                    appendToken(literal)
                }
            }
        }

        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Private Helpers

    private static func boundedPrefix(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        if text.utf8.count <= maxBytes {
            return text
        }
        var result = String()
        result.reserveCapacity(maxBytes)
        var usedBytes = 0
        for ch in text {
            let chBytes = ch.utf8.count
            if usedBytes + chBytes > maxBytes {
                break
            }
            result.append(ch)
            usedBytes += chBytes
        }
        return result
    }

    private static func hasProseSignal(_ sample: String) -> Bool {
        guard !sample.isEmpty else { return false }

        var nonWhitespaceCount = 0
        var letterCount = 0
        var nonASCIILetterCount = 0
        var codeSymbolCount = 0
        var wordCount = 0
        var inWord = false

        for ch in sample {
            if ch.isWhitespace {
                inWord = false
                continue
            }
            nonWhitespaceCount += 1
            if ch.isLetter {
                letterCount += 1
                if !ch.isASCII {
                    nonASCIILetterCount += 1
                }
                if !inWord {
                    wordCount += 1
                    inWord = true
                }
            } else {
                inWord = false
                switch ch {
                case "{", "}", "[", "]", "(", ")", ";", "=", "<", ">", "/", "*", "\\", "|":
                    codeSymbolCount += 1
                default:
                    break
                }
            }
        }

        guard letterCount > 0, nonWhitespaceCount > 0 else { return false }

        let letterRatio = Double(letterCount) / Double(nonWhitespaceCount)
        let codeRatio = Double(codeSymbolCount) / Double(nonWhitespaceCount)
        if letterRatio < 0.4 || codeRatio > 0.25 {
            return false
        }

        if nonASCIILetterCount >= 4 {
            return true
        }
        return letterCount >= 16 && wordCount >= 3
    }

    private static func looksLikeURL(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.hasPrefix("http://")
            || lower.hasPrefix("https://")
            || lower.hasPrefix("s3://")
            || lower.hasPrefix("tos://")
            || lower.hasPrefix("file://")
    }

    private static func decodeBasicEntity(_ entity: Substring) -> Character? {
        switch entity {
        case "&amp;": return "&"
        case "&lt;": return "<"
        case "&gt;": return ">"
        case "&quot;": return "\""
        case "&#39;", "&apos;": return "'"
        case "&nbsp;": return " "
        default: return nil
        }
    }
}
