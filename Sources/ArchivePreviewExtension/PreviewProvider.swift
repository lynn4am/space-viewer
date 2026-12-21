import Foundation
import QuickLookUI
import UniformTypeIdentifiers
import os

private let logger = Logger(subsystem: SpaceViewerConstants.archiveExtensionBundleID, category: "preview")

@objc(SpaceViewerArchivePreviewProvider)
final class SpaceViewerArchivePreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let fileURL = request.fileURL
        let config = ConfigStore.load().effective()

        let html: String
        let canvasSize: PreviewCanvasSize
        do {
            let content = try ArchiveReader.load(url: fileURL, config: config)
            switch content {
            case .archive(let parsed):
                html = HTMLRenderer.renderArchive(parsed)
                canvasSize = PreviewSizeEstimator.estimateArchive(parsed)
                logger.notice(
                    "Rendered Archive \(fileURL.lastPathComponent, privacy: .private(mask: .hash)): format=\(parsed.formatName, privacy: .public) files=\(parsed.fileCount) folders=\(parsed.folderCount) encrypted=\(parsed.hasEncryptedContent) size=\(Int(canvasSize.width))x\(Int(canvasSize.height))"
                )
            case .jsonl(let parsed):
                html = HTMLRenderer.renderJSONL(parsed, config: config)
                canvasSize = PreviewSizeEstimator.estimateJSONL(parsed, config: config)
                logger.notice(
                    "Rendered compressed JSONL \(fileURL.lastPathComponent, privacy: .private(mask: .hash)): records=\(parsed.records.count) truncated=\(parsed.hasMoreData) size=\(Int(canvasSize.width))x\(Int(canvasSize.height))"
                )
            case .csv(let parsed):
                html = HTMLRenderer.renderCSV(parsed, config: config)
                canvasSize = PreviewSizeEstimator.estimateCSV(parsed)
                logger.notice(
                    "Rendered compressed CSV \(fileURL.lastPathComponent, privacy: .private(mask: .hash)): rows=\(parsed.rows.count) cols=\(parsed.displayedColumnCount) truncated=\(parsed.hasMoreData) size=\(Int(canvasSize.width))x\(Int(canvasSize.height))"
                )
            }
        } catch {
            logger.error("Failed to preview Archive \(fileURL.lastPathComponent, privacy: .private(mask: .hash)): \(error.localizedDescription, privacy: .private)")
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
