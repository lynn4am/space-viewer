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
        let contentSize: CGSize
        do {
            let content = try ArchiveReader.load(url: fileURL, config: config)
            switch content {
            case .archive(let parsed):
                html = HTMLRenderer.renderArchive(parsed)
                contentSize = CGSize(width: 820, height: 640)
                logger.notice(
                    "Rendered Archive \(fileURL.lastPathComponent, privacy: .public): format=\(parsed.formatName, privacy: .public) files=\(parsed.fileCount) folders=\(parsed.folderCount) encrypted=\(parsed.hasEncryptedContent)"
                )
            case .jsonl(let parsed):
                html = HTMLRenderer.renderJSONL(parsed, config: config)
                contentSize = CGSize(width: 860, height: 680)
                logger.notice(
                    "Rendered compressed JSONL \(fileURL.lastPathComponent, privacy: .public): records=\(parsed.records.count) truncated=\(parsed.hasMoreData)"
                )
            }
        } catch {
            logger.error("Failed to preview Archive \(fileURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            html = HTMLRenderer.renderError(fileName: fileURL.lastPathComponent, message: error.localizedDescription)
            contentSize = CGSize(width: 820, height: 640)
        }

        let payload = Data(html.utf8)
        let reply = QLPreviewReply(
            dataOfContentType: .html,
            contentSize: contentSize
        ) { _ in
            payload
        }
        reply.stringEncoding = .utf8
        return reply
    }
}
