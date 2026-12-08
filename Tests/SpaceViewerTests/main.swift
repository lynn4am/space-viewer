import Foundation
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
    try assertTrue(html.contains("非标准 JSON"), "should show subtle note for malformed line")
    try assertTrue(html.contains("达到 5 行上限"), "should show subtle truncation footnote")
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

let cases: [(String, () throws -> Void)] = [
    ("testConfigPartialAndFlexibleMaxSizeDecoding", testConfigPartialAndFlexibleMaxSizeDecoding),
    ("testConfigRoundTripSaveLoad", testConfigRoundTripSaveLoad),
    ("testJSONLPreservesKeyOrderUnescapesUnicodeAndKeepsSlashes", testJSONLPreservesKeyOrderUnescapesUnicodeAndKeepsSlashes),
    ("testJSONLMaxLinesAndMonochromeHTMLRendering", testJSONLMaxLinesAndMonochromeHTMLRendering),
    ("testJSONLSingleLineByteCapTrimsUTF8Cleanly", testJSONLSingleLineByteCapTrimsUTF8Cleanly)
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

if failed > 0 {
    print("\n\(failed) of \(cases.count) test(s) failed.")
    exit(1)
} else {
    print("\nAll \(cases.count) tests passed.")
}
