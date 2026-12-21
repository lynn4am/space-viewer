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
        let canvasSize: PreviewCanvasSize
        do {
            let parsed = try MarkdownFormatter.loadAndRender(url: fileURL, config: config)
            html = HTMLRenderer.renderMarkdown(parsed, config: config)
            canvasSize = PreviewSizeEstimator.estimateMarkdown(parsed)
            logger.notice(
                "Rendered Markdown \(fileURL.lastPathComponent, privacy: .private(mask: .hash)): bytes=\(parsed.bytesRead) truncated=\(parsed.hasMoreData) size=\(Int(canvasSize.width))x\(Int(canvasSize.height))"
            )
        } catch {
            logger.error("Failed to preview Markdown \(fileURL.lastPathComponent, privacy: .private(mask: .hash)): \(error.localizedDescription, privacy: .private)")
            html = HTMLRenderer.renderError(fileName: fileURL.lastPathComponent, message: error.localizedDescription)
            canvasSize = PreviewSizeEstimator.errorSize
        }

        let payload = Data(html.utf8)
        let reply = QLPreviewReply(
            dataOfContentType: .html,
            contentSize: CGSize(width: canvasSize.width, height: canvasSize.height)
        ) { _ in
            payload
        }
        reply.stringEncoding = .utf8
        return reply
    }
}
