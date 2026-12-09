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

func testMarkdownImagesPlaceholdersAndDataURI() throws {
    let md = """
    ![系统架构图](./docs/%E6%9E%B6%E6%9E%84.png)

    ![](./untitled.png)

    文中嵌入 ![图标](./assets/icon.png) 继续阅读。

    ![远端预览](https://example.com/media/banner.png)

    ![内联矢量](data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=)

    <p align="center"><img src="./logo.png" alt="项目徽标"></p>
    """

    let parsed = MarkdownFormatter.render(markdown: md, fileName: "images.md")
    let html = HTMLRenderer.renderMarkdown(parsed, config: SpaceViewerConfig.default.effective())

    try assertTrue(html.contains("<figure class=\"img-card\">"), "should render standalone image placeholder card")
    try assertTrue(html.contains("<div class=\"img-card-title\">系统架构图</div>"), "should display image alt as card title")
    try assertTrue(html.contains("./docs/架构.png"), "should percent-decode local path for display")
    try assertTrue(html.contains("<span class=\"img-card-kind\">本地图片</span>"), "should tag local image")
    try assertTrue(html.contains("<div class=\"img-card-title\">untitled.png</div>"), "should fall back to filename when alt is empty")
    try assertTrue(!html.contains("\u{FFFC}"), "should strip object replacement character from empty-alt image")
    try assertTrue(html.contains("<span class=\"img-chip\""), "should render inline image as compact chip")
    try assertTrue(html.contains("<span class=\"img-card-kind\">网络图片</span>"), "should tag remote image")
    try assertTrue(html.contains("<img src=\"data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=\" alt=\"内联矢量\">"), "should render inline data URI image directly")
    try assertTrue(html.contains("<div class=\"img-card-title\">项目徽标</div>"), "should convert raw HTML <img> into placeholder card")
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
    try assertTrue(html.contains("已预览文件前 64 KB"), "should show subtle truncation footnote")
}

let cases: [(String, () throws -> Void)] = [
    ("testConfigPartialAndFlexibleMaxSizeDecoding", testConfigPartialAndFlexibleMaxSizeDecoding),
    ("testConfigRoundTripSaveLoad", testConfigRoundTripSaveLoad),
    ("testJSONLPreservesKeyOrderUnescapesUnicodeAndKeepsSlashes", testJSONLPreservesKeyOrderUnescapesUnicodeAndKeepsSlashes),
    ("testJSONLMaxLinesAndMonochromeHTMLRendering", testJSONLMaxLinesAndMonochromeHTMLRendering),
    ("testJSONLSingleLineByteCapTrimsUTF8Cleanly", testJSONLSingleLineByteCapTrimsUTF8Cleanly),
    ("testMarkdownHeadTextTruncationAndBOM", testMarkdownHeadTextTruncationAndBOM),
    ("testMarkdownFrontmatterAndNonFrontmatterRule", testMarkdownFrontmatterAndNonFrontmatterRule),
    ("testMarkdownGFMTablesTasksCalloutsAndCodeBlocks", testMarkdownGFMTablesTasksCalloutsAndCodeBlocks),
    ("testMarkdownImagesPlaceholdersAndDataURI", testMarkdownImagesPlaceholdersAndDataURI),
    ("testMarkdownHTMLSanitizationAndTruncatedFenceHealing", testMarkdownHTMLSanitizationAndTruncatedFenceHealing)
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
