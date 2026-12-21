import Foundation
import QuickLookUI
import UniformTypeIdentifiers
import os

private let logger = Logger(subsystem: SpaceViewerConstants.jsonlExtensionBundleID, category: "preview")

@objc(SpaceViewerJSONLPreviewProvider)
final class SpaceViewerJSONLPreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let fileURL = request.fileURL
        let config = ConfigStore.load().effective()

        let html: String
        let canvasSize: PreviewCanvasSize
        do {
            let parsed = try JSONLFormatter.loadAndFormat(url: fileURL, config: config)
            html = HTMLRenderer.renderJSONL(parsed, config: config)
            canvasSize = PreviewSizeEstimator.estimateJSONL(parsed, config: config)
            logger.notice(
                "Rendered JSONL \(fileURL.lastPathComponent, privacy: .private(mask: .hash)): records=\(parsed.records.count) bytes=\(parsed.bytesRead) size=\(Int(canvasSize.width))x\(Int(canvasSize.height))"
            )
        } catch {
            logger.error("Failed to preview JSONL \(fileURL.lastPathComponent, privacy: .private(mask: .hash)): \(error.localizedDescription, privacy: .private)")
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
