import CoreFoundation
import Foundation
import SpaceViewerAppCore
import SpaceViewerCore

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func assertTrue(_ condition: Bool, _ message: String, line: Int = #line) throws {
    if !condition {
        throw TestFailure(description: "Line \(line): \(message)")
    }
}

func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", line: Int = #line) throws {
    if actual != expected {
        throw TestFailure(description: "Line \(line): expected \(expected), got \(actual). \(message)")
    }
}

func unwrap<T>(_ value: T?, _ message: String, line: Int = #line) throws -> T {
    guard let value else {
        throw TestFailure(description: "Line \(line): unexpected nil: \(message)")
    }
    return value
}

func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("SpaceViewerTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

func testConfigPartialAndFlexibleMaxSizeDecoding() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let json = """
    {
      "max_lines": 42,
      "max_size": "256KB",
      "legacy_unused_key": true
    }
    """
    let url = tempDir.appendingPathComponent("config.json")
    try Data(json.utf8).write(to: url)

    let cfg = ConfigStore.load(from: url)
    try assertEqual(cfg.maxLines, 42)
    try assertEqual(cfg.maxSizeKB, 256)

    let eff = cfg.effective()
    try assertEqual(eff.maxLines, 42)
    try assertEqual(eff.maxSizeKB, 256)
    try assertEqual(eff.maxSizeBytes, 256 * 1024)
    try assertEqual(eff.indent, 4)
}

func testConfigRoundTripSaveLoad() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let cfg = SpaceViewerConfig(maxLines: 75, maxSizeKB: 384)
    let url = tempDir.appendingPathComponent("nested/config.json")
    try ConfigStore.save(cfg, to: url)
    let reloaded = ConfigStore.load(from: url)
    try assertEqual(reloaded, cfg)
}

func testConfigRangeConstantsAndClamping() throws {
    try assertEqual(SpaceViewerConfig.maxLinesRange, 1...10_000)
    try assertEqual(SpaceViewerConfig.maxSizeKBRange, 4...16_384)

    let low = SpaceViewerConfig(maxLines: 0, maxSizeKB: 1).effective()
    try assertEqual(low.maxLines, SpaceViewerConfig.maxLinesRange.lowerBound)
    try assertEqual(low.maxSizeKB, SpaceViewerConfig.maxSizeKBRange.lowerBound)
    try assertEqual(low.maxSizeBytes, SpaceViewerConfig.maxSizeKBRange.lowerBound * 1024)

    let high = SpaceViewerConfig(maxLines: 99_999, maxSizeKB: 99_999).effective()
    try assertEqual(high.maxLines, SpaceViewerConfig.maxLinesRange.upperBound)
    try assertEqual(high.maxSizeKB, SpaceViewerConfig.maxSizeKBRange.upperBound)
    try assertEqual(high.maxSizeBytes, SpaceViewerConfig.maxSizeKBRange.upperBound * 1024)
}

func testJSONLPreservesKeyOrderUnescapesUnicodeAndKeepsSlashes() throws {
    let rawLine = #"{"isbn":"9787547714416","uri":"tos:\/\/dev-bucket\/\u5f90\u6d0b\/a.pdf","big_id":9007199254740993123,"emoji":"\uD83D\uDE00","html":"<b>1 & 2</b>","ok":true,"empty":null}"#
    let formatted = try unwrap(JSONLFormatter.formatSingleJSON(data: Data(rawLine.utf8), indent: 4), "format JSON")

    let isbnIdx = try unwrap(formatted.range(of: "\"isbn\""), "isbn")
    let uriIdx = try unwrap(formatted.range(of: "\"uri\""), "uri")
    let bigIdIdx = try unwrap(formatted.range(of: "\"big_id\""), "big_id")
    try assertTrue(isbnIdx.lowerBound < uriIdx.lowerBound, "isbn should precede uri")
    try assertTrue(uriIdx.lowerBound < bigIdIdx.lowerBound, "uri should precede big_id")

    try assertTrue(formatted.contains("    \"isbn\": \"9787547714416\","), "should use 4-space indentation")
    try assertTrue(formatted.contains("tos://dev-bucket/徐洋/a.pdf"), "should unescape Chinese and slashes")
    try assertTrue(!formatted.contains(#"\/"#), "should not escape forward slash")
    try assertTrue(formatted.contains("9007199254740993123"), "should preserve 64-bit integer verbatim")
    try assertTrue(formatted.contains("😀"), "should decode UTF-16 surrogate pair")
}

func testJSONLMaxLinesAndMonochromeHTMLRendering() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fileURL = tempDir.appendingPathComponent("sample.jsonl")
    var content = ""
    for i in 1...20 {
        if i == 3 {
            content += "{broken json line\n"
        } else {
            content += "{\"index\":\(i),\"title\":\"中文书籍_<b>\(i)</b>\"}\n"
        }
    }
    try Data(content.utf8).write(to: fileURL)

    let effective = SpaceViewerConfig(maxLines: 5, maxSizeKB: 64).effective()
    let parsed = try JSONLFormatter.loadAndFormat(url: fileURL, config: effective)
    try assertEqual(parsed.records.count, 5)
    try assertTrue(parsed.stoppedByLineLimit, "should stop by max_lines")
    try assertTrue(parsed.hasMoreData, "should mark hasMoreData")
    try assertEqual(parsed.invalidCount, 1)
    try assertTrue(!parsed.records[2].isValidJSON, "line 3 should be malformed")
    try assertTrue(parsed.records[0].isValidJSON, "line 1 should be valid")

    let html = HTMLRenderer.renderJSONL(parsed, config: effective)
    try assertTrue(html.contains("中文书籍_&lt;b&gt;1&lt;/b&gt;"), "should escape HTML while preserving Chinese")
    try assertTrue(!html.contains("<b>1</b>"), "should not emit unescaped HTML tags")
    try assertTrue(!html.contains("summary-bar"), "should not include summary bar")
    try assertTrue(!html.contains("<span class=\"jk\""), "should use clean monochrome text without syntax color spans")
    try assertTrue(html.contains("Invalid JSON"), "should show subtle note for malformed line")
    try assertTrue(html.contains("5-line limit"), "should show subtle truncation footnote")
}

func testJSONLSingleLineByteCapTrimsUTF8Cleanly() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fileURL = tempDir.appendingPathComponent("huge_line.jsonl")
    let longChinese = String(repeating: "汉", count: 500)
    let line = "{\"text\":\"\(longChinese)\"}\n{\"next\":true}\n"
    try Data(line.utf8).write(to: fileURL)

    let effective = EffectivePreviewConfig(
        maxLines: 10,
        maxSizeBytes: 64 * 1024,
        maxSizeKB: 64,
        indent: 4,
        maxLineBytes: 300,
        fontSize: 13
    )
    let parsed = try JSONLFormatter.loadAndFormat(url: fileURL, config: effective)
    try assertEqual(parsed.records.count, 2)
    try assertTrue(parsed.records[0].truncatedByLineLimit, "first line should be truncated")
    try assertTrue(!parsed.records[0].text.contains("\u{FFFD}"), "should not leave broken UTF-8 replacement char")
    try assertTrue(parsed.records[1].isValidJSON, "second line should still parse cleanly")
}

func testJSONLEmptyDataAndWhitespaceReturnsNil() throws {
    try assertTrue(JSONLFormatter.formatSingleJSON(data: Data()) == nil, "empty Data should return nil")
    try assertTrue(JSONLFormatter.formatSingleJSON(data: Data("   \t\r\n  ".utf8)) == nil, "whitespace-only Data should return nil")
}

func testJSONLNestingUpToMaxDepthAndOverflow() throws {
    let atLimit = String(repeating: "[", count: 64) + "1" + String(repeating: "]", count: 64)
    let formatted = try unwrap(JSONLFormatter.formatSingleJSON(data: Data(atLimit.utf8), indent: 4), "depth 64 should succeed")
    let expectedLeafLine = String(repeating: " ", count: 64 * 4) + "1"
    try assertTrue(formatted.contains("\n\(expectedLeafLine)\n"), "leaf at depth 64 should have 256 leading spaces")

    let overLimit = String(repeating: "[", count: 65) + "1" + String(repeating: "]", count: 65)
    try assertTrue(JSONLFormatter.formatSingleJSON(data: Data(overLimit.utf8), indent: 4) == nil, "depth 65 should return nil")
}

func testJSONLCustomIndentsAndFallback() throws {
    let nested = #"{"a":{"b":[1,2]}}"#

    let zeroIndent = try unwrap(JSONLFormatter.formatSingleJSON(data: Data(nested.utf8), indent: 0), "indent 0")
    try assertEqual(zeroIndent, "{\n\"a\": {\n\"b\": [\n1,\n2\n]\n}\n}")

    let twoIndent = try unwrap(JSONLFormatter.formatSingleJSON(data: Data(nested.utf8), indent: 2), "indent 2")
    try assertEqual(twoIndent, "{\n  \"a\": {\n    \"b\": [\n      1,\n      2\n    ]\n  }\n}")

    // 30 levels * 10 spaces = 300 spaces (> 260 precomputed cache) exercises the fallback path.
    let deepCustom = String(repeating: "[", count: 30) + "42" + String(repeating: "]", count: 30)
    let deepFormatted = try unwrap(JSONLFormatter.formatSingleJSON(data: Data(deepCustom.utf8), indent: 10), "large custom indent")
    let expectedDeepLeaf = String(repeating: " ", count: 300) + "42"
    try assertTrue(deepFormatted.contains("\n\(expectedDeepLeaf)\n"), "leaf should have 300 leading spaces")
}

func testJSONLLiteralsAndInvalidLiterals() throws {
    let input = #"{"t":true,"f":false,"n":null,"arr":[true,false,null]}"#
    let formatted = try unwrap(JSONLFormatter.formatSingleJSON(data: Data(input.utf8), indent: 2), "literals")
    let expected = """
    {
      "t": true,
      "f": false,
      "n": null,
      "arr": [
        true,
        false,
        null
      ]
    }
    """
    try assertEqual(formatted, expected)

    for invalid in ["tru", "truee", "fals", "nul", "True", "NULL", "[true,]"] {
        try assertTrue(
            JSONLFormatter.formatSingleJSON(data: Data(invalid.utf8), indent: 4) == nil,
            "invalid literal '\(invalid)' should return nil"
        )
    }
}

func testJSONLLongASCIIAndMultiByteUTF8Strings() throws {
    let longASCII = String(repeating: "abcdefghij0123456789", count: 100)
    let longUTF8 = String(repeating: "éñΩ中文测试🚀😀", count: 80)
    let raw = #"{"ascii":"\#(longASCII)","utf8":"\#(longUTF8)","mixed":"prefix中文\nmiddle😀\/end\u4e2d\u6587\uD83D\uDE00","empty":""}"#
    let formatted = try unwrap(JSONLFormatter.formatSingleJSON(data: Data(raw.utf8), indent: 4), "long strings")

    try assertTrue(formatted.contains("\"ascii\": \"\(longASCII)\","), "should preserve long ASCII string")
    try assertTrue(formatted.contains("\"utf8\": \"\(longUTF8)\","), "should preserve long multi-byte UTF-8 string")
    try assertTrue(formatted.contains(#""mixed": "prefix中文\nmiddle😀/end中文😀","#), "should flush runs around escapes")
    try assertTrue(formatted.contains(#""empty": """#), "should preserve empty string")
}

func testJSONLInvalidUTF8SequencesReturnNilAndFallback() throws {
    let invalidPayloads: [(String, [UInt8])] = [
        ("overlong 2-byte C0 80", [0x22, 0xC0, 0x80, 0x22]),
        ("overlong 2-byte C1 BF", [0x22, 0xC1, 0xBF, 0x22]),
        ("overlong 3-byte E0 80 80", [0x22, 0xE0, 0x80, 0x80, 0x22]),
        ("overlong 3-byte E0 9F BF", [0x22, 0xE0, 0x9F, 0xBF, 0x22]),
        ("overlong 4-byte F0 80 80 80", [0x22, 0xF0, 0x80, 0x80, 0x80, 0x22]),
        ("overlong 4-byte F0 8F BF BF", [0x22, 0xF0, 0x8F, 0xBF, 0xBF, 0x22]),
        ("lone continuation 80", [0x22, 0x80, 0x22]),
        ("lone continuation BF", [0x22, 0xBF, 0x22]),
        ("truncated 2-byte", [0x22, 0xC2, 0x22]),
        ("truncated 3-byte", [0x22, 0xE6, 0xB1, 0x22]),
        ("truncated 4-byte", [0x22, 0xF0, 0x9F, 0x98, 0x22]),
        ("UTF-8 surrogate U+D800", [0x22, 0xED, 0xA0, 0x80, 0x22]),
        ("UTF-8 surrogate U+DFFF", [0x22, 0xED, 0xBF, 0xBF, 0x22]),
        ("above U+10FFFF F4 90 80 80", [0x22, 0xF4, 0x90, 0x80, 0x80, 0x22]),
        ("invalid lead byte F5", [0x22, 0xF5, 0x80, 0x80, 0x80, 0x22])
    ]

    for (label, bytes) in invalidPayloads {
        try assertTrue(
            JSONLFormatter.formatSingleJSON(data: Data(bytes), indent: 4) == nil,
            "invalid UTF-8 (\(label)) should return nil"
        )
    }

    let badLineBytes = Data([0x7B, 0x22, 0x6B, 0x22, 0x3A, 0x22, 0xED, 0xA0, 0x80, 0x22, 0x7D]) // {"k":"<surrogate>"}
    let head = HeadLinesResult(
        lines: [
            HeadLine(lineNumber: 1, data: badLineBytes, truncatedByLineLimit: false, truncatedBySizeLimit: false)
        ],
        totalFileSize: UInt64(badLineBytes.count),
        bytesRead: badLineBytes.count,
        stoppedByLineLimit: false,
        stoppedBySizeLimit: false,
        hasMoreData: false
    )
    let formatted = JSONLFormatter.format(head: head, fileName: "bad.jsonl", config: SpaceViewerConfig().effective())
    try assertEqual(formatted.records.count, 1)
    try assertEqual(formatted.invalidCount, 1)
    try assertTrue(!formatted.records[0].isValidJSON, "invalid UTF-8 line should fall back to raw text")
}

func testJSONLOutputByteBudgetCapsDeeplyNestedArraysAndPreservesNormalFormatting() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. ~128 KB deeply nested JSON array (64 levels of '[' with repeated '0,' elements)
    let nestingDepth = 64
    let targetBytes = 128 * 1024
    let wrapperBytes = nestingDepth * 2 + 1
    let repeatCount = max(1, (targetBytes - wrapperBytes) / 2)
    let deepArray = String(repeating: "[", count: nestingDepth)
        + String(repeating: "0,", count: repeatCount)
        + "0"
        + String(repeating: "]", count: nestingDepth)
    let deepData = Data(deepArray.utf8)
    let perLineCap = JSONLFormatter.defaultMaxOutputBytes(forLineByteCount: deepData.count)

    try assertTrue(
        JSONLFormatter.formatSingleJSON(data: deepData, indent: 4) == nil,
        "128 KB depth-64 array should abort pretty-printing instead of expanding unboundedly"
    )
    try assertEqual(
        JSONLFormatter.formatSingleJSONResult(data: deepData, indent: 4),
        .outputLimitExceeded,
        "128 KB depth-64 array should report outputLimitExceeded rather than invalidJSON"
    )

    // 2. loadAndFormat on 4 x 128 KB deeply nested lines (512 KB default budget)
    let fileURL = tempDir.appendingPathComponent("deep_nested.jsonl")
    let fourLines = Array(repeating: deepArray, count: 4).joined(separator: "\n") + "\n"
    try Data(fourLines.utf8).write(to: fileURL)

    let defaultConfig = SpaceViewerConfig.default.effective()
    let totalBudget = JSONLFormatter.totalOutputBudgetBytes(for: defaultConfig)
    let parsed = try JSONLFormatter.loadAndFormat(url: fileURL, config: defaultConfig)

    try assertEqual(parsed.records.count, 4)
    try assertEqual(parsed.invalidCount, 0, "budget fallback lines must not increment invalidCount")
    var totalOutputBytes = 0
    for record in parsed.records {
        try assertTrue(record.fellBackByOutputLimit, "deeply nested line should mark fellBackByOutputLimit")
        try assertTrue(
            record.text.utf8.count <= perLineCap,
            "per-line output (\(record.text.utf8.count)) must stay within per-line cap (\(perLineCap))"
        )
        totalOutputBytes += record.text.utf8.count
    }
    try assertTrue(
        totalOutputBytes <= totalBudget,
        "total preview output (\(totalOutputBytes)) must stay within total preview budget (\(totalBudget))"
    )

    let html = HTMLRenderer.renderJSONL(parsed, config: defaultConfig)
    try assertTrue(html.contains("format budget exceeded"), "HTML should display format budget fallback note")
    try assertTrue(!html.contains("Invalid JSON"), "HTML must not mislabel budget fallback as invalid JSON")

    // 3. Cumulative preview output budget and hard 4 MB cap at max_size_kb = 16_384
    let maxConfig = SpaceViewerConfig(maxLines: 100, maxSizeKB: 16_384).effective()
    try assertEqual(
        JSONLFormatter.totalOutputBudgetBytes(for: maxConfig),
        JSONLFormatter.maxTotalOutputBytes,
        "max_size_kb = 16_384 must stay capped at the 4 MB hard total output budget"
    )

    let smallConfig = SpaceViewerConfig(maxLines: 20, maxSizeKB: 64).effective()
    let mediumArray = "[" + String(repeating: "0,", count: 35_000) + "0]"
    let mediumData = Data(mediumArray.utf8)
    let mediumLines = (1...6).map { idx in
        HeadLine(lineNumber: idx, data: mediumData, truncatedByLineLimit: false, truncatedBySizeLimit: false)
    }
    let cumulativeParsed = JSONLFormatter.format(
        head: HeadLinesResult(
            lines: mediumLines,
            totalFileSize: UInt64(mediumData.count * 6),
            bytesRead: mediumData.count * 6,
            stoppedByLineLimit: false,
            stoppedBySizeLimit: false,
            hasMoreData: false
        ),
        fileName: "cumulative.jsonl",
        config: smallConfig
    )
    try assertEqual(cumulativeParsed.invalidCount, 0)
    try assertTrue(cumulativeParsed.records[0].isValidJSON, "first line should pretty-print within cumulative budget")
    try assertTrue(
        cumulativeParsed.records.contains(where: { $0.fellBackByOutputLimit }),
        "later lines should fall back once cumulative preview budget is exhausted"
    )
    let prettyPrintedBytes = cumulativeParsed.records
        .filter(\.isValidJSON)
        .reduce(0) { $0 + $1.text.utf8.count }
    try assertTrue(
        prettyPrintedBytes <= JSONLFormatter.totalOutputBudgetBytes(for: smallConfig),
        "cumulative pretty-printed bytes (\(prettyPrintedBytes)) must stay within preview budget"
    )

    // 4. Normal JSONL records still pretty-print with 4-space indentation
    let normalURL = tempDir.appendingPathComponent("normal.jsonl")
    try Data("{\"a\":1,\"b\":[2,3]}\n".utf8).write(to: normalURL)
    let normalParsed = try JSONLFormatter.loadAndFormat(url: normalURL, config: defaultConfig)
    try assertEqual(normalParsed.records.count, 1)
    try assertTrue(normalParsed.records[0].isValidJSON, "normal JSON should remain valid")
    try assertTrue(!normalParsed.records[0].fellBackByOutputLimit, "normal JSON should not fall back")
    try assertTrue(normalParsed.records[0].text.contains("    \"a\": 1,"), "normal JSON should keep 4-space indentation")
    try assertTrue(normalParsed.records[0].text.contains("        2,"), "nested normal JSON should keep 4-space indentation")

    // 5. PreviewSizeEstimator incremental newline scan handles >220 formatted lines cleanly
    let manyElemArray = "[" + (1...300).map(String.init).joined(separator: ",") + "]"
    let manyLine = HeadLine(lineNumber: 1, data: Data(manyElemArray.utf8), truncatedByLineLimit: false, truncatedBySizeLimit: false)
    let manyParsed = JSONLFormatter.format(
        head: HeadLinesResult(lines: [manyLine], totalFileSize: UInt64(manyElemArray.utf8.count), bytesRead: manyElemArray.utf8.count, stoppedByLineLimit: false, stoppedBySizeLimit: false, hasMoreData: false),
        fileName: "many_lines.jsonl",
        config: defaultConfig
    )
    let manySize = PreviewSizeEstimator.estimateJSONL(manyParsed, config: defaultConfig)
    try assertEqual(manySize.height, 880.0, "300-line formatted JSONL should expand to max height without eager split")
}

func testStreamReaderCRLFSplitAcrossChunksAndBOMProbe() throws {
    // 1. CRLF split across the 3-byte bomProbe boundary ("ab\r" + "\n{\"ok\":true}\r\n")
    let bomPayload = Data("ab\r\n{\"ok\":true}\r\n".utf8)
    var bomOffset = 0
    let bomResult = try StreamReader.readHeadLines(
        totalFileSize: UInt64(bomPayload.count),
        maxLines: 10,
        maxTotalBytes: 1024,
        maxLineBytes: 256
    ) { maxCount in
        guard bomOffset < bomPayload.count else { return Data() }
        let end = min(bomOffset + maxCount, bomPayload.count)
        let chunk = bomPayload[bomOffset..<end]
        bomOffset = end
        return Data(chunk)
    }
    try assertEqual(bomResult.lines.count, 2)
    try assertEqual(String(decoding: bomResult.lines[0].data, as: UTF8.self), "ab", "should strip CR across bomProbe boundary")
    try assertEqual(String(decoding: bomResult.lines[1].data, as: UTF8.self), "{\"ok\":true}", "should strip trailing CR")
    try assertTrue(!bomResult.lines[0].truncatedByLineLimit, "line 1 should not be truncated")
    try assertTrue(!bomResult.lines[1].truncatedByLineLimit, "line 2 should not be truncated")

    // 2. CRLF split across two 32 KB FileHandle chunks
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fileURL = tempDir.appendingPathComponent("crlf_chunk_boundary.jsonl")
    var fileBytes = Data()
    fileBytes.reserveCapacity(33_000)
    let filler = Data("{\"i\":0}\n".utf8)
    for _ in 0..<4095 {
        fileBytes.append(filler)
    }
    fileBytes.append(Data("{\"k\":\"xy\"}\r\n".utf8))
    fileBytes.append(Data("{\"after\":true}\n".utf8))
    try fileBytes.write(to: fileURL)

    let chunkResult = try StreamReader.readHeadLines(
        url: fileURL,
        maxLines: 5000,
        maxTotalBytes: 64 * 1024,
        maxLineBytes: 512
    )
    try assertEqual(chunkResult.lines.count, 4097)
    try assertEqual(
        String(decoding: chunkResult.lines[4095].data, as: UTF8.self),
        "{\"k\":\"xy\"}",
        "should strip CR when CRLF splits across 32 KB chunks"
    )
    try assertEqual(String(decoding: chunkResult.lines[4096].data, as: UTF8.self), "{\"after\":true}")
    try assertTrue(!chunkResult.stoppedByLineLimit, "should not hit line limit")
    try assertTrue(!chunkResult.stoppedBySizeLimit, "should not hit size limit")
    try assertTrue(!chunkResult.hasMoreData, "should reach EOF cleanly")

    // 3. StreamReader.readHeadText normalizes CRLF-only files using UTF-8 0x0D check
    let crlfMDURL = tempDir.appendingPathComponent("crlf.md")
    try Data("# Title\r\n\r\nLine 1\r\nLine 2\r\n".utf8).write(to: crlfMDURL)
    let crlfText = try StreamReader.readHeadText(url: crlfMDURL, maxTotalBytes: 4096)
    try assertTrue(!crlfText.text.utf8.contains(UInt8(ascii: "\r")), "readHeadText should normalize CRLF to LF")
    try assertEqual(crlfText.text, "# Title\n\nLine 1\nLine 2\n")
}

func testStreamReaderExactPerLineLimitAndOverflow() throws {
    let exactA = String(repeating: "a", count: 256)
    let exactB = String(repeating: "b", count: 256)
    let overC = String(repeating: "c", count: 257)
    let payload = Data("\(exactA)\n\(exactB)\n\(overC)\n{\"tail\":1}\n".utf8)

    var offset = 0
    let result = try StreamReader.readHeadLines(
        totalFileSize: UInt64(payload.count),
        maxLines: 10,
        maxTotalBytes: 4096,
        maxLineBytes: 256
    ) { maxCount in
        guard offset < payload.count else { return Data() }
        let step = min(maxCount, 64)
        let end = min(offset + step, payload.count)
        let chunk = payload[offset..<end]
        offset = end
        return Data(chunk)
    }

    try assertEqual(result.lines.count, 4)
    try assertEqual(result.lines[0].data.count, 256)
    try assertTrue(!result.lines[0].truncatedByLineLimit, "exact perLineLimit line must not be marked truncated")
    try assertEqual(result.lines[1].data.count, 256)
    try assertTrue(!result.lines[1].truncatedByLineLimit, "multi-chunk exact perLineLimit line must not be marked truncated")
    try assertEqual(result.lines[2].data.count, 256)
    try assertTrue(result.lines[2].truncatedByLineLimit, "perLineLimit + 1 line must be marked truncated")
    try assertEqual(String(decoding: result.lines[3].data, as: UTF8.self), "{\"tail\":1}")
    try assertTrue(!result.lines[3].truncatedByLineLimit, "line after truncated line must reset truncation state")
}

func testStreamReaderMaxTotalBytesCutAndMaxLinesMidChunkStop() throws {
    let sizePayload = Data("{\"line\":1}\n{\"line\":2,\"payload\":\"abcdefghij\"}\n".utf8)
    var sizeOffset = 0
    let sizeResult = try StreamReader.readHeadLines(
        totalFileSize: UInt64(sizePayload.count),
        maxLines: 10,
        maxTotalBytes: 25,
        maxLineBytes: 256
    ) { maxCount in
        guard sizeOffset < sizePayload.count else { return Data() }
        let end = min(sizeOffset + maxCount, sizePayload.count)
        let chunk = sizePayload[sizeOffset..<end]
        sizeOffset = end
        return Data(chunk)
    }

    try assertEqual(sizeResult.lines.count, 2)
    try assertEqual(sizeResult.bytesRead, 25)
    try assertTrue(sizeResult.stoppedBySizeLimit, "should stop by maxTotalBytes")
    try assertTrue(!sizeResult.stoppedByLineLimit, "should not stop by maxLines")
    try assertTrue(sizeResult.hasMoreData, "should report hasMoreData")
    try assertTrue(!sizeResult.lines[0].truncatedBySizeLimit, "complete first line should not be marked truncatedBySizeLimit")
    try assertTrue(sizeResult.lines[1].truncatedBySizeLimit, "cut second line should be marked truncatedBySizeLimit")
    try assertEqual(String(decoding: sizeResult.lines[1].data, as: UTF8.self), "{\"line\":2,\"pay")

    let linePayload = Data("{\"n\":1}\n{\"n\":2}\n{\"n\":3}\n{\"n\":4}\n".utf8)
    var lineOffset = 0
    let lineResult = try StreamReader.readHeadLines(
        totalFileSize: UInt64(linePayload.count),
        maxLines: 2,
        maxTotalBytes: 1024,
        maxLineBytes: 256
    ) { maxCount in
        guard lineOffset < linePayload.count else { return Data() }
        let end = min(lineOffset + maxCount, linePayload.count)
        let chunk = linePayload[lineOffset..<end]
        lineOffset = end
        return Data(chunk)
    }

    try assertEqual(lineResult.lines.count, 2)
    try assertEqual(lineResult.bytesRead, 16, "bytesRead should stop right after the 2nd line's newline")
    try assertTrue(lineResult.stoppedByLineLimit, "should stop by maxLines")
    try assertTrue(!lineResult.stoppedBySizeLimit, "should not stop by maxTotalBytes")
    try assertTrue(lineResult.hasMoreData, "leftover bytes in chunk must set hasMoreData")
    try assertEqual(String(decoding: lineResult.lines[0].data, as: UTF8.self), "{\"n\":1}")
    try assertEqual(String(decoding: lineResult.lines[1].data, as: UTF8.self), "{\"n\":2}")
}

func testMarkdownHeadTextTruncationAndBOM() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fileURL = tempDir.appendingPathComponent("long.md")
    var bytes = Data([0xEF, 0xBB, 0xBF]) // UTF-8 BOM
    let paragraph = "# 中文标题\n\n这是一段用于测试截断边界的 Markdown 正文内容。\n\n"
    for _ in 0..<40 {
        bytes.append(Data(paragraph.utf8))
    }
    try bytes.write(to: fileURL)

    let head = try StreamReader.readHeadText(url: fileURL, maxTotalBytes: 256)
    try assertTrue(head.stoppedBySizeLimit, "should stop by maxTotalBytes")
    try assertTrue(head.hasMoreData, "should report hasMoreData")
    try assertTrue(head.text.hasPrefix("# 中文标题"), "should strip UTF-8 BOM cleanly")
    try assertTrue(!head.text.contains("\u{FFFD}"), "should trim incomplete UTF-8 sequences cleanly")
}

func testMarkdownFrontmatterAndNonFrontmatterRule() throws {
    let withFM = """
    ---
    title: "SpaceViewer 架构"
    author: Lynn
    tags: [swift, macos, quicklook]
    topics:
      - preview
      - markdown
    ---

    # 正文标题
    """
    let (entries, remainder) = MarkdownFormatter.extractFrontmatter(from: withFM)
    try assertEqual(entries.count, 4, "should parse 4 frontmatter entries")
    try assertEqual(entries[0], MarkdownFrontmatterEntry(key: "title", value: "SpaceViewer 架构"))
    try assertEqual(entries[1], MarkdownFrontmatterEntry(key: "author", value: "Lynn"))
    try assertEqual(entries[2], MarkdownFrontmatterEntry(key: "tags", value: "", tags: ["swift", "macos", "quicklook"]))
    try assertEqual(entries[3], MarkdownFrontmatterEntry(key: "topics", value: "", tags: ["preview", "markdown"]))
    try assertTrue(remainder.contains("# 正文标题"), "should preserve body after frontmatter")

    let plainRule = """
    ---

    Just a horizontal rule followed by prose.
    ---
    """
    let (emptyEntries, untouched) = MarkdownFormatter.extractFrontmatter(from: plainRule)
    try assertEqual(emptyEntries.count, 0, "should not mistake plain thematic break for frontmatter")
    try assertEqual(untouched, plainRule)
}

func testMarkdownGFMTablesTasksCalloutsAndCodeBlocks() throws {
    let md = """
    ---
    title: 测试文档
    tags: [doc, gfm]
    ---

    # 主标题

    | 左对齐 | 居中 | 右对齐 |
    | :--- | :---: | ---: |
    | 第一列 | | 第三列 |
    | **加粗** | `行内代码` | ~~删除~~ |

    - [x] 已完成任务
    - [ ] 待办任务

    3. 第三步
    4. 第四步

    > [!NOTE]
    > 这是一条 **重要提示**。

    > [!WARNING] 注意事项
    > 请勿跳过验证。

    ```swift
    let ok = 1 < 2 && true
    ```
    """

    let effective = SpaceViewerConfig.default.effective()
    let parsed = MarkdownFormatter.render(markdown: md, fileName: "demo.md")
    let html = HTMLRenderer.renderMarkdown(parsed, config: effective)

    try assertTrue(html.contains("<section class=\"frontmatter\""), "should render frontmatter section")
    try assertTrue(html.contains("<span class=\"fm-tag\">gfm</span>"), "should render frontmatter tags")
    try assertTrue(html.contains("<h1>主标题</h1>"), "should render h1")
    try assertTrue(html.contains("style=\"text-align:center\""), "should preserve center table alignment")
    try assertTrue(html.contains("style=\"text-align:right\""), "should preserve right table alignment")
    try assertTrue(html.contains("<td>第一列</td><td style=\"text-align:center\"></td><td style=\"text-align:right\">第三列</td>"), "should pad empty middle table cell without shifting columns")
    try assertTrue(html.contains("<ul class=\"task-list\">"), "should render task list")
    try assertTrue(html.contains("<li class=\"task-item is-checked\">"), "should mark completed task item")
    try assertTrue(html.contains("<ol start=\"3\">"), "should preserve ordered list start ordinal")
    try assertTrue(html.contains("<aside class=\"callout callout-note\">"), "should render NOTE callout")
    try assertTrue(html.contains("<aside class=\"callout callout-warning\">"), "should render WARNING callout")
    try assertTrue(html.contains("<span>注意事项</span>"), "should support custom callout title")
    try assertTrue(html.contains("<div class=\"code-lang\">swift</div>"), "should render code block language label")
    try assertTrue(html.contains("let ok = 1 &lt; 2 &amp;&amp; true"), "should escape code block contents")
}

func testMarkdownTaskListAccessibilityState() throws {
    let md = """
    - [x] Ship release notes
    - [X] Verify uppercase marker
    - [ ] Update screenshots
      - [x] Nested completed subtask
      - [ ] Nested incomplete subtask

    Regular list:

    - Plain bullet item
    - Another plain item
    """

    let parsed = MarkdownFormatter.render(markdown: md, fileName: "tasks.md")
    let html = HTMLRenderer.renderMarkdown(parsed, config: SpaceViewerConfig.default.effective())

    try assertTrue(
        html.contains("class=\"task-box is-checked\"") && html.contains("role=\"img\" aria-label=\"Completed\""),
        "checked task checkbox SVG should expose role=img and aria-label=Completed"
    )
    try assertTrue(
        html.contains("class=\"task-box\"") && html.contains("role=\"img\" aria-label=\"Incomplete\""),
        "unchecked task checkbox SVG should expose role=img and aria-label=Incomplete"
    )
    try assertEqual(countOccurrences(of: "aria-label=\"Completed\"", in: html), 3, "should mark [x], [X], and nested completed tasks")
    try assertEqual(countOccurrences(of: "aria-label=\"Incomplete\"", in: html), 2, "should mark top-level and nested incomplete tasks")
    try assertTrue(
        html.contains("<span class=\"task-text\">Ship release notes</span>"),
        "task text span should remain clean for copy-paste and size estimation without injected sr-only text"
    )
    try assertTrue(
        html.contains("<li><p>Plain bullet item</p>\n</li>"),
        "regular unordered list items should remain unchanged without task wrappers"
    )

    let plainParsed = MarkdownFormatter.render(markdown: "- First item\n- Second item\n", fileName: "plain.md")
    try assertTrue(!plainParsed.bodyHTML.contains("aria-label=\"Completed\""), "plain unordered list should not emit task completion labels")
    try assertTrue(!plainParsed.bodyHTML.contains("task-item"), "plain unordered list should not emit task-item classes")
}

func testMarkdownImagesPlaceholdersAndDataURI() throws {
    let md = """
    ![系统架构图](./docs/%E6%9E%B6%E6%9E%84.png)

    ![](./untitled.png)

    文中嵌入 ![图标](./assets/icon.png) 继续阅读。

    ![远端预览](https://example.com/media/banner.png)

    ![内联矢量](data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=)

    <p align="center"><img src="./logo.png" alt="项目徽标"></p>

    <div><img src="./banner1.png" alt="第一张"><IMG SRC='./banner2.png' ALT='第二张'><img src=./banner3.png></div>

    行内原始图片 <img src="./inline-badge.png" alt="内联徽标"> 文本。
    """

    let parsed = MarkdownFormatter.render(markdown: md, fileName: "images.md")
    let html = HTMLRenderer.renderMarkdown(parsed, config: SpaceViewerConfig.default.effective())

    try assertTrue(html.contains("<figure class=\"img-card\">"), "should render standalone image placeholder card")
    try assertTrue(html.contains("<div class=\"img-card-title\">系统架构图</div>"), "should display image alt as card title")
    try assertTrue(html.contains("./docs/架构.png"), "should percent-decode local path for display")
    try assertTrue(html.contains("<span class=\"img-card-kind\">Local image</span>"), "should tag local image")
    try assertTrue(html.contains("<div class=\"img-card-title\">untitled.png</div>"), "should fall back to filename when alt is empty")
    try assertTrue(!html.contains("\u{FFFC}"), "should strip object replacement character from empty-alt image")
    try assertTrue(html.contains("<span class=\"img-chip\""), "should render inline image as compact chip")
    try assertTrue(html.contains("<span class=\"img-card-kind\">Remote image</span>"), "should tag remote image")
    try assertTrue(html.contains("<img src=\"data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=\" alt=\"内联矢量\">"), "should render inline data URI image directly")
    try assertTrue(html.contains("<div class=\"img-card-title\">项目徽标</div>"), "should convert raw HTML <img> into placeholder card")
    try assertTrue(html.contains("<div class=\"img-card-title\">第一张</div>"), "should extract double-quoted raw HTML <img>")
    try assertTrue(html.contains("<div class=\"img-card-title\">第二张</div>"), "should extract single-quoted case-insensitive raw HTML <IMG>")
    try assertTrue(html.contains("<div class=\"img-card-title\">banner3.png</div>"), "should extract unquoted raw HTML <img> and fall back to filename")
    try assertTrue(html.contains("<span class=\"img-chip-label\">内联徽标</span>"), "should convert inline raw HTML <img> into compact chip")
}

func testMarkdownHTMLSanitizationAndTruncatedFenceHealing() throws {
    let md = """
    <!-- invisible comment -->
    按下 <kbd>Space</kbd> 键<br>查看预览，[安全链接](https://apple.com) 与 [危险链接](javascript:alert(1))，以及 <script>alert(1)</script>。

    ```python
    def hello():
        return "unclosed fence due to truncation"
    """

    let config = SpaceViewerConfig(maxLines: 100, maxSizeKB: 64).effective()
    let parsed = MarkdownFormatter.render(
        markdown: md,
        fileName: "truncated.md",
        totalFileSize: 256 * 1024,
        bytesRead: 64 * 1024,
        stoppedBySizeLimit: true,
        hasMoreData: true
    )
    let html = HTMLRenderer.renderMarkdown(parsed, config: config)

    try assertTrue(!html.contains("invisible comment"), "should strip HTML comments")
    try assertTrue(html.contains("<kbd>Space</kbd>"), "should allow safe bare <kbd> tag")
    try assertTrue(html.contains("<br>"), "should allow <br> tag")
    try assertTrue(html.contains("<a href=\"https://apple.com\">安全链接</a>"), "should keep safe https links")
    try assertTrue(!html.contains("javascript:alert"), "should strip unsafe javascript: href")
    try assertTrue(html.contains("&lt;script&gt;"), "should escape unsafe <script> tags")
    try assertTrue(html.contains("<div class=\"code-lang\">python</div>"), "should heal truncated unclosed code fence")
    try assertTrue(html.contains("Showing first 64 KB"), "should show subtle truncation footnote")
}

func testMarkdownLinkSchemeAllowlist() throws {
    let md = """
    Allowed: [HTTPS](https://apple.com), [UpperHTTPS](HTTPS://APPLE.COM/docs), [HTTP](http://example.com), [Mail](mailto:user@example.com), [Section](#section).

    Blocked: [SMB](smb://attacker.example/share), [UpperSMB](SMB://attacker.example/share), [File](file:///etc/passwd), [Shortcuts](shortcuts://run-shortcut?name=Exploit), [SSH](ssh://user@example.com), [Prefs](x-apple.systempreferences:com.apple.preference.security), [JS](javascript:alert(1)), [VBS](vbscript:msgbox(1)), [Data](data:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==), [ProtoRel](//example.com/path), [RelPath](../secret), [AbsPath](/etc/passwd).
    """

    let parsed = MarkdownFormatter.render(markdown: md, fileName: "links.md")
    let html = HTMLRenderer.renderMarkdown(parsed, config: SpaceViewerConfig.default.effective())

    try assertTrue(html.contains("<a href=\"https://apple.com\">HTTPS</a>"), "should allow https links")
    try assertTrue(html.contains("<a href=\"HTTPS://APPLE.COM/docs\">UpperHTTPS</a>"), "should allow mixed-case https links")
    try assertTrue(html.contains("<a href=\"http://example.com\">HTTP</a>"), "should allow http links")
    try assertTrue(html.contains("<a href=\"mailto:user@example.com\">Mail</a>"), "should allow mailto links")
    try assertTrue(html.contains("<a href=\"#section\">Section</a>"), "should allow fragment-only # links")

    let blockedTargets = [
        "smb://",
        "SMB://",
        "file://",
        "shortcuts://",
        "ssh://",
        "x-apple.systempreferences:",
        "javascript:",
        "vbscript:",
        "data:text/html",
        "//example.com/path",
        "../secret",
        "/etc/passwd"
    ]
    for target in blockedTargets {
        try assertTrue(!html.contains(target), "should strip disallowed link target \(target)")
    }

    let preservedLabels = [
        "SMB", "UpperSMB", "File", "Shortcuts", "SSH", "Prefs",
        "JS", "VBS", "Data", "ProtoRel", "RelPath", "AbsPath"
    ]
    for label in preservedLabels {
        try assertTrue(html.contains(label), "should preserve plain text label \(label) for rejected link")
        try assertTrue(!html.contains(">\(label)</a>"), "should not wrap rejected link label \(label) in anchor tag")
    }
}

func testMarkdownHTMLCommentStrippingEdgeCasesAndLinearTime() throws {
    let adjacentMD = """
    <div>before<!-- first --><!-- second -->middle<!----><!---->after</div>
    """
    let adjacentParsed = MarkdownFormatter.render(markdown: adjacentMD, fileName: "adjacent-comments.md")
    try assertTrue(
        adjacentParsed.bodyHTML.contains("&lt;div&gt;beforemiddleafter&lt;/div&gt;"),
        "should strip multiple adjacent HTML comments while preserving surrounding text"
    )
    try assertTrue(!adjacentParsed.bodyHTML.contains("first"), "should remove first adjacent comment")
    try assertTrue(!adjacentParsed.bodyHTML.contains("second"), "should remove second adjacent comment")
    try assertTrue(!adjacentParsed.bodyHTML.contains("&lt;!--"), "should not leave comment delimiters")

    let unclosedInlineBlockMD = """
    <div>visible<!-- trailing unclosed comment without end
    """
    let unclosedBlockParsed = MarkdownFormatter.render(markdown: unclosedInlineBlockMD, fileName: "unclosed-block.md")
    try assertTrue(
        unclosedBlockParsed.bodyHTML.contains("&lt;div&gt;visible"),
        "should preserve content before unclosed HTML comment"
    )
    try assertTrue(
        !unclosedBlockParsed.bodyHTML.contains("trailing unclosed"),
        "should truncate unclosed trailing HTML comment to end of block"
    )

    let standaloneUnclosedMD = """
    Visible paragraph

    <!-- standalone unclosed comment at EOF
    """
    let standaloneParsed = MarkdownFormatter.render(markdown: standaloneUnclosedMD, fileName: "unclosed-eof.md")
    try assertTrue(
        standaloneParsed.bodyHTML.contains("Visible paragraph"),
        "should preserve preceding markdown content before standalone unclosed comment"
    )
    try assertTrue(
        !standaloneParsed.bodyHTML.contains("standalone unclosed"),
        "should strip standalone unclosed HTML comment"
    )

    let prefix = String(repeating: "a", count: 100_000)
    let comments = String(repeating: "<!---->", count: 50_000)
    let largeMD = "<div>\(prefix)\(comments)</div>\n"
    try assertTrue(largeMD.utf8.count < 512 * 1024, "test payload should stay under 512 KB default cap")

    let startTime = CFAbsoluteTimeGetCurrent()
    let largeParsed = MarkdownFormatter.render(markdown: largeMD, fileName: "many-comments.md")
    let elapsed = CFAbsoluteTimeGetCurrent() - startTime

    try assertTrue(
        largeParsed.bodyHTML.contains("&lt;div&gt;\(prefix)&lt;/div&gt;"),
        "should strip all 50,000 comments and preserve surrounding block content"
    )
    try assertTrue(!largeParsed.bodyHTML.contains("&lt;!--"), "should not leave any HTML comments behind")
    try assertTrue(
        elapsed < 5.0,
        "should strip 50,000 HTML comments in linear time (took \(String(format: "%.3f", elapsed))s)"
    )
}

func testMarkdownCommentsAndLineEndingNormalization() throws {
    let multiCommentMD = """
    <div><!-- first -->alpha<!--a--><!--b-->beta<!-- third --></div>

    Separator paragraph.

    <div><!-- c1 --><img src="./visible.png" alt="可见图"><!-- c2 --><!-- c3 --></div>
    """
    let multiParsed = MarkdownFormatter.render(markdown: multiCommentMD, fileName: "comments.md")
    try assertTrue(multiParsed.bodyHTML.contains("&lt;div&gt;alphabeta&lt;/div&gt;"), "should strip multiple and adjacent HTML comments in one pass")
    try assertTrue(!multiParsed.bodyHTML.contains("first") && !multiParsed.bodyHTML.contains("third"), "should remove all closed HTML comment payloads")
    try assertTrue(!multiParsed.bodyHTML.contains("<!--") && !multiParsed.bodyHTML.contains("&lt;!--"), "should not leave comment markers behind")
    try assertTrue(multiParsed.bodyHTML.contains("<div class=\"img-card-title\">可见图</div>"), "should still extract <img> surrounded by HTML comments")
    try assertTrue(!multiParsed.bodyHTML.contains("c1") && !multiParsed.bodyHTML.contains("c2") && !multiParsed.bodyHTML.contains("c3"), "should strip comments around <img>")

    let unclosedWithPrefix = MarkdownFormatter.render(
        markdown: "<div>kept-before-unclosed<!-- trailing unclosed comment",
        fileName: "unclosed.md"
    )
    try assertTrue(unclosedWithPrefix.bodyHTML.contains("kept-before-unclosed"), "should keep content before unclosed HTML comment")
    try assertTrue(!unclosedWithPrefix.bodyHTML.contains("trailing unclosed comment"), "should strip trailing unclosed HTML comment")
    try assertTrue(!unclosedWithPrefix.bodyHTML.contains("<!--") && !unclosedWithPrefix.bodyHTML.contains("&lt;!--"), "should strip unclosed comment opening marker")

    let onlyUnclosed = MarkdownFormatter.render(markdown: "<!-- unclosed only", fileName: "only-unclosed.md")
    try assertEqual(onlyUnclosed.bodyHTML, "", "should produce empty HTML for a block containing only an unclosed comment")

    let lfMD = "---\ntitle: Line Endings\n---\n\n# Heading\n\nFirst paragraph.\n\n- item 1\n- item 2\n"
    let crlfMD = lfMD.replacingOccurrences(of: "\n", with: "\r\n")
    let crMD = lfMD.replacingOccurrences(of: "\n", with: "\r")

    let lfParsed = MarkdownFormatter.render(markdown: lfMD, fileName: "lf.md")
    let crlfParsed = MarkdownFormatter.render(markdown: crlfMD, fileName: "crlf.md")
    let crParsed = MarkdownFormatter.render(markdown: crMD, fileName: "cr.md")

    try assertEqual(lfParsed.frontmatter, [MarkdownFrontmatterEntry(key: "title", value: "Line Endings")], "LF frontmatter should parse")
    try assertEqual(crlfParsed.frontmatter, lfParsed.frontmatter, "CRLF frontmatter should match LF")
    try assertEqual(crParsed.frontmatter, lfParsed.frontmatter, "CR frontmatter should match LF")
    try assertEqual(crlfParsed.bodyHTML, lfParsed.bodyHTML, "CRLF bodyHTML should match LF")
    try assertEqual(crParsed.bodyHTML, lfParsed.bodyHTML, "CR bodyHTML should match LF")
    try assertTrue(lfParsed.bodyHTML.contains("<h1>Heading</h1>"), "LF should render heading")
    try assertTrue(lfParsed.bodyHTML.contains("item 1") && lfParsed.bodyHTML.contains("item 2"), "LF should render list items")
}

func runShell(_ command: String) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    let errPipe = Pipe()
    process.standardError = errPipe
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
        let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        throw TestFailure(description: "Shell command failed (\(process.terminationStatus)): \(command)\n\(err)")
    }
}

func makeRawZipData(entries: [(nameBytes: [UInt8], payload: [UInt8], flags: UInt16)]) -> Data {
    var out = Data()
    func u16(_ v: UInt16) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 2)) }
    func u32(_ v: UInt32) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 4)) }

    var centralDir: [(offset: UInt32, nameBytes: [UInt8], payload: [UInt8], flags: UInt16)] = []
    for item in entries {
        let offset = UInt32(out.count)
        centralDir.append((offset, item.nameBytes, item.payload, item.flags))
        // Local File Header (method 0 = stored)
        u32(0x04034b50)
        u16(20)
        u16(item.flags)
        u16(0)
        u16(0)
        u16(0)
        u32(0)
        u32(UInt32(item.payload.count))
        u32(UInt32(item.payload.count))
        u16(UInt16(item.nameBytes.count))
        u16(0)
        out.append(contentsOf: item.nameBytes)
        out.append(contentsOf: item.payload)
    }

    let cdOffset = UInt32(out.count)
    for item in centralDir {
        u32(0x02014b50)
        u16(20)
        u16(20)
        u16(item.flags)
        u16(0)
        u16(0)
        u16(0)
        u32(0)
        u32(UInt32(item.payload.count))
        u32(UInt32(item.payload.count))
        u16(UInt16(item.nameBytes.count))
        u16(0)
        u16(0)
        u16(0)
        u16(0)
        u32(0)
        u32(item.offset)
        out.append(contentsOf: item.nameBytes)
    }
    let cdSize = UInt32(out.count) - cdOffset
    // EOCD
    u32(0x06054b50)
    u16(0)
    u16(0)
    u16(UInt16(entries.count))
    u16(UInt16(entries.count))
    u32(cdSize)
    u32(cdOffset)
    u16(0)
    return out
}

func testArchivePathDecoderUTF8AndGBKFallback() throws {
    let utf8Bytes = Array("文档/中文_😀.txt".utf8)
    try assertEqual(ArchivePathDecoder.decodeRawBytes(utf8Bytes), "文档/中文_😀.txt")

    // GB18030 bytes for "测试.txt"
    let gbkBytes: [UInt8] = [0xB2, 0xE2, 0xCA, 0xD4, 0x2E, 0x74, 0x78, 0x74]
    try assertEqual(ArchivePathDecoder.decodeRawBytes(gbkBytes), "测试.txt")
}

func testArchiveTreeBuilderSortingNoiseAndEncryptionPropagation() throws {
    let entries: [ArchiveRawEntry] = [
        ArchiveRawEntry(path: "./__MACOSX/._README.md", kind: .file, size: 120),
        ArchiveRawEntry(path: ".DS_Store", kind: .file, size: 6148),
        ArchiveRawEntry(path: "src/._main.swift", kind: .file, size: 200),
        ArchiveRawEntry(path: "file10.txt", kind: .file, size: 100),
        ArchiveRawEntry(path: "file2.txt", kind: .file, size: 20),
        ArchiveRawEntry(path: "secret\\key.pem", kind: .file, size: 512, isEncrypted: true),
        ArchiveRawEntry(path: "secret\\sub\\token.txt", kind: .file, size: 64, isEncrypted: true),
        ArchiveRawEntry(path: "mixed/public.txt", kind: .file, size: 10, isEncrypted: false),
        ArchiveRawEntry(path: "mixed/private.txt", kind: .file, size: 10, isEncrypted: true),
        ArchiveRawEntry(path: "empty_dir/", kind: .directory)
    ]

    let built = ArchiveTreeBuilder.buildTree(from: entries)
    try assertEqual(built.fileCount, 6)
    try assertEqual(built.folderCount, 4) // empty_dir, mixed, secret, secret/sub
    try assertEqual(built.encryptedFileCount, 3)
    try assertTrue(!built.allEntriesEncrypted, "archive has unencrypted files")

    // Folders come before files, natural-sorted
    let topNames = built.nodes.map(\.name)
    try assertEqual(topNames, ["empty_dir", "mixed", "secret", "file2.txt", "file10.txt"])

    let mixed = built.nodes[1]
    try assertTrue(!mixed.isEncrypted, "mixed folder should not be fully grayed")
    try assertEqual(mixed.children.map(\.name), ["private.txt", "public.txt"])
    try assertTrue(mixed.children[0].isEncrypted, "private.txt should be encrypted")
    try assertTrue(!mixed.children[1].isEncrypted, "public.txt should not be encrypted")

    let secret = built.nodes[2]
    try assertTrue(secret.isEncrypted, "fully encrypted folder should propagate muted state")
    try assertTrue(secret.children[0].isEncrypted, "nested encrypted subfolder should propagate muted state")
}

func testArchiveReaderZipTarTarGzAnd7zRealArchives() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let srcDir = tempDir.appendingPathComponent("payload", isDirectory: true)
    let subDir = srcDir.appendingPathComponent("src/中文目录", isDirectory: true)
    let macNoiseDir = srcDir.appendingPathComponent("__MACOSX", isDirectory: true)
    try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: macNoiseDir, withIntermediateDirectories: true)

    try Data("hello world".utf8).write(to: subDir.appendingPathComponent("说明.txt"))
    try Data("let x = 1\n".utf8).write(to: srcDir.appendingPathComponent("src/main.swift"))
    try Data("noise".utf8).write(to: srcDir.appendingPathComponent(".DS_Store"))
    try Data("noise".utf8).write(to: macNoiseDir.appendingPathComponent("._main.swift"))

    let quoted = tempDir.path.replacingOccurrences(of: "'", with: "'\\''")
    try runShell("cd '\(quoted)/payload' && zip -q -r ../demo.zip .")
    try runShell("cd '\(quoted)/payload' && tar -cf ../demo.tar .")
    try runShell("cd '\(quoted)/payload' && tar -czf ../demo.tar.gz .")
    try runShell("cd '\(quoted)/payload' && tar -cjf ../demo.tar.bz2 .")
    try runShell("cd '\(quoted)/payload' && tar -cJf ../demo.tar.xz .")
    try runShell("cd '\(quoted)/payload' && tar -cf ../demo.7z --format 7zip .")

    for name in ["demo.zip", "demo.tar", "demo.tar.gz", "demo.tar.bz2", "demo.tar.xz", "demo.7z"] {
        let archiveURL = tempDir.appendingPathComponent(name)
        let content = try ArchiveReader.load(url: archiveURL)
        guard case .archive(let data) = content else {
            throw TestFailure(description: "\(name) should decode as archive")
        }
        try assertEqual(data.fileCount, 2, "\(name) should contain 2 visible files")
        try assertTrue(data.filteredNoiseCount >= 2, "\(name) should filter __MACOSX and .DS_Store")

        let html = HTMLRenderer.renderArchive(data)
        try assertTrue(html.contains("<details class=\"folder\" open>"), "\(name) should render collapsible details tree")
        try assertTrue(html.contains("min-height: 26px;"), "\(name) archive rows and folder summaries should meet >=24px target size")
        try assertTrue(html.contains(".folder > summary:focus-visible"), "\(name) archive folder summaries should define focus-visible outline")
        try assertTrue(html.contains("中文目录"), "\(name) should preserve Chinese directory name")
        try assertTrue(html.contains("说明.txt"), "\(name) should preserve Chinese file name")
        try assertTrue(!html.contains("__MACOSX"), "\(name) should hide __MACOSX")
        try assertTrue(!html.contains(".DS_Store"), "\(name) should hide .DS_Store")
        try assertTrue(!html.contains("<footer class=\"footnote\">"), "\(name) normal archive should have no footnote clutter")
    }
}

func testArchiveReaderWindowsGBKAndEncryptedZip() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. Crafted ZIP with Windows GBK filename ("报告/测试.txt") and encrypted flag bit 0
    let gbkPath: [UInt8] = [0xB1, 0xA8, 0xB8, 0xE6, 0x2F, 0xB2, 0xE2, 0xCA, 0xD4, 0x2E, 0x74, 0x78, 0x74]
    let rawZip = makeRawZipData(entries: [
        (nameBytes: gbkPath, payload: Array("secret".utf8), flags: 0x0001)
    ])
    let gbkZipURL = tempDir.appendingPathComponent("gbk_enc.zip")
    try rawZip.write(to: gbkZipURL)

    let gbkContent = try ArchiveReader.load(url: gbkZipURL)
    guard case .archive(let gbkData) = gbkContent else {
        throw TestFailure(description: "gbk_enc.zip should decode as archive")
    }
    try assertEqual(gbkData.fileCount, 1)
    try assertTrue(gbkData.allEntriesEncrypted, "all entries should be marked encrypted")
    try assertEqual(gbkData.nodes.first?.name, "报告")
    try assertTrue(gbkData.nodes.first?.isEncrypted == true, "parent folder should inherit encrypted muted state")
    try assertEqual(gbkData.nodes.first?.children.first?.name, "测试.txt")

    let gbkHTML = HTMLRenderer.renderArchive(gbkData)
    try assertTrue(gbkHTML.contains("row-file is-encrypted"), "encrypted file row should be muted")
    try assertTrue(gbkHTML.contains("Encrypted archive"), "fully encrypted archive should show subtle footnote")

    // 2. Real partially-encrypted ZIP created via system `zip -P` (including encrypted __MACOSX/._* sidecar)
    let workDir = tempDir.appendingPathComponent("mix", isDirectory: true)
    try FileManager.default.createDirectory(at: workDir.appendingPathComponent("priv"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: workDir.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
    try Data("secret".utf8).write(to: workDir.appendingPathComponent("priv/a.txt"))
    try Data("secret2".utf8).write(to: workDir.appendingPathComponent("b.txt"))
    try Data("noise".utf8).write(to: workDir.appendingPathComponent("__MACOSX/._b.txt"))
    try Data("public".utf8).write(to: workDir.appendingPathComponent("pub.txt"))
    let quoted = workDir.path.replacingOccurrences(of: "'", with: "'\\''")
    try runShell("cd '\(quoted)' && zip -q -r -P pass123 ../mixed.zip priv __MACOSX b.txt && zip -q -u ../mixed.zip pub.txt")

    let mixedContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("mixed.zip"))
    guard case .archive(let mixedData) = mixedContent else {
        throw TestFailure(description: "mixed.zip should decode as archive")
    }
    try assertEqual(mixedData.fileCount, 3, "encrypted __MACOSX sidecar should not drop sibling entries")
    try assertEqual(mixedData.encryptedFileCount, 2)
    try assertTrue(!mixedData.allEntriesEncrypted, "mixed.zip has an unencrypted file")
    let mixedHTML = HTMLRenderer.renderArchive(mixedData)
    try assertTrue(mixedHTML.contains("2 encrypted files dimmed"), "partial encryption should show count footnote")

    // 3. Header-encrypted rendering check (e.g. 7z -mhe=on)
    let hdrEnc = ArchivePreviewData(
        fileName: "locked.7z",
        formatName: "7-Zip",
        totalArchiveSize: 4096,
        nodes: [],
        fileCount: 0,
        folderCount: 0,
        encryptedFileCount: 0,
        allEntriesEncrypted: true,
        isHeaderEncrypted: true,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 64,
        singleStreamFilter: nil
    )
    let hdrHTML = HTMLRenderer.renderArchive(hdrEnc)
    try assertTrue(hdrHTML.contains("Directory listing is encrypted and cannot be previewed"), "header-encrypted archive should show clean notice")
}

func testArchiveHTMLDeduplicatesSVGSymbols() throws {
    let tree = ArchivePreviewData(
        fileName: "bundle.zip",
        formatName: "ZIP",
        totalArchiveSize: 8192,
        nodes: [
            ArchiveTreeNode(
                name: "src",
                kind: .directory,
                children: [
                    ArchiveTreeNode(name: "main.swift", kind: .file, size: 1024),
                    ArchiveTreeNode(name: "secret.key", kind: .file, size: 256, isEncrypted: true),
                    ArchiveTreeNode(name: "latest", kind: .symlink(target: "main.swift"), size: 10)
                ]
            ),
            ArchiveTreeNode(name: "empty_dir", kind: .directory),
            ArchiveTreeNode(name: "README.md", kind: .file, size: 512)
        ],
        fileCount: 4,
        folderCount: 2,
        encryptedFileCount: 1,
        allEntriesEncrypted: false,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 8192,
        singleStreamFilter: nil
    )

    let html = HTMLRenderer.renderArchive(tree)
    try assertTrue(html.contains("<svg class=\"svg-sprite\" aria-hidden=\"true\"><defs>"), "should emit zero-size CSS hidden SVG symbol sprite")
    try assertTrue(!html.contains("style=\"display:none\""), "should avoid display:none on SVG sprite for WebKit compatibility")
    try assertEqual(countOccurrences(of: "<symbol id=\"sv-icon-chevron\"", in: html), 1, "chevron symbol should be defined once")
    try assertEqual(countOccurrences(of: "<symbol id=\"sv-icon-folder\"", in: html), 1, "folder symbol should be defined once")
    try assertEqual(countOccurrences(of: "<symbol id=\"sv-icon-file\"", in: html), 1, "file symbol should be defined once")

    try assertEqual(countOccurrences(of: "<use href=\"#sv-icon-chevron\"/>", in: html), 1, "non-empty folder should reference chevron symbol once")
    try assertEqual(countOccurrences(of: "<use href=\"#sv-icon-folder\"/>", in: html), 2, "each folder row should reference folder symbol")
    try assertEqual(countOccurrences(of: "<use href=\"#sv-icon-file\"/>", in: html), 4, "each file and symlink row should reference file symbol")
    try assertEqual(countOccurrences(of: "<path d=", in: html), 4, "SVG paths should only appear in the shared symbol definitions")

    let emptyArchive = ArchivePreviewData(
        fileName: "empty.zip",
        formatName: "ZIP",
        totalArchiveSize: 22,
        nodes: [],
        fileCount: 0,
        folderCount: 0,
        encryptedFileCount: 0,
        allEntriesEncrypted: false,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 22,
        singleStreamFilter: nil
    )
    let emptyHTML = HTMLRenderer.renderArchive(emptyArchive)
    try assertEqual(countOccurrences(of: "<symbol id=\"sv-icon-chevron\"", in: emptyHTML), 1, "empty archive should include shared sprite once")
    try assertEqual(countOccurrences(of: "<use href=\"#sv-icon-", in: emptyHTML), 0, "empty archive should emit no icon <use> references")
}

func testArchiveReaderBoundedLimitsAndStreamBudget() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. Entry count cap and exact-boundary non-truncation
    let entriesDir = tempDir.appendingPathComponent("many", isDirectory: true)
    try FileManager.default.createDirectory(at: entriesDir, withIntermediateDirectories: true)
    for i in 1...6 {
        try Data("file \(i)".utf8).write(to: entriesDir.appendingPathComponent("f\(i).txt"))
    }
    let quoted = entriesDir.path.replacingOccurrences(of: "'", with: "'\\''")
    try runShell("cd '\(quoted)' && zip -q ../many.zip f*.txt")
    let manyZip = tempDir.appendingPathComponent("many.zip")

    let capped = try ArchiveReader.load(url: manyZip, limits: ArchiveScanLimits(maxEntries: 3))
    guard case .archive(let cappedData) = capped else {
        throw TestFailure(description: "many.zip should decode as archive")
    }
    try assertEqual(cappedData.fileCount, 3)
    try assertTrue(cappedData.stoppedByEntryLimit, "should stop at maxEntries=3")
    let cappedHTML = HTMLRenderer.renderArchive(cappedData)
    try assertTrue(cappedHTML.contains("entry limit"), "should emit entry-limit footnote")

    let exact = try ArchiveReader.load(url: manyZip, limits: ArchiveScanLimits(maxEntries: 6))
    guard case .archive(let exactData) = exact else {
        throw TestFailure(description: "many.zip should decode as archive")
    }
    try assertEqual(exactData.fileCount, 6)
    try assertTrue(!exactData.stoppedByEntryLimit, "exact count should not report false truncation")

    // 2. Compressed stream scan byte budget on a tar.gz with a large incompressible first file
    let bigDir = tempDir.appendingPathComponent("bigtar", isDirectory: true)
    try FileManager.default.createDirectory(at: bigDir, withIntermediateDirectories: true)
    var randomBytes = [UInt8](repeating: 0, count: 160 * 1024)
    var state: UInt64 = 0x9E3779B97F4A7C15
    for i in 0..<randomBytes.count {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        randomBytes[i] = UInt8(truncatingIfNeeded: state >> 56)
    }
    try Data(randomBytes).write(to: bigDir.appendingPathComponent("01_weights.bin"))
    try Data("tail".utf8).write(to: bigDir.appendingPathComponent("02_tail.txt"))
    let quotedBig = bigDir.path.replacingOccurrences(of: "'", with: "'\\''")
    try runShell("cd '\(quotedBig)' && tar -czf ../big.tar.gz 01_weights.bin 02_tail.txt")

    let budgeted = try ArchiveReader.load(
        url: tempDir.appendingPathComponent("big.tar.gz"),
        limits: ArchiveScanLimits(maxEntries: 100, maxScanBytes: 16 * 1024, maxScanDurationSeconds: 2.0)
    )
    guard case .archive(let budgetedData) = budgeted else {
        throw TestFailure(description: "big.tar.gz should decode as archive")
    }
    try assertTrue(budgetedData.stoppedByScanBudget, "should stop by compressed stream read budget")
    try assertEqual(budgetedData.fileCount, 1, "should keep first entry discovered before hitting budget")
    let budgetHTML = HTMLRenderer.renderArchive(budgetedData)
    try assertTrue(budgetHTML.contains("Scanned first"), "should show compressed-stream scan cap footnote")

    // 3. Highly compressed zero-filled streaming archive (decompression bomb) hits decompressed byte budget
    let bombDir = tempDir.appendingPathComponent("bombtar", isDirectory: true)
    try FileManager.default.createDirectory(at: bombDir, withIntermediateDirectories: true)
    try Data(count: 4 * 1024 * 1024).write(to: bombDir.appendingPathComponent("01_zeros.bin"))
    try Data("after".utf8).write(to: bombDir.appendingPathComponent("02_after.txt"))
    let quotedBomb = bombDir.path.replacingOccurrences(of: "'", with: "'\\''")
    try runShell("cd '\(quotedBomb)' && tar -czf ../bomb.tar.gz 01_zeros.bin 02_after.txt")

    let bombStartNs = DispatchTime.now().uptimeNanoseconds
    let bombResult = try ArchiveReader.load(
        url: tempDir.appendingPathComponent("bomb.tar.gz"),
        limits: ArchiveScanLimits(
            maxEntries: 100,
            maxScanBytes: 16 * 1024 * 1024,
            maxDecompressedScanBytes: 128 * 1024,
            maxScanDurationSeconds: 1.0
        )
    )
    let bombElapsedSec = Double(DispatchTime.now().uptimeNanoseconds - bombStartNs) / 1_000_000_000.0
    try assertTrue(bombElapsedSec < 1.0, "decompression bomb scan should finish within time budget (took \(bombElapsedSec)s)")
    guard case .archive(let bombData) = bombResult else {
        throw TestFailure(description: "bomb.tar.gz should decode as archive")
    }
    try assertTrue(bombData.stoppedByScanBudget, "highly compressed archive should stop by decompressed scan budget")
    try assertEqual(bombData.fileCount, 1, "should retain first entry discovered before exceeding decompressed budget")
    try assertEqual(bombData.nodes.first?.name, "01_zeros.bin")
    let bombHTML = HTMLRenderer.renderArchive(bombData)
    try assertTrue(bombHTML.contains("Scanned first"), "should show scan budget footnote after decompressed cap")

    // 3b. Exact decompressed budget boundary must not falsely flag stoppedByScanBudget
    let exactBudgetDir = tempDir.appendingPathComponent("exact_budget_tar", isDirectory: true)
    try FileManager.default.createDirectory(at: exactBudgetDir, withIntermediateDirectories: true)
    try Data(count: 128 * 1024).write(to: exactBudgetDir.appendingPathComponent("01_exact.bin"))
    try Data().write(to: exactBudgetDir.appendingPathComponent("02_empty.txt"))
    let quotedExact = exactBudgetDir.path.replacingOccurrences(of: "'", with: "'\\''")
    try runShell("cd '\(quotedExact)' && tar -czf ../exact_budget.tar.gz 01_exact.bin 02_empty.txt")

    let exactBudgetResult = try ArchiveReader.load(
        url: tempDir.appendingPathComponent("exact_budget.tar.gz"),
        limits: ArchiveScanLimits(
            maxEntries: 100,
            maxScanBytes: 16 * 1024 * 1024,
            maxDecompressedScanBytes: 128 * 1024,
            maxScanDurationSeconds: 1.0
        )
    )
    guard case .archive(let exactBudgetData) = exactBudgetResult else {
        throw TestFailure(description: "exact_budget.tar.gz should decode as archive")
    }
    try assertTrue(!exactBudgetData.stoppedByScanBudget, "entry finishing at exact decompressed byte budget should not report truncation")
    try assertEqual(exactBudgetData.fileCount, 2, "should include trailing empty entry after exact-budget entry")

    // 4. Second pass (extractSingleEntryPreview) with a large highly compressed noise entry before a .jsonl entry
    let noiseBombDir = tempDir.appendingPathComponent("noise_bomb_tar", isDirectory: true)
    try FileManager.default.createDirectory(at: noiseBombDir, withIntermediateDirectories: true)
    try Data(count: 300 * 1024).write(to: noiseBombDir.appendingPathComponent(".DS_Store"))
    try Data("{\"id\":1,\"msg\":\"hello\"}\n".utf8).write(to: noiseBombDir.appendingPathComponent("events.jsonl"))
    let quotedNoiseBomb = noiseBombDir.path.replacingOccurrences(of: "'", with: "'\\''")
    try runShell("cd '\(quotedNoiseBomb)' && tar -czf ../noise_bomb.tar.gz .DS_Store events.jsonl")

    let effective = SpaceViewerConfig(maxLines: 10, maxSizeKB: 64).effective()
    let pass2StartNs = DispatchTime.now().uptimeNanoseconds
    let pass2Budgeted = try ArchiveReader.load(
        url: tempDir.appendingPathComponent("noise_bomb.tar.gz"),
        config: effective,
        limits: ArchiveScanLimits(
            maxEntries: 100,
            maxScanBytes: 16 * 1024 * 1024,
            maxDecompressedScanBytes: 400 * 1024,
            maxScanDurationSeconds: 1.0
        )
    )
    let pass2ElapsedSec = Double(DispatchTime.now().uptimeNanoseconds - pass2StartNs) / 1_000_000_000.0
    try assertTrue(pass2ElapsedSec < 1.0, "second-pass preview extraction should stay within time budget (took \(pass2ElapsedSec)s)")
    guard case .archive(let fallbackData) = pass2Budgeted else {
        throw TestFailure(description: "noise_bomb.tar.gz should fall back to archive view when second pass exceeds decompressed budget")
    }
    try assertEqual(fallbackData.fileCount, 1, "archive fallback should retain the single visible jsonl entry")
    try assertEqual(fallbackData.nodes.first?.name, "events.jsonl")
    try assertEqual(fallbackData.filteredNoiseCount, 1)

    let pass2WithinBudget = try ArchiveReader.load(
        url: tempDir.appendingPathComponent("noise_bomb.tar.gz"),
        config: effective,
        limits: ArchiveScanLimits(
            maxEntries: 100,
            maxScanBytes: 16 * 1024 * 1024,
            maxDecompressedScanBytes: 1024 * 1024,
            maxScanDurationSeconds: 1.0
        )
    )
    guard case .jsonl(let inlineJSONL) = pass2WithinBudget else {
        throw TestFailure(description: "noise_bomb.tar.gz should render inline JSONL when both passes fit within decompressed budget")
    }
    try assertEqual(inlineJSONL.records.count, 1)
}

func testArchiveReaderSingleCompressedStreamsAndEdgeCases() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. Single-file .jsonl.gz reuses JSONL formatter
    let jsonlURL = tempDir.appendingPathComponent("events.jsonl")
    let jsonlText = "{\"id\":1,\"msg\":\"你好\"}\n{\"id\":2,\"msg\":\"世界\"}\n{\"id\":3,\"msg\":\"跳过\"}\n"
    try Data(jsonlText.utf8).write(to: jsonlURL)
    let quoted = tempDir.path.replacingOccurrences(of: "'", with: "'\\''")
    try runShell("cd '\(quoted)' && gzip -c events.jsonl > events.jsonl.gz")

    let effective = SpaceViewerConfig(maxLines: 2, maxSizeKB: 64).effective()
    let gzJsonl = try ArchiveReader.load(url: tempDir.appendingPathComponent("events.jsonl.gz"), config: effective)
    guard case .jsonl(let parsedJSONL) = gzJsonl else {
        throw TestFailure(description: "events.jsonl.gz should route to JSONL preview")
    }
    try assertEqual(parsedJSONL.records.count, 2)
    try assertTrue(parsedJSONL.stoppedByLineLimit, "should honor max_lines on .jsonl.gz")
    try assertTrue(parsedJSONL.records[0].text.contains("你好"), "should decode UTF-8 JSONL inside gzip")

    // 2. Non-tar non-jsonl single compressed file (backup.sql.gz)
    try Data("SELECT 1;\n".utf8).write(to: tempDir.appendingPathComponent("backup.sql"))
    try runShell("cd '\(quoted)' && gzip -c backup.sql > backup.sql.gz")
    let gzSQL = try ArchiveReader.load(url: tempDir.appendingPathComponent("backup.sql.gz"), config: effective)
    guard case .archive(let sqlData) = gzSQL else {
        throw TestFailure(description: "backup.sql.gz should render as single-item archive")
    }
    try assertEqual(sqlData.fileCount, 1)
    try assertEqual(sqlData.nodes.first?.name, "backup.sql")
    try assertEqual(sqlData.singleStreamFilter, "gzip")
    let sqlHTML = HTMLRenderer.renderArchive(sqlData)
    try assertTrue(sqlHTML.contains("Single-file gzip stream"), "should explain single compressed stream")

    // 3. Noise-only archive
    let noiseDir = tempDir.appendingPathComponent("noise_only", isDirectory: true)
    try FileManager.default.createDirectory(at: noiseDir, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: noiseDir.appendingPathComponent(".DS_Store"))
    try runShell("cd '\(quoted)/noise_only' && zip -q ../noise_only.zip .DS_Store")
    let noiseContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("noise_only.zip"))
    guard case .archive(let noiseData) = noiseContent else {
        throw TestFailure(description: "noise_only.zip should decode as archive")
    }
    try assertTrue(noiseData.isEmpty, "noise-only archive should have empty visible tree")
    try assertEqual(noiseData.filteredNoiseCount, 1)
    let noiseHTML = HTMLRenderer.renderArchive(noiseData)
    try assertTrue(noiseHTML.contains("Only system metadata files"), "should explain filtered noise when empty")

    // 4. Corrupt / unrecognized file renamed .zip
    let corruptURL = tempDir.appendingPathComponent("broken.zip")
    try Data("this is definitely not a zip archive".utf8).write(to: corruptURL)
    var threwExpected = false
    do {
        _ = try ArchiveReader.load(url: corruptURL)
    } catch let err as ArchiveReadError {
        threwExpected = (err == .unrecognizedFormat)
    }
    try assertTrue(threwExpected, "corrupt non-archive file should throw unrecognizedFormat")
}

func testCSVParserQuotesGBKAndLimits() throws {
    let longText = String(repeating: "长", count: 60)
    let csv = "\u{FEFF}条目号,标题,说明,额外列\n"
        + "1,\"包含,逗号和\"\"引号\"\"\",\"第一行\n第二行\",extra1\n"
        + "2,普通文本,\"\(longText)\",extra2\n"
        + "3,第三条,短,extra3\n"
    let head = HeadBytesResult(
        data: Data(csv.utf8),
        totalFileSize: UInt64(csv.utf8.count),
        bytesRead: csv.utf8.count,
        truncatedBySizeLimit: false
    )
    let config = SpaceViewerConfig(maxLines: 2, maxSizeKB: 64).effective()
    let parsed = CSVParser.parse(
        head: head,
        fileName: "table.csv.zip",
        isTSV: false,
        config: config,
        maxColumns: 3,
        maxCellChars: 20,
        sourceDescription: "From archive: table.csv",
        totalSizeLabelPrefix: "uncompressed"
    )
    try assertEqual(parsed.encodingName, "UTF-8")
    try assertEqual(parsed.headers?.map(\CSVCell.displayText), ["条目号", "标题", "说明"])
    try assertEqual(parsed.rows.count, 2)
    try assertEqual(parsed.displayedColumnCount, 3)
    try assertEqual(parsed.totalDetectedColumns, 4)
    try assertTrue(parsed.stoppedByLineLimit, "should stop by max_lines")
    try assertEqual(parsed.rows[0][1].displayText, "包含,逗号和\"引号\"")
    try assertEqual(parsed.rows[0][2].displayText, "第一行\n第二行")
    try assertTrue(parsed.rows[1][2].isTruncated, "long cell should be truncated")

    let html = HTMLRenderer.renderCSV(parsed, config: config)
    try assertTrue(html.contains("<table class=\"csv-table\">"), "should render monochrome CSV table")
    try assertTrue(html.contains("scroll-padding-top: 44px;"), "should set scroll-padding-top for sticky CSV header")
    try assertTrue(html.contains("min-height: 24px;") && html.contains("min-width: 24px;"), "should enforce 24x24px minimum target size on CSV disclosure summary")
    try assertTrue(html.contains(".cell-expand summary:focus-visible"), "should define focus-visible outline on CSV disclosure summary")
    try assertTrue(html.contains("cell-expand"), "should render details expansion for truncated cell")
    try assertTrue(html.contains("From archive: table.csv"), "should include archive origin footnote")
    try assertTrue(html.contains("Showing 3 of 4 columns"), "should mention clipped columns in footnote")

    // GB18030/GBK decoding + byte-budget partial tail row drop
    let gbkText = "条目号,标注员,团队\n18,陈琴,整数智能\n19,王娜娜,云杉众测\n20,半截"
    let gbEncodingRaw = CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
    )
    let gbData = try unwrap(gbkText.data(using: String.Encoding(rawValue: gbEncodingRaw)), "encode GB18030")
    let gbkHead = HeadBytesResult(
        data: gbData,
        totalFileSize: 4096,
        bytesRead: gbData.count,
        truncatedBySizeLimit: true
    )
    let gbkParsed = CSVParser.parse(head: gbkHead, fileName: "gbk.csv.zip", config: config)
    try assertEqual(gbkParsed.encodingName, "GB18030/GBK")
    try assertEqual(gbkParsed.headers?.map(\CSVCell.displayText), ["条目号", "标注员", "团队"])
    try assertEqual(gbkParsed.rows.count, 2, "truncated partial tail row should be dropped cleanly")
    try assertEqual(gbkParsed.rows[0].map(\CSVCell.displayText), ["18", "陈琴", "整数智能"])
    let gbkHTML = HTMLRenderer.renderCSV(gbkParsed, config: config)
    try assertTrue(gbkHTML.contains("GB18030/GBK"), "should show encoding in footnote when non-UTF-8")

    // UTF-8 BOM with truncated multi-byte UTF-8 tail (zero-copy slice + trimIncompleteUTF8Tail + tail row drop)
    var bomTruncatedData = Data([0xEF, 0xBB, 0xBF])
    bomTruncatedData.append(Data("列1,列2\n甲,完整\n乙,".utf8))
    // Append first 2 bytes of 3-byte UTF-8 character '中' (0xE4 0xB8 0xAD)
    bomTruncatedData.append(contentsOf: [0xE4, 0xB8])
    let bomTruncatedHead = HeadBytesResult(
        data: bomTruncatedData,
        totalFileSize: 4096,
        bytesRead: bomTruncatedData.count,
        truncatedBySizeLimit: true
    )
    let bomTruncatedParsed = CSVParser.parse(
        head: bomTruncatedHead,
        fileName: "bom_truncated.csv",
        config: SpaceViewerConfig(maxLines: 10, maxSizeKB: 64).effective()
    )
    try assertEqual(bomTruncatedParsed.encodingName, "UTF-8")
    try assertEqual(bomTruncatedParsed.headers?.map(\CSVCell.displayText), ["列1", "列2"])
    try assertEqual(bomTruncatedParsed.rows.count, 1, "incomplete trailing row after BOM slice trim should be dropped")
    try assertEqual(bomTruncatedParsed.rows[0].map(\CSVCell.displayText), ["甲", "完整"])
    try assertTrue(bomTruncatedParsed.stoppedBySizeLimit, "should report size-limit truncation")

    // CRLF newlines, escaped quotes, trailing CR, and exact maxRows boundary
    let crlfCSV = "id,note\r\n1,\"say \"\"hi\"\"\r\nline2\"\r\n2,tail\r"
    let crlfHead = HeadBytesResult(
        data: Data(crlfCSV.utf8),
        totalFileSize: UInt64(crlfCSV.utf8.count),
        bytesRead: crlfCSV.utf8.count,
        truncatedBySizeLimit: false
    )
    let exactTwoConfig = SpaceViewerConfig(maxLines: 2, maxSizeKB: 64).effective()
    let crlfParsed = CSVParser.parse(head: crlfHead, fileName: "crlf.csv", config: exactTwoConfig)
    try assertEqual(crlfParsed.headers?.map(\CSVCell.displayText), ["id", "note"])
    try assertEqual(crlfParsed.rows.count, 2)
    try assertEqual(crlfParsed.rows[0][1].displayText, "say \"hi\"\r\nline2")
    try assertEqual(crlfParsed.rows[1].map(\CSVCell.displayText), ["2", "tail"])
    try assertTrue(!crlfParsed.stoppedByLineLimit, "exact maxRows ending with trailing CR should not set stoppedByLineLimit")

    let exactNoTrailingNewlineCSV = "id,note\r\n1,one\r\n2,two"
    let exactNoNLHead = HeadBytesResult(
        data: Data(exactNoTrailingNewlineCSV.utf8),
        totalFileSize: UInt64(exactNoTrailingNewlineCSV.utf8.count),
        bytesRead: exactNoTrailingNewlineCSV.utf8.count,
        truncatedBySizeLimit: false
    )
    let exactNoNLParsed = CSVParser.parse(head: exactNoNLHead, fileName: "exact.csv", config: exactTwoConfig)
    try assertEqual(exactNoNLParsed.rows.count, 2)
    try assertTrue(!exactNoNLParsed.stoppedByLineLimit, "exact maxRows without trailing newline should not set stoppedByLineLimit")

    // Multi-byte CJK + emoji grapheme-safe cell truncation
    let emojiCell = String(repeating: "👨‍👩‍👧‍👦中", count: 15) // 30 Characters
    let unicodeCSV = "k,v\n1,\(emojiCell)\n"
    let unicodeHead = HeadBytesResult(
        data: Data(unicodeCSV.utf8),
        totalFileSize: UInt64(unicodeCSV.utf8.count),
        bytesRead: unicodeCSV.utf8.count,
        truncatedBySizeLimit: false
    )
    let unicodeParsed = CSVParser.parse(
        head: unicodeHead,
        fileName: "unicode.csv",
        config: exactTwoConfig,
        maxCellChars: 20
    )
    try assertEqual(unicodeParsed.rows.count, 1)
    try assertTrue(unicodeParsed.rows[0][1].isTruncated, "30-character CJK/emoji cell should truncate at 20 characters")
    try assertEqual(unicodeParsed.rows[0][1].displayText.count, 20)
    try assertEqual(unicodeParsed.rows[0][1].displayText, String(repeating: "👨‍👩‍👧‍👦中", count: 10))
    try assertEqual(unicodeParsed.rows[0][1].fullText, emojiCell)

    // Early exit on a large multi-megabyte UTF-8 BOM buffer without scanning trailing rows
    var largeData = Data([0xEF, 0xBB, 0xBF])
    largeData.append(Data("c1,c2,c3,c4\r\n".utf8))
    let rowChunk = Data("alpha,beta,gamma,delta_extra_payload_0123456789abcdef0123456789abcdef\r\n".utf8)
    let targetBytes = 4 * 1024 * 1024
    largeData.reserveCapacity(targetBytes + rowChunk.count)
    while largeData.count < targetBytes {
        largeData.append(rowChunk)
    }
    let largeHead = HeadBytesResult(
        data: largeData,
        totalFileSize: UInt64(largeData.count),
        bytesRead: largeData.count,
        truncatedBySizeLimit: false
    )
    let largeParsed = CSVParser.parse(
        head: largeHead,
        fileName: "large.csv",
        config: SpaceViewerConfig(maxLines: 5, maxSizeKB: 8192).effective(),
        maxColumns: 3
    )
    try assertEqual(largeParsed.encodingName, "UTF-8")
    try assertEqual(largeParsed.headers?.map(\CSVCell.displayText), ["c1", "c2", "c3"])
    try assertEqual(largeParsed.rows.count, 5)
    try assertEqual(largeParsed.displayedColumnCount, 3)
    try assertEqual(largeParsed.totalDetectedColumns, 4)
    try assertTrue(largeParsed.stoppedByLineLimit, "large buffer should stop early at max_lines")
}

func testArchiveSingleFileJSONLZipAndCSVZip() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let quoted = tempDir.path.replacingOccurrences(of: "'", with: "'\\''")
    let effective = SpaceViewerConfig(maxLines: 2, maxSizeKB: 64).effective()

    // 1. Single-file books.jsonl.zip with Finder __MACOSX noise -> directly previewed as JSONL
    let jsonlWork = tempDir.appendingPathComponent("jsonl_zip_src", isDirectory: true)
    try FileManager.default.createDirectory(at: jsonlWork.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
    let jsonlBody = "{\"isbn\":\"1\",\"title\":\"中文第一条\"}\n{\"isbn\":\"2\",\"title\":\"中文第二条\"}\n{\"isbn\":\"3\",\"title\":\"跳过\"}\n"
    try Data(jsonlBody.utf8).write(to: jsonlWork.appendingPathComponent("books.jsonl"))
    try Data("appledouble".utf8).write(to: jsonlWork.appendingPathComponent("__MACOSX/._books.jsonl"))
    try runShell("cd '\(quoted)/jsonl_zip_src' && zip -q -r ../books.jsonl.zip .")

    let jsonlZipContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("books.jsonl.zip"), config: effective)
    guard case .jsonl(let parsedJSONL) = jsonlZipContent else {
        throw TestFailure(description: "books.jsonl.zip should route directly to JSONL preview")
    }
    try assertEqual(parsedJSONL.records.count, 2)
    try assertTrue(parsedJSONL.stoppedByLineLimit, "should respect max_lines inside jsonl.zip")
    try assertEqual(parsedJSONL.sourceDescription, "From archive: books.jsonl")
    let jsonlZipHTML = HTMLRenderer.renderJSONL(parsedJSONL, config: effective)
    try assertTrue(jsonlZipHTML.contains("中文第一条"), "should format UTF-8 JSONL from zip")
    try assertTrue(jsonlZipHTML.contains("From archive: books.jsonl"), "should include archive source footnote")

    // 2. Single-file CSV wrapped inside a single directory + .DS_Store -> directly previewed as CSV
    let csvWork = tempDir.appendingPathComponent("csv_zip_src/export", isDirectory: true)
    try FileManager.default.createDirectory(at: csvWork, withIntermediateDirectories: true)
    let csvBody = "条目号,标注员,状态\n18,陈琴,已标注\n21,王娜娜,已标注\n25,吴念,待审\n"
    try Data(csvBody.utf8).write(to: csvWork.appendingPathComponent("report.csv"))
    try Data("ds".utf8).write(to: tempDir.appendingPathComponent("csv_zip_src/.DS_Store"))
    try runShell("cd '\(quoted)/csv_zip_src' && zip -q -r ../report.csv.zip .")

    let csvZipContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("report.csv.zip"), config: effective)
    guard case .csv(let parsedCSV) = csvZipContent else {
        throw TestFailure(description: "report.csv.zip should route directly to CSV preview")
    }
    try assertEqual(parsedCSV.headers?.map(\CSVCell.displayText), ["条目号", "标注员", "状态"])
    try assertEqual(parsedCSV.rows.count, 2)
    try assertTrue(parsedCSV.stoppedByLineLimit, "should respect max_lines inside csv.zip")
    try assertEqual(parsedCSV.sourceDescription, "From archive: export/report.csv")
    let csvZipHTML = HTMLRenderer.renderCSV(parsedCSV, config: effective)
    try assertTrue(csvZipHTML.contains("From archive: export/report.csv"), "should show wrapped entry path in footnote")
    try assertTrue(csvZipHTML.contains("陈琴"), "should render Chinese CSV cells from zip")

    // 3. Single-file compressed stream: report.csv.gz -> directly previewed as CSV
    try Data(csvBody.utf8).write(to: tempDir.appendingPathComponent("stream.csv"))
    try runShell("cd '\(quoted)' && gzip -c stream.csv > stream.csv.gz")
    let gzCSVContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("stream.csv.gz"), config: effective)
    guard case .csv(let gzCSV) = gzCSVContent else {
        throw TestFailure(description: "stream.csv.gz should route directly to CSV preview")
    }
    try assertEqual(gzCSV.rows.count, 2)
    try assertEqual(gzCSV.sourceDescription, "From gzip stream")

    // 4. Multi-file archive containing CSV + JSONL -> must stay as archive directory tree
    let multiWork = tempDir.appendingPathComponent("multi_src", isDirectory: true)
    try FileManager.default.createDirectory(at: multiWork, withIntermediateDirectories: true)
    try Data(csvBody.utf8).write(to: multiWork.appendingPathComponent("a.csv"))
    try Data(jsonlBody.utf8).write(to: multiWork.appendingPathComponent("b.jsonl"))
    try runShell("cd '\(quoted)/multi_src' && zip -q -r ../multi.zip .")

    let multiContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("multi.zip"), config: effective)
    guard case .archive(let multiArchive) = multiContent else {
        throw TestFailure(description: "multi.zip with 2 files should remain an archive tree preview")
    }
    try assertEqual(multiArchive.fileCount, 2)

    // 5. Encrypted single-file CSV zip -> must remain encrypted archive tree without error
    let encWork = tempDir.appendingPathComponent("enc_csv_src", isDirectory: true)
    try FileManager.default.createDirectory(at: encWork, withIntermediateDirectories: true)
    try Data(csvBody.utf8).write(to: encWork.appendingPathComponent("secret.csv"))
    try runShell("cd '\(quoted)/enc_csv_src' && zip -q -P pass123 ../secret.csv.zip secret.csv")

    let encContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("secret.csv.zip"), config: effective)
    guard case .archive(let encArchive) = encContent else {
        throw TestFailure(description: "encrypted secret.csv.zip should remain an encrypted archive tree")
    }
    try assertTrue(encArchive.allEntriesEncrypted, "encrypted single-file csv.zip should stay muted")
}

func testPreviewSizeEstimatorContentHuggingAndBounds() throws {
    let config = SpaceViewerConfig.default.effective()

    // 1. JSONL: empty -> compact, short -> compact, typical books -> tighter width & tall height, wide -> clamped
    let emptyJSONL = JSONLFormatter.format(
        head: HeadLinesResult(lines: [], totalFileSize: 0, bytesRead: 0, stoppedByLineLimit: false, stoppedBySizeLimit: false, hasMoreData: false),
        fileName: "empty.jsonl",
        config: config
    )
    try assertEqual(PreviewSizeEstimator.estimateJSONL(emptyJSONL, config: config), PreviewSizeEstimator.emptySize)

    let shortLine = HeadLine(lineNumber: 1, data: Data(#"{"id":1,"ok":true}"#.utf8), truncatedByLineLimit: false, truncatedBySizeLimit: false)
    let shortJSONL = JSONLFormatter.format(
        head: HeadLinesResult(lines: [shortLine], totalFileSize: 18, bytesRead: 18, stoppedByLineLimit: false, stoppedBySizeLimit: false, hasMoreData: false),
        fileName: "short.jsonl",
        config: config
    )
    let shortJSONLSize = PreviewSizeEstimator.estimateJSONL(shortJSONL, config: config)
    try assertEqual(shortJSONLSize.width, 460.0, "short JSONL should hug min width")
    try assertEqual(shortJSONLSize.height, 260.0, "short JSONL should hug min height")

    var tallLines: [HeadLine] = []
    for i in 1...12 {
        let payload = #"{"isbn":"9787547714416","uri":"tos://dev-bucket/徐洋/pdf/data/book_1886_20261207/pdf/9787547714416.pdf","title":"中文书名 \#(i)"}"#
        tallLines.append(HeadLine(lineNumber: i, data: Data(payload.utf8), truncatedByLineLimit: false, truncatedBySizeLimit: false))
    }
    let tallJSONL = JSONLFormatter.format(
        head: HeadLinesResult(lines: tallLines, totalFileSize: 2048, bytesRead: 2048, stoppedByLineLimit: false, stoppedBySizeLimit: false, hasMoreData: false),
        fileName: "books.jsonl",
        config: config
    )
    let tallJSONLSize = PreviewSizeEstimator.estimateJSONL(tallJSONL, config: config)
    try assertTrue(tallJSONLSize.width >= 620 && tallJSONLSize.width <= 760, "typical JSONL should hug record width without excess right whitespace (got \(tallJSONLSize.width))")
    try assertEqual(tallJSONLSize.height, 880.0, "multi-record JSONL should expand to tall portrait comfort")

    // 2. Markdown: short note -> compact, long prose -> 760x880, wide code block -> wider up to 860
    let shortMD = MarkdownFormatter.render(markdown: "# 纪要\n\n- 确认发布\n- 更新文档\n", fileName: "note.md")
    let shortMDSize = PreviewSizeEstimator.estimateMarkdown(shortMD)
    try assertEqual(shortMDSize.width, 500.0, "short Markdown note should open compactly")
    try assertTrue(shortMDSize.height <= 320.0, "short Markdown note should not waste vertical space (got \(shortMDSize.height))")

    let longParagraph = String(repeating: "这是一段用于测试长文档排版的 Markdown 正文内容。", count: 8) + "\n\n"
    let longMD = MarkdownFormatter.render(markdown: "# 长文档\n\n" + String(repeating: longParagraph, count: 14), fileName: "doc.md")
    let longMDSize = PreviewSizeEstimator.estimateMarkdown(longMD)
    try assertEqual(longMDSize.width, 760.0, "standard prose Markdown should hug 760px measure without dead side margins")
    try assertEqual(longMDSize.height, 880.0, "long Markdown should expand to 880px height")

    let wideCodeLine = "let veryLongConfigurationIdentifier = SpaceViewerPreviewConfiguration(maxLines: 100, maxSizeKB: 512, enableArchiveDirectPreview: true)"
    let wideCodeMD = MarkdownFormatter.render(markdown: "```swift\n\(wideCodeLine)\n```\n", fileName: "code.md")
    let wideCodeMDSize = PreviewSizeEstimator.estimateMarkdown(wideCodeMD)
    try assertTrue(wideCodeMDSize.width > 760.0 && wideCodeMDSize.width <= 860.0, "wide code Markdown should widen smoothly up to 860px (got \(wideCodeMDSize.width))")

    // 3. Archive: encrypted/empty -> 420x220, short -> compact width, deep/long -> wider & tall
    let hdrEnc = ArchivePreviewData(
        fileName: "locked.7z",
        formatName: "7-Zip",
        totalArchiveSize: 1024,
        nodes: [],
        fileCount: 0,
        folderCount: 0,
        encryptedFileCount: 0,
        allEntriesEncrypted: true,
        isHeaderEncrypted: true,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 64,
        singleStreamFilter: nil
    )
    try assertEqual(PreviewSizeEstimator.estimateArchive(hdrEnc), PreviewCanvasSize(width: 420, height: 220))

    let smallNodes = [
        ArchiveTreeNode(name: "README.md", kind: .file, size: 1024),
        ArchiveTreeNode(name: "main.swift", kind: .file, size: 2048)
    ]
    let smallArchive = ArchivePreviewData(
        fileName: "small.zip",
        formatName: "ZIP",
        totalArchiveSize: 2048,
        nodes: smallNodes,
        fileCount: 2,
        folderCount: 0,
        encryptedFileCount: 0,
        allEntriesEncrypted: false,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 2048,
        singleStreamFilter: nil
    )
    let smallArchiveSize = PreviewSizeEstimator.estimateArchive(smallArchive)
    try assertEqual(smallArchiveSize.width, 440.0, "small archive should avoid giant blank gap between name and size")
    try assertEqual(smallArchiveSize.height, 240.0, "small archive should stay compact vertically")

    let manyNodes = (1...45).map { idx in
        ArchiveTreeNode(name: "dataset_partition_2026_12_batch_\(idx)_normalized.parquet", kind: .file, size: UInt64(idx * 4096))
    }
    let bigArchive = ArchivePreviewData(
        fileName: "big.zip",
        formatName: "ZIP",
        totalArchiveSize: 409600,
        nodes: manyNodes,
        fileCount: 45,
        folderCount: 0,
        encryptedFileCount: 0,
        allEntriesEncrypted: false,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 409600,
        singleStreamFilter: nil
    )
    let bigArchiveSize = PreviewSizeEstimator.estimateArchive(bigArchive)
    try assertTrue(bigArchiveSize.width > smallArchiveSize.width && bigArchiveSize.width <= 780.0, "longer archive names should hug content within bounds (got \(bigArchiveSize.width))")
    try assertEqual(bigArchiveSize.height, 880.0, "many-entry archive should expand to tall height")

    let deepNode = ArchiveTreeNode(
        name: "workspace_archive_root",
        kind: .directory,
        children: [
            ArchiveTreeNode(
                name: "sub_folder_level_1",
                kind: .directory,
                children: [
                    ArchiveTreeNode(
                        name: "sub_folder_level_2",
                        kind: .directory,
                        children: [
                            ArchiveTreeNode(name: "very_long_chinese_and_english_dataset_report_2026_12_10_中文汇总报告_final.parquet", kind: .file, size: 10_485_760)
                        ]
                    )
                ]
            )
        ]
    )
    let deepArchive = ArchivePreviewData(
        fileName: "deep.zip",
        formatName: "ZIP",
        totalArchiveSize: 10_485_760,
        nodes: [deepNode],
        fileCount: 1,
        folderCount: 3,
        encryptedFileCount: 0,
        allEntriesEncrypted: false,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 10_485_760,
        singleStreamFilter: nil
    )
    let deepArchiveSize = PreviewSizeEstimator.estimateArchive(deepArchive)
    try assertTrue(deepArchiveSize.width >= 580.0 && deepArchiveSize.width <= 780.0, "deeply nested wide archive should widen smoothly without excessive margin (got \(deepArchiveSize.width))")

    // 4. CSV: empty -> emptySize, non-empty -> hugs column widths & tall height
    let csvLines = (1...50).map { i in
        "s3://tcao-video-15m/000388/Data/100011001\(i).mp4,s3://tcao-video-15m/000388/Data/161311001\(i).mp4,0.99196047"
    }
    let csvText = "source_path,duplicate_of,cosine_similarity\n" + csvLines.joined(separator: "\n") + "\n"
    let csvParsed = CSVParser.parse(
        head: HeadBytesResult(data: Data(csvText.utf8), totalFileSize: UInt64(csvText.utf8.count), bytesRead: csvText.utf8.count, truncatedBySizeLimit: false),
        fileName: "duplicates.csv.zip",
        config: config
    )
    let csvSize = PreviewSizeEstimator.estimateCSV(csvParsed)
    try assertTrue(csvSize.width >= 560 && csvSize.width <= 760, "3-col CSV should hug columns tightly (got \(csvSize.width))")
    try assertEqual(csvSize.height, 880.0, "50-row CSV should open tall")
}

func testHTMLRendererEmitsStrictCSPAndEnglishLangInAllRenderers() throws {
    let config = SpaceViewerConfig.default.effective()
    let expectedPolicy = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none';"
    let expectedMeta = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(expectedPolicy)\">"

    let jsonlLine = HeadLine(
        lineNumber: 1,
        data: Data(#"{"id":1,"ok":true}"#.utf8),
        truncatedByLineLimit: false,
        truncatedBySizeLimit: false
    )
    let jsonlData = JSONLFormatter.format(
        head: HeadLinesResult(
            lines: [jsonlLine],
            totalFileSize: 18,
            bytesRead: 18,
            stoppedByLineLimit: false,
            stoppedBySizeLimit: false,
            hasMoreData: false
        ),
        fileName: "csp.jsonl",
        config: config
    )
    let jsonlHTML = HTMLRenderer.renderJSONL(jsonlData, config: config)

    let markdownData = MarkdownFormatter.render(markdown: "# Title\n\nBody", fileName: "csp.md")
    let markdownHTML = HTMLRenderer.renderMarkdown(markdownData, config: config)

    let archiveData = ArchivePreviewData(
        fileName: "csp.zip",
        formatName: "ZIP",
        totalArchiveSize: 128,
        nodes: [ArchiveTreeNode(name: "README.md", kind: .file, size: 128)],
        fileCount: 1,
        folderCount: 0,
        encryptedFileCount: 0,
        allEntriesEncrypted: false,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 128,
        singleStreamFilter: nil
    )
    let archiveHTML = HTMLRenderer.renderArchive(archiveData)

    let csvText = "col1,col2\nval1,val2\n"
    let csvData = CSVParser.parse(
        head: HeadBytesResult(
            data: Data(csvText.utf8),
            totalFileSize: UInt64(csvText.utf8.count),
            bytesRead: csvText.utf8.count,
            truncatedBySizeLimit: false
        ),
        fileName: "csp.csv.zip",
        config: config
    )
    let csvHTML = HTMLRenderer.renderCSV(csvData, config: config)

    let errorHTML = HTMLRenderer.renderError(fileName: "broken.jsonl", message: "Read failed")

    let renderedDocuments: [(String, String)] = [
        ("renderJSONL", jsonlHTML),
        ("renderMarkdown", markdownHTML),
        ("renderArchive", archiveHTML),
        ("renderCSV", csvHTML),
        ("renderError", errorHTML)
    ]

    for (name, html) in renderedDocuments {
        try assertTrue(html.contains("<html lang=\"en\">"), "\(name) should emit lang=\"en\" matching English UI chrome")
        let headOpen = try unwrap(html.range(of: "<head>"), "\(name) should contain <head>")
        let headClose = try unwrap(html.range(of: "</head>"), "\(name) should contain </head>")
        let cspRange = try unwrap(html.range(of: expectedMeta), "\(name) should emit strict CSP meta tag")
        try assertTrue(
            cspRange.lowerBound >= headOpen.upperBound && cspRange.upperBound <= headClose.lowerBound,
            "\(name) should emit CSP meta tag inside <head> before </head>"
        )
    }
}

func makeCraftedLargeSizeTarData(fileName: String, declaredSize: Int64) -> Data {
    var header = [UInt8](repeating: 0, count: 512)
    let nameBytes = Array(fileName.utf8.prefix(100))
    for (index, byte) in nameBytes.enumerated() {
        header[index] = byte
    }

    func writeASCII(_ text: String, at offset: Int) {
        for (index, byte) in text.utf8.enumerated() {
            header[offset + index] = byte
        }
    }

    writeASCII("0000644\0", at: 100)
    writeASCII("0000000\0", at: 108)
    writeASCII("0000000\0", at: 116)

    // GNU tar base-256 size encoding: 0x80 followed by 3 zero bytes and 8 big-endian size bytes.
    header[124] = 0x80
    let unsignedSize = UInt64(bitPattern: declaredSize)
    for i in 0..<8 {
        header[128 + i] = UInt8((unsignedSize >> (56 - 8 * i)) & 0xFF)
    }

    writeASCII("00000000000\0", at: 136)
    for i in 148..<156 {
        header[i] = 0x20 // Spaces for checksum calculation
    }
    header[156] = UInt8(ascii: "0") // Regular file
    writeASCII("ustar\0", at: 257)
    writeASCII("00", at: 263)

    let checksum = header.reduce(0) { $0 + Int($1) }
    let octalChecksum = String(checksum, radix: 8)
    let paddedChecksum = String(repeating: "0", count: max(0, 6 - octalChecksum.count)) + octalChecksum
    writeASCII(paddedChecksum, at: 148)
    header[154] = 0
    header[155] = 0x20

    var out = Data(header)
    out.append(Data(repeating: 0, count: 1024)) // Two 512-byte EOF blocks
    return out
}

func testBoundedSkipTargetClampingAndOverflowSafety() throws {
    try assertEqual(
        ArchiveReader.clampedSkipTarget(current: 512, request: 256, fileSize: 4096),
        768,
        "normal skip within bounds should advance by request"
    )
    try assertEqual(
        ArchiveReader.clampedSkipTarget(current: 512, request: 8192, fileSize: 1024),
        1024,
        "skip past EOF should clamp to fileSize"
    )
    try assertEqual(
        ArchiveReader.clampedSkipTarget(current: 512, request: Int64.max, fileSize: 1024),
        1024,
        "Int64.max skip request should clamp to fileSize without overflowing"
    )
    try assertEqual(
        ArchiveReader.clampedSkipTarget(current: 1, request: Int64.max, fileSize: Int64.max),
        Int64.max,
        "Int64.max skip request with Int64.max fileSize should clamp to Int64.max without overflowing"
    )
    try assertEqual(
        ArchiveReader.clampedSkipTarget(current: 1024, request: 512, fileSize: 1024),
        1024,
        "skip at EOF should stay at current"
    )
    try assertEqual(
        ArchiveReader.clampedSkipTarget(current: 2048, request: Int64.max, fileSize: 1024),
        2048,
        "current past fileSize should stay at current without seeking backward"
    )
    try assertEqual(
        ArchiveReader.clampedSkipTarget(current: 10, request: 5, fileSize: Int64.min),
        10,
        "negative fileSize with positive current should not underflow"
    )
    try assertEqual(
        ArchiveReader.clampedSkipTarget(current: 512, request: 0, fileSize: 1024),
        512,
        "zero request should stay at current"
    )
    try assertEqual(
        ArchiveReader.clampedSkipTarget(current: 512, request: -1, fileSize: 1024),
        512,
        "negative request should stay at current"
    )
    try assertEqual(
        ArchiveReader.clampedSkipTarget(current: 512, request: Int64.min, fileSize: 1024),
        512,
        "Int64.min request should stay at current"
    )
    try assertEqual(
        ArchiveReader.clampedSkipTarget(current: -1, request: 100, fileSize: 1024),
        0,
        "negative current should return 0"
    )
    try assertEqual(
        ArchiveReader.clampedSkipTarget(current: Int64.min, request: Int64.max, fileSize: 1024),
        0,
        "Int64.min current should return 0"
    )
}

func testArchiveReaderCraftedHugeTarEntryDoesNotOverflow() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let declaredSize = Int64.max - 511
    let tarURL = tempDir.appendingPathComponent("crafted_huge.tar")
    try makeCraftedLargeSizeTarData(fileName: "huge.bin", declaredSize: declaredSize).write(to: tarURL)

    let content = try ArchiveReader.load(url: tarURL)
    guard case .archive(let data) = content else {
        throw TestFailure(description: "crafted_huge.tar should decode as archive without crashing")
    }
    try assertEqual(data.fileCount, 1, "crafted TAR should report the parsed entry")
    try assertEqual(data.nodes.first?.name, "huge.bin")
    try assertEqual(data.nodes.first?.size, UInt64(declaredSize))
}

func countOccurrences(of needle: String, in haystack: String) -> Int {
    guard !needle.isEmpty else { return 0 }
    var count = 0
    var searchStart = haystack.startIndex
    while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
        count += 1
        searchStart = range.upperBound
    }
    return count
}

func testArchivePathDecoderMaxBytesTruncation() throws {
    let longASCII = Array(String(repeating: "a", count: 5_000).utf8)
    let decodedASCII = ArchivePathDecoder.decodeRawBytes(longASCII, maxBytes: 128)
    try assertEqual(decodedASCII.utf8.count, 128, "ASCII path should cap at maxBytes")

    let longUTF8 = Array(String(repeating: "中文", count: 100).utf8)
    let decodedUTF8 = ArchivePathDecoder.decodeRawBytes(longUTF8, maxBytes: 10)
    try assertTrue(decodedUTF8.utf8.count <= 10, "UTF-8 path should not exceed maxBytes")
    try assertTrue(!decodedUTF8.contains("\u{FFFD}"), "truncated UTF-8 path should trim incomplete trailing bytes cleanly")
    try assertEqual(decodedUTF8, "中文中", "10 bytes of 3-byte UTF-8 chars should trim to 9 bytes (3 chars)")
}

func testArchiveTreeBuilderDepthCappingAndLeafPreservation() throws {
    let deepPath = String(repeating: "d/", count: 10_000) + "deep_leaf.txt"
    let entry = ArchiveRawEntry(path: deepPath, kind: .file, size: 512, isEncrypted: true)

    let built = ArchiveTreeBuilder.buildTree(from: [entry])
    try assertTrue(built.truncatedDepth, "10,000-level path should record depth truncation")
    try assertTrue(!built.stoppedByNodeLimit, "single deep path should fit within node limit after depth capping")
    try assertEqual(built.fileCount, 1, "leaf file should be preserved")
    try assertEqual(built.folderCount, SpaceViewerConstants.defaultArchiveMaxDepth - 1, "folders should be capped at maxDepth - 1")
    try assertEqual(built.encryptedFileCount, 1)
    try assertTrue(built.allEntriesEncrypted, "encrypted state should propagate through iterative post-order freeze")

    var depth = 0
    var currentNodes = built.nodes
    var sawEllipsis = false
    var leafName: String?
    while let first = currentNodes.first {
        depth += 1
        try assertTrue(first.isEncrypted, "every ancestor folder should inherit encrypted state")
        if first.name == "…" {
            sawEllipsis = true
        }
        if !first.isDirectory {
            leafName = first.name
            break
        }
        currentNodes = first.children
    }
    try assertEqual(depth, SpaceViewerConstants.defaultArchiveMaxDepth, "tree depth should match maxDepth")
    try assertTrue(sawEllipsis, "collapsed path should contain ellipsis placeholder folder")
    try assertEqual(leafName, "deep_leaf.txt", "leaf filename should be preserved after collapsing")

    let preview = ArchivePreviewData(
        fileName: "deep_10k.zip",
        formatName: "ZIP",
        totalArchiveSize: 1024,
        nodes: built.nodes,
        fileCount: built.fileCount,
        folderCount: built.folderCount,
        encryptedFileCount: built.encryptedFileCount,
        allEntriesEncrypted: built.allEntriesEncrypted,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 1024,
        singleStreamFilter: nil,
        stoppedByNodeLimit: built.stoppedByNodeLimit,
        truncatedDepth: built.truncatedDepth
    )
    let html = HTMLRenderer.renderArchive(preview)
    try assertTrue(html.contains("deep_leaf.txt"), "HTML should render preserved leaf filename")
    try assertTrue(html.contains("Deep paths collapsed at depth limit"), "HTML should note depth truncation in footnote")
    try assertEqual(
        countOccurrences(of: "<details", in: html),
        countOccurrences(of: "</details>", in: html),
        "HTML details tags should remain balanced"
    )
    let estimated = PreviewSizeEstimator.estimateArchive(preview)
    try assertTrue(estimated.width >= 440.0 && estimated.height >= 240.0, "size estimator should handle capped deep archive iteratively")
}

func testArchiveTreeBuilderNodeLimitAndUniqueDeepChains() throws {
    var entries: [ArchiveRawEntry] = []
    entries.reserveCapacity(1_000)
    let chainSuffix = (1...39).map { "lvl\($0)" }.joined(separator: "/")
    for i in 0..<1_000 {
        let path = "chain_\(i)/\(chainSuffix)/item_\(i).txt"
        entries.append(ArchiveRawEntry(path: path, kind: .file, size: 64))
    }

    let built = ArchiveTreeBuilder.buildTree(from: entries)
    try assertTrue(built.stoppedByNodeLimit, "1,000 unique 40-level chains should hit maxTreeNodes")
    try assertTrue(!built.truncatedDepth, "41-component paths are under default maxDepth=64")
    try assertEqual(
        built.fileCount + built.folderCount,
        SpaceViewerConstants.defaultArchiveMaxTreeNodes,
        "total synthesized nodes must be capped at defaultArchiveMaxTreeNodes"
    )

    let preview = ArchivePreviewData(
        fileName: "wide_deep.zip",
        formatName: "ZIP",
        totalArchiveSize: 65_536,
        nodes: built.nodes,
        fileCount: built.fileCount,
        folderCount: built.folderCount,
        encryptedFileCount: built.encryptedFileCount,
        allEntriesEncrypted: built.allEntriesEncrypted,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 65_536,
        singleStreamFilter: nil,
        stoppedByNodeLimit: built.stoppedByNodeLimit,
        truncatedDepth: built.truncatedDepth
    )
    let html = HTMLRenderer.renderArchive(preview)
    try assertTrue(html.contains("Tree truncated at node limit"), "HTML should note node limit truncation")
    try assertEqual(
        countOccurrences(of: "<details", in: html),
        countOccurrences(of: "</details>", in: html),
        "HTML details tags should remain balanced"
    )
}

func testHTMLRendererIterativeRenderDepthAndByteBudget() throws {
    let normalEntries: [ArchiveRawEntry] = [
        ArchiveRawEntry(path: "project/src/app.swift", kind: .file, size: 2048),
        ArchiveRawEntry(path: "project/docs/guide.md", kind: .file, size: 1024)
    ]
    let normalBuilt = ArchiveTreeBuilder.buildTree(from: normalEntries)
    try assertTrue(!normalBuilt.stoppedByNodeLimit, "normal archive should not hit node limit")
    try assertTrue(!normalBuilt.truncatedDepth, "normal archive should not hit depth limit")
    let normalPreview = ArchivePreviewData(
        fileName: "project.zip",
        formatName: "ZIP",
        totalArchiveSize: 4096,
        nodes: normalBuilt.nodes,
        fileCount: normalBuilt.fileCount,
        folderCount: normalBuilt.folderCount,
        encryptedFileCount: 0,
        allEntriesEncrypted: false,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 4096,
        singleStreamFilter: nil,
        stoppedByNodeLimit: normalBuilt.stoppedByNodeLimit,
        truncatedDepth: normalBuilt.truncatedDepth
    )
    let normalHTML = HTMLRenderer.renderArchive(normalPreview)
    try assertTrue(normalHTML.contains("app.swift") && normalHTML.contains("guide.md"), "normal archive should render all files")
    try assertTrue(!normalHTML.contains("<footer class=\"footnote\">"), "normal archive should not render a truncation footnote")

    var current = ArchiveTreeNode(name: "bottom.txt", kind: .file, size: 12)
    for level in stride(from: 79, through: 0, by: -1) {
        current = ArchiveTreeNode(name: "dir_\(level)", kind: .directory, children: [current])
    }
    let syntheticDeep = ArchivePreviewData(
        fileName: "synthetic_deep.zip",
        formatName: "ZIP",
        totalArchiveSize: 2048,
        nodes: [current],
        fileCount: 1,
        folderCount: 80,
        encryptedFileCount: 0,
        allEntriesEncrypted: false,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 2048,
        singleStreamFilter: nil
    )

    let depthCappedHTML = HTMLRenderer.renderArchive(syntheticDeep, maxDepth: 10, maxHTMLBytes: 1_000_000)
    try assertTrue(depthCappedHTML.contains("Deep paths collapsed at depth limit"), "defensive render depth cap should add footnote")
    try assertTrue(!depthCappedHTML.contains("bottom.txt"), "nodes beyond defensive render maxDepth should not render")
    try assertEqual(
        countOccurrences(of: "<details", in: depthCappedHTML),
        countOccurrences(of: "</details>", in: depthCappedHTML),
        "depth-capped HTML details tags should remain balanced"
    )
    try assertEqual(
        countOccurrences(of: "<ul ", in: depthCappedHTML),
        countOccurrences(of: "</ul>", in: depthCappedHTML),
        "depth-capped HTML ul tags should remain balanced"
    )
    try assertEqual(
        countOccurrences(of: "<li ", in: depthCappedHTML),
        countOccurrences(of: "</li>", in: depthCappedHTML),
        "depth-capped HTML li tags should remain balanced"
    )

    let byteCappedHTML = HTMLRenderer.renderArchive(syntheticDeep, maxDepth: 64, maxHTMLBytes: 2048)
    try assertTrue(byteCappedHTML.contains("Preview truncated at HTML size limit"), "HTML byte budget should add footnote")
    try assertEqual(
        countOccurrences(of: "<details", in: byteCappedHTML),
        countOccurrences(of: "</details>", in: byteCappedHTML),
        "byte-capped HTML should close all open details tags cleanly"
    )
    try assertEqual(
        countOccurrences(of: "<ul ", in: byteCappedHTML),
        countOccurrences(of: "</ul>", in: byteCappedHTML),
        "byte-capped HTML should close all open ul tags cleanly"
    )
    try assertEqual(
        countOccurrences(of: "<li ", in: byteCappedHTML),
        countOccurrences(of: "</li>", in: byteCappedHTML),
        "byte-capped HTML should close all open li tags cleanly"
    )
}

func testAccessibleColorTokensAcrossAllWrappers() throws {
    let config = SpaceViewerConfig.default.effective()

    let jsonlData = JSONLFormatter.format(
        head: HeadLinesResult(lines: [], totalFileSize: 0, bytesRead: 0, stoppedByLineLimit: false, stoppedBySizeLimit: false, hasMoreData: false),
        fileName: "empty.jsonl",
        config: config
    )
    let markdownData = MarkdownFormatter.render(markdown: "# Title\n", fileName: "demo.md")
    let archiveData = ArchivePreviewData(
        fileName: "empty.zip",
        formatName: "ZIP",
        totalArchiveSize: 0,
        nodes: [],
        fileCount: 0,
        folderCount: 0,
        encryptedFileCount: 0,
        allEntriesEncrypted: false,
        isHeaderEncrypted: false,
        filteredNoiseCount: 1,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 0,
        singleStreamFilter: nil
    )
    let csvData = CSVParser.parse(
        head: HeadBytesResult(data: Data(), totalFileSize: 0, bytesRead: 0, truncatedBySizeLimit: false),
        fileName: "empty.csv.zip",
        config: config
    )

    let renders: [(String, String)] = [
        ("JSONL", HTMLRenderer.renderJSONL(jsonlData, config: config)),
        ("Markdown", HTMLRenderer.renderMarkdown(markdownData, config: config)),
        ("Archive", HTMLRenderer.renderArchive(archiveData)),
        ("CSV", HTMLRenderer.renderCSV(csvData, config: config)),
        ("Error", HTMLRenderer.renderError(fileName: "broken.zip", message: "Unable to read archive"))
    ]

    for (name, html) in renders {
        try assertTrue(html.contains("--muted: #6e6e73;"), "\(name) should use WCAG AA light-mode --muted token")
        try assertTrue(html.contains("--muted: #98989d;"), "\(name) should use WCAG AA dark-mode --muted token")
        try assertTrue(!html.contains("#86868b"), "\(name) should not contain legacy low-contrast light --muted color")
        try assertTrue(!html.contains("#8e8e93"), "\(name) should not contain legacy low-contrast dark --muted color")
        try assertTrue(!html.contains("opacity: 0.85"), "\(name) should not dim .empty .sub with opacity: 0.85")
    }
}

func testArchiveHTMLUsesNativeDisclosureAndListSemantics() throws {
    let nodes: [ArchiveTreeNode] = [
        ArchiveTreeNode(name: "empty_dir", kind: .directory),
        ArchiveTreeNode(
            name: "src",
            kind: .directory,
            children: [
                ArchiveTreeNode(
                    name: "nested",
                    kind: .directory,
                    children: [
                        ArchiveTreeNode(name: "deep.swift", kind: .file, size: 512)
                    ]
                ),
                ArchiveTreeNode(name: "main.swift", kind: .file, size: 1024),
                ArchiveTreeNode(name: "secret.key", kind: .file, size: 64, isEncrypted: true)
            ]
        ),
        ArchiveTreeNode(name: "README.md", kind: .file, size: 2048),
        ArchiveTreeNode(name: "latest", kind: .symlink(target: "src/main.swift"), size: 14)
    ]

    let data = ArchivePreviewData(
        fileName: "project.zip",
        formatName: "ZIP",
        totalArchiveSize: 4096,
        nodes: nodes,
        fileCount: 4,
        folderCount: 3,
        encryptedFileCount: 1,
        allEntriesEncrypted: false,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 4096,
        singleStreamFilter: nil
    )

    let html = HTMLRenderer.renderArchive(data)

    try assertTrue(!html.contains("role=\"tree\""), "archive HTML should not use role=\"tree\"")
    try assertTrue(!html.contains("role=\"treeitem\""), "archive HTML should not use role=\"treeitem\"")
    try assertTrue(!html.contains("role=\"group\""), "archive HTML should not use role=\"group\"")

    try assertTrue(html.contains("<ul class=\"tree\">"), "archive container should use semantic <ul>")
    try assertTrue(html.contains("<ul class=\"children\">"), "nested folder children should use semantic <ul>")
    try assertTrue(html.contains("<li class=\"tree-item\"><details class=\"folder\" open>"), "expandable folders should live inside <li> with native <details>")
    try assertTrue(html.contains("<summary class=\"row row-folder\">"), "folder summary should preserve native implicit disclosure role")
    try assertTrue(html.contains("<li class=\"tree-item\"><div class=\"row row-folder-empty\">"), "empty folders should render inside <li>")
    try assertTrue(html.contains("<li class=\"tree-item\"><div class=\"row row-file\">"), "files should render inside <li>")
    try assertTrue(html.contains("<li class=\"tree-item\"><div class=\"row row-file row-symlink\">"), "symlinks should render inside <li>")

    try assertTrue(html.contains("list-style: none;"), "CSS should reset default list bullets")
    try assertEqual(countOccurrences(of: ".folder > summary:focus-visible", in: html), 1, "CSS should define a single deduplicated focus-visible rule")
}

func testPluginManagerRunCommandDrainsLargeStdoutAndStderr() async throws {
    let payloadBytes = 131_072 // 128 KB (> 64 KB macOS pipe buffer)
    let script = "head -c \(payloadBytes) /dev/zero | LC_ALL=C tr '\\0' 'E' >&2; head -c \(payloadBytes) /dev/zero | LC_ALL=C tr '\\0' 'O'"
    let result = await PluginManager.runCommand("/bin/sh", arguments: ["-c", script])

    try assertEqual(result.exitCode, 0, "large stdout+stderr command should exit 0")
    try assertEqual(result.stdout.utf8.count, payloadBytes, "should drain full >64 KB stdout without truncation")
    try assertEqual(result.stderr.utf8.count, payloadBytes, "should drain full >64 KB stderr without truncation")
    try assertTrue(result.stdout.allSatisfy { $0 == "O" }, "stdout bytes should match expected pattern")
    try assertTrue(result.stderr.allSatisfy { $0 == "E" }, "stderr bytes should match expected pattern")

    let failResult = await PluginManager.runCommand("/bin/sh", arguments: ["-c", "printf 'boom' >&2; exit 42"])
    try assertEqual(failResult.exitCode, 42, "should propagate non-zero exit code")
    try assertEqual(failResult.stderr, "boom", "should capture stderr on non-zero exit")

    let missingResult = await PluginManager.runCommand("/nonexistent/spaceviewer-missing-binary", arguments: [])
    try assertEqual(missingResult.exitCode, -1, "missing executable should return -1")
    try assertTrue(!missingResult.stderr.isEmpty, "missing executable should report error description")
}

func testSettingsViewModelAsyncInitialLoadAndToggleLifecycle() async throws {
    actor QueryRecorder {
        private var states: [PreviewExtension: PluginElectionState] = [
            .jsonl: .enabled,
            .markdown: .disabled,
            .archive: .notRegistered
        ]
        private(set) var queried: [PreviewExtension] = []

        func setState(_ state: PluginElectionState, for ext: PreviewExtension) {
            states[ext] = state
        }

        func query(_ ext: PreviewExtension) -> PluginElectionState {
            queried.append(ext)
            return states[ext] ?? .notRegistered
        }
    }

    actor ToggleGate {
        private var continuation: CheckedContinuation<Result<PluginElectionState, Error>, Never>?
        private var enteredContinuation: CheckedContinuation<Void, Never>?
        private var hasEntered = false
        private var immediateResult: Result<PluginElectionState, Error>?
        private(set) var callCount = 0

        func setImmediateResult(_ result: Result<PluginElectionState, Error>?) {
            immediateResult = result
        }

        func handle(enabled: Bool, ext: PreviewExtension) async -> Result<PluginElectionState, Error> {
            callCount += 1
            if let immediateResult {
                return immediateResult
            }
            hasEntered = true
            enteredContinuation?.resume()
            enteredContinuation = nil
            return await withCheckedContinuation { cont in
                continuation = cont
            }
        }

        func waitUntilEntered() async {
            if hasEntered { return }
            await withCheckedContinuation { cont in
                enteredContinuation = cont
            }
        }

        func release(with result: Result<PluginElectionState, Error>) {
            continuation?.resume(returning: result)
            continuation = nil
        }
    }

    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let configURL = tempDir.appendingPathComponent("config.json")

    let queryRecorder = QueryRecorder()
    let toggleGate = ToggleGate()

    let vm = await MainActor.run {
        SettingsViewModel(
            configURL: configURL,
            queryState: { ext in
                await queryRecorder.query(ext)
            },
            setEnabled: { enabled, ext in
                await toggleGate.handle(enabled: enabled, ext: ext)
            }
        )
    }

    // 1. init() must not invoke any plugin queries and must start with toggles disabled.
    try assertEqual(await queryRecorder.queried.count, 0, "init() should perform zero plugin queries")
    let initialState = await MainActor.run {
        (
            vm.isLoadingInitialStates,
            vm.isToggleDisabled(for: .jsonl),
            vm.isToggleDisabled(for: .markdown),
            vm.isToggleDisabled(for: .archive)
        )
    }
    try assertTrue(initialState.0, "isLoadingInitialStates should start true")
    try assertTrue(initialState.1 && initialState.2 && initialState.3, "all toggles should be disabled while initial states load")

    // 2. loadInitialStates() queries all 3 extensions and enables toggles.
    await vm.loadInitialStates()
    let queriedAfterLoad = await queryRecorder.queried
    try assertEqual(queriedAfterLoad.count, 3, "should query all 3 extensions")
    try assertEqual(Set(queriedAfterLoad), Set(PreviewExtension.allCases), "should query .jsonl, .markdown, and .archive")

    let loadedState = await MainActor.run {
        (
            vm.isLoadingInitialStates,
            vm.isJSONLEnabled,
            vm.isMarkdownEnabled,
            vm.isArchiveEnabled,
            vm.isToggleDisabled(for: .jsonl),
            vm.isToggleDisabled(for: .markdown),
            vm.isToggleDisabled(for: .archive)
        )
    }
    try assertTrue(!loadedState.0, "isLoadingInitialStates should be false after load")
    try assertTrue(loadedState.1, "jsonl should be enabled")
    try assertTrue(!loadedState.2, "markdown should be disabled")
    try assertTrue(!loadedState.3, "archive should be disabled")
    try assertTrue(!loadedState.4 && !loadedState.5 && !loadedState.6, "all toggles should become interactive after load")

    // 3. Toggling disables only that extension and ignores duplicate requests while in flight.
    let mdTask = await MainActor.run {
        vm.setExtensionEnabled(true, for: .markdown)
    }
    try assertTrue(mdTask != nil, "first markdown toggle should start an async task")
    await toggleGate.waitUntilEntered()

    let inFlightState = await MainActor.run {
        let duplicateTask = vm.setExtensionEnabled(false, for: .markdown)
        return (
            vm.isToggleDisabled(for: .jsonl),
            vm.isToggleDisabled(for: .markdown),
            vm.isToggleDisabled(for: .archive),
            duplicateTask == nil
        )
    }
    try assertTrue(!inFlightState.0, "jsonl toggle should remain enabled while markdown updates")
    try assertTrue(inFlightState.1, "markdown toggle should be disabled while updating")
    try assertTrue(!inFlightState.2, "archive toggle should remain enabled while markdown updates")
    try assertTrue(inFlightState.3, "duplicate toggle for in-flight extension should be ignored")
    try assertEqual(await toggleGate.callCount, 1, "duplicate toggle should not invoke setEnabled again")

    await toggleGate.release(with: .success(.enabled))
    _ = await mdTask?.value

    let postToggleState = await MainActor.run {
        (
            vm.isMarkdownEnabled,
            vm.isToggleDisabled(for: .markdown),
            vm.statusIsError,
            vm.statusMessage
        )
    }
    try assertTrue(postToggleState.0, "markdown should reflect verified enabled state")
    try assertTrue(!postToggleState.1, "markdown toggle should re-enable after completion")
    try assertTrue(!postToggleState.2, "successful toggle should clear error flag")
    try assertTrue(postToggleState.3.contains(".md"), "status message should mention .md")

    // 4. Toggle failure queries live state asynchronously, reverts the switch, and displays error text.
    await queryRecorder.setState(.disabled, for: .archive)
    await toggleGate.setImmediateResult(.failure(NSError(
        domain: "SpaceViewer.Test",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "simulated pluginkit failure"]
    )))

    let failTask = await MainActor.run {
        vm.setExtensionEnabled(true, for: .archive)
    }
    try assertTrue(failTask != nil, "archive toggle should start an async task")
    _ = await failTask?.value

    let failedState = await MainActor.run {
        (
            vm.isArchiveEnabled,
            vm.isToggleDisabled(for: .archive),
            vm.statusIsError,
            vm.statusMessage
        )
    }
    try assertTrue(!failedState.0, "failed toggle should revert switch to live state")
    try assertTrue(!failedState.1, "archive toggle should re-enable after failure")
    try assertTrue(failedState.2, "failed toggle should set statusIsError")
    try assertTrue(failedState.3.contains("simulated pluginkit failure"), "footer should show error description")
    try assertEqual(await queryRecorder.queried.last, .archive, "failure path should query live state for failed extension")
}

let cases: [(String, () throws -> Void)] = [
    ("testConfigPartialAndFlexibleMaxSizeDecoding", testConfigPartialAndFlexibleMaxSizeDecoding),
    ("testConfigRoundTripSaveLoad", testConfigRoundTripSaveLoad),
    ("testConfigRangeConstantsAndClamping", testConfigRangeConstantsAndClamping),
    ("testJSONLPreservesKeyOrderUnescapesUnicodeAndKeepsSlashes", testJSONLPreservesKeyOrderUnescapesUnicodeAndKeepsSlashes),
    ("testJSONLMaxLinesAndMonochromeHTMLRendering", testJSONLMaxLinesAndMonochromeHTMLRendering),
    ("testJSONLSingleLineByteCapTrimsUTF8Cleanly", testJSONLSingleLineByteCapTrimsUTF8Cleanly),
    ("testJSONLEmptyDataAndWhitespaceReturnsNil", testJSONLEmptyDataAndWhitespaceReturnsNil),
    ("testJSONLNestingUpToMaxDepthAndOverflow", testJSONLNestingUpToMaxDepthAndOverflow),
    ("testJSONLCustomIndentsAndFallback", testJSONLCustomIndentsAndFallback),
    ("testJSONLLiteralsAndInvalidLiterals", testJSONLLiteralsAndInvalidLiterals),
    ("testJSONLLongASCIIAndMultiByteUTF8Strings", testJSONLLongASCIIAndMultiByteUTF8Strings),
    ("testJSONLInvalidUTF8SequencesReturnNilAndFallback", testJSONLInvalidUTF8SequencesReturnNilAndFallback),
    ("testJSONLOutputByteBudgetCapsDeeplyNestedArraysAndPreservesNormalFormatting", testJSONLOutputByteBudgetCapsDeeplyNestedArraysAndPreservesNormalFormatting),
    ("testStreamReaderCRLFSplitAcrossChunksAndBOMProbe", testStreamReaderCRLFSplitAcrossChunksAndBOMProbe),
    ("testStreamReaderExactPerLineLimitAndOverflow", testStreamReaderExactPerLineLimitAndOverflow),
    ("testStreamReaderMaxTotalBytesCutAndMaxLinesMidChunkStop", testStreamReaderMaxTotalBytesCutAndMaxLinesMidChunkStop),
    ("testMarkdownHeadTextTruncationAndBOM", testMarkdownHeadTextTruncationAndBOM),
    ("testMarkdownFrontmatterAndNonFrontmatterRule", testMarkdownFrontmatterAndNonFrontmatterRule),
    ("testMarkdownGFMTablesTasksCalloutsAndCodeBlocks", testMarkdownGFMTablesTasksCalloutsAndCodeBlocks),
    ("testMarkdownTaskListAccessibilityState", testMarkdownTaskListAccessibilityState),
    ("testMarkdownImagesPlaceholdersAndDataURI", testMarkdownImagesPlaceholdersAndDataURI),
    ("testMarkdownHTMLSanitizationAndTruncatedFenceHealing", testMarkdownHTMLSanitizationAndTruncatedFenceHealing),
    ("testMarkdownLinkSchemeAllowlist", testMarkdownLinkSchemeAllowlist),
    ("testMarkdownHTMLCommentStrippingEdgeCasesAndLinearTime", testMarkdownHTMLCommentStrippingEdgeCasesAndLinearTime),
    ("testMarkdownCommentsAndLineEndingNormalization", testMarkdownCommentsAndLineEndingNormalization),
    ("testArchivePathDecoderUTF8AndGBKFallback", testArchivePathDecoderUTF8AndGBKFallback),
    ("testArchiveTreeBuilderSortingNoiseAndEncryptionPropagation", testArchiveTreeBuilderSortingNoiseAndEncryptionPropagation),
    ("testArchiveReaderZipTarTarGzAnd7zRealArchives", testArchiveReaderZipTarTarGzAnd7zRealArchives),
    ("testArchiveReaderWindowsGBKAndEncryptedZip", testArchiveReaderWindowsGBKAndEncryptedZip),
    ("testArchiveHTMLDeduplicatesSVGSymbols", testArchiveHTMLDeduplicatesSVGSymbols),
    ("testArchiveReaderBoundedLimitsAndStreamBudget", testArchiveReaderBoundedLimitsAndStreamBudget),
    ("testArchiveReaderSingleCompressedStreamsAndEdgeCases", testArchiveReaderSingleCompressedStreamsAndEdgeCases),
    ("testCSVParserQuotesGBKAndLimits", testCSVParserQuotesGBKAndLimits),
    ("testArchiveSingleFileJSONLZipAndCSVZip", testArchiveSingleFileJSONLZipAndCSVZip),
    ("testPreviewSizeEstimatorContentHuggingAndBounds", testPreviewSizeEstimatorContentHuggingAndBounds),
    ("testHTMLRendererEmitsStrictCSPAndEnglishLangInAllRenderers", testHTMLRendererEmitsStrictCSPAndEnglishLangInAllRenderers),
    ("testBoundedSkipTargetClampingAndOverflowSafety", testBoundedSkipTargetClampingAndOverflowSafety),
    ("testArchiveReaderCraftedHugeTarEntryDoesNotOverflow", testArchiveReaderCraftedHugeTarEntryDoesNotOverflow),
    ("testArchivePathDecoderMaxBytesTruncation", testArchivePathDecoderMaxBytesTruncation),
    ("testArchiveTreeBuilderDepthCappingAndLeafPreservation", testArchiveTreeBuilderDepthCappingAndLeafPreservation),
    ("testArchiveTreeBuilderNodeLimitAndUniqueDeepChains", testArchiveTreeBuilderNodeLimitAndUniqueDeepChains),
    ("testHTMLRendererIterativeRenderDepthAndByteBudget", testHTMLRendererIterativeRenderDepthAndByteBudget),
    ("testAccessibleColorTokensAcrossAllWrappers", testAccessibleColorTokensAcrossAllWrappers),
    ("testArchiveHTMLUsesNativeDisclosureAndListSemantics", testArchiveHTMLUsesNativeDisclosureAndListSemantics)
]

let asyncCases: [(String, () async throws -> Void)] = [
    ("testPluginManagerRunCommandDrainsLargeStdoutAndStderr", testPluginManagerRunCommandDrainsLargeStdoutAndStderr),
    ("testSettingsViewModelAsyncInitialLoadAndToggleLifecycle", testSettingsViewModelAsyncInitialLoadAndToggleLifecycle)
]

var failed = 0
for (name, fn) in cases {
    do {
        try fn()
        print("PASS  \(name)")
    } catch {
        failed += 1
        print("FAIL  \(name): \(error)")
    }
}

for (name, fn) in asyncCases {
    do {
        try await fn()
        print("PASS  \(name)")
    } catch {
        failed += 1
        print("FAIL  \(name): \(error)")
    }
}

let totalCases = cases.count + asyncCases.count
if failed > 0 {
    print("\n\(failed) of \(totalCases) test(s) failed.")
    exit(1)
} else {
    print("\nAll \(totalCases) tests passed.")
}
