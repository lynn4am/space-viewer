import Foundation
import QuickLookUI
import UniformTypeIdentifiers
import os

private let logger = Logger(subsystem: SpaceViewerConstants.markdownExtensionBundleID, category: "preview")

@objc(SpaceViewerMarkdownPreviewProvider)
final class SpaceViewerMarkdownPreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let fileURL = request.fileURL
        let config = ConfigStore.load().effective()

        let html: String
        do {
            let parsed = try MarkdownFormatter.loadAndRender(url: fileURL, config: config)
            html = HTMLRenderer.renderMarkdown(parsed, config: config)
            logger.notice(
                "Rendered Markdown \(fileURL.lastPathComponent, privacy: .public): bytes=\(parsed.bytesRead) truncated=\(parsed.hasMoreData)"
            )
        } catch {
            logger.error("Failed to preview Markdown \(fileURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            html = HTMLRenderer.renderError(fileName: fileURL.lastPathComponent, message: error.localizedDescription)
        }

        let payload = Data(html.utf8)
        let reply = QLPreviewReply(
            dataOfContentType: .html,
            contentSize: CGSize(width: 900, height: 720)
        ) { _ in
            payload
        }
        reply.stringEncoding = .utf8
        return reply
    }
}
