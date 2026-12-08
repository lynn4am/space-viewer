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
        do {
            let parsed = try JSONLFormatter.loadAndFormat(url: fileURL, config: config)
            html = HTMLRenderer.renderJSONL(parsed, config: config)
            logger.notice(
                "Rendered JSONL \(fileURL.lastPathComponent, privacy: .public): records=\(parsed.records.count) bytes=\(parsed.bytesRead)"
            )
        } catch {
            logger.error("Failed to preview JSONL \(fileURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            html = HTMLRenderer.renderError(fileName: fileURL.lastPathComponent, message: error.localizedDescription)
        }

        let payload = Data(html.utf8)
        let reply = QLPreviewReply(
            dataOfContentType: .html,
            contentSize: CGSize(width: 900, height: 680)
        ) { _ in
            payload
        }
        reply.stringEncoding = .utf8
        return reply
    }
}
