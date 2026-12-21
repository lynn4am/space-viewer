import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct HeadLine: Sendable, Equatable {
    public let lineNumber: Int
    public let data: Data
    public let truncatedByLineLimit: Bool
    public let truncatedBySizeLimit: Bool

    public init(
        lineNumber: Int,
        data: Data,
        truncatedByLineLimit: Bool,
        truncatedBySizeLimit: Bool
    ) {
        self.lineNumber = lineNumber
        self.data = data
        self.truncatedByLineLimit = truncatedByLineLimit
        self.truncatedBySizeLimit = truncatedBySizeLimit
    }
}

public struct HeadLinesResult: Sendable {
    public let lines: [HeadLine]
    public let totalFileSize: UInt64
    public let bytesRead: Int
    public let stoppedByLineLimit: Bool
    public let stoppedBySizeLimit: Bool
    public let hasMoreData: Bool

    public init(
        lines: [HeadLine],
        totalFileSize: UInt64,
        bytesRead: Int,
        stoppedByLineLimit: Bool,
        stoppedBySizeLimit: Bool,
        hasMoreData: Bool
    ) {
        self.lines = lines
        self.totalFileSize = totalFileSize
        self.bytesRead = bytesRead
        self.stoppedByLineLimit = stoppedByLineLimit
        self.stoppedBySizeLimit = stoppedBySizeLimit
        self.hasMoreData = hasMoreData
    }
}

public struct HeadTextResult: Sendable, Equatable {
    public let text: String
    public let totalFileSize: UInt64
    public let bytesRead: Int
    public let stoppedBySizeLimit: Bool
    public let hasMoreData: Bool
}

public struct HeadBytesResult: Sendable, Equatable {
    public let data: Data
    public let totalFileSize: UInt64
    public let bytesRead: Int
    public let truncatedBySizeLimit: Bool

    public init(
        data: Data,
        totalFileSize: UInt64,
        bytesRead: Int,
        truncatedBySizeLimit: Bool
    ) {
        self.data = data
        self.totalFileSize = totalFileSize
        self.bytesRead = bytesRead
        self.truncatedBySizeLimit = truncatedBySizeLimit
    }
}

public enum StreamReader {
    public static func fileSize(of url: URL) -> UInt64 {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber {
            return size.uint64Value
        }
        return 0
    }

    /// Streams non-empty lines from the head of `url`, bounded by `maxLines`, `maxTotalBytes`, and `maxLineBytes`.
    public static func readHeadLines(
        url: URL,
        maxLines: Int,
        maxTotalBytes: Int,
        maxLineBytes: Int
    ) throws -> HeadLinesResult {
        let total = fileSize(of: url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        return try readHeadLines(
            totalFileSize: total,
            maxLines: maxLines,
            maxTotalBytes: maxTotalBytes,
            maxLineBytes: maxLineBytes
        ) { count in
            try handle.read(upToCount: count) ?? Data()
        }
    }

    /// Streams non-empty lines from an arbitrary byte source (e.g. a file handle or compressed stream),
    /// bounded by `maxLines`, `maxTotalBytes`, and `maxLineBytes`.
    public static func readHeadLines(
        totalFileSize: UInt64,
        maxLines: Int,
        maxTotalBytes: Int,
        maxLineBytes: Int,
        readChunk: (_ maxCount: Int) throws -> Data
    ) throws -> HeadLinesResult {
        let lineLimit = max(1, maxLines)
        let totalByteLimit = max(1, maxTotalBytes)
        let perLineLimit = max(256, maxLineBytes)

        var lines: [HeadLine] = []
        lines.reserveCapacity(min(lineLimit, 256))

        var currentLine = Data()
        currentLine.reserveCapacity(min(perLineLimit, 4096))
        var currentLineTruncated = false
        var currentLineNumber = 1

        var bytesRead = 0
        var stoppedByLineLimit = false
        var stoppedBySizeLimit = false
        var reachedEOF = false
        var hasLeftoverInChunk = false

        func flushCurrentLine(truncatedBySize: Bool) {
            if currentLine.last == 0x0D {
                currentLine.removeLast()
            }
            let isOnlyWhitespace = !currentLineTruncated && !truncatedBySize && currentLine.allSatisfy {
                $0 == 0x20 || $0 == 0x09 || $0 == 0x0D
            }
            if !isOnlyWhitespace && !currentLine.isEmpty {
                let sanitized = (currentLineTruncated || truncatedBySize)
                    ? trimIncompleteUTF8Tail(currentLine)
                    : currentLine
                lines.append(
                    HeadLine(
                        lineNumber: currentLineNumber,
                        data: sanitized,
                        truncatedByLineLimit: currentLineTruncated,
                        truncatedBySizeLimit: truncatedBySize
                    )
                )
            }
            currentLine.removeAll(keepingCapacity: true)
            currentLineTruncated = false
            currentLineNumber += 1
        }

        func processSlice(_ slice: Data) {
            slice.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress, rawBuffer.count > 0 else { return }
                let count = rawBuffer.count
                var offset = 0

                while offset < count {
                    let remaining = count - offset
                    let cursor = base.advanced(by: offset)
                    let found = memchr(cursor, Int32(0x0A), remaining)

                    let segmentLength: Int
                    let foundNewline: Bool
                    if let found {
                        segmentLength = cursor.distance(to: UnsafeRawPointer(found))
                        foundNewline = true
                    } else {
                        segmentLength = remaining
                        foundNewline = false
                    }

                    if segmentLength > 0 {
                        let available = perLineLimit - currentLine.count
                        if available > 0 {
                            let toCopy = min(segmentLength, available)
                            currentLine.append(
                                cursor.assumingMemoryBound(to: UInt8.self),
                                count: toCopy
                            )
                            if segmentLength > toCopy {
                                currentLineTruncated = true
                            }
                        } else {
                            currentLineTruncated = true
                        }
                    }

                    if foundNewline {
                        bytesRead += segmentLength + 1
                        offset += segmentLength + 1
                        flushCurrentLine(truncatedBySize: false)
                        if lines.count >= lineLimit {
                            stoppedByLineLimit = true
                            if offset < count {
                                hasLeftoverInChunk = true
                            }
                            return
                        }
                    } else {
                        bytesRead += segmentLength
                        offset += segmentLength
                    }
                }
            }
        }

        // Strip leading UTF-8 BOM if present
        let bomProbe = try readChunk(min(3, totalByteLimit))
        if bomProbe.isEmpty {
            reachedEOF = true
        } else if bomProbe.count == 3 && bomProbe[0] == 0xEF && bomProbe[1] == 0xBB && bomProbe[2] == 0xBF {
            bytesRead += 3
        } else {
            processSlice(bomProbe)
        }

        let chunkSize = 32_768
        while !reachedEOF && !stoppedByLineLimit && bytesRead < totalByteLimit && lines.count < lineLimit {
            let remaining = totalByteLimit - bytesRead
            let toRead = min(chunkSize, remaining)
            let chunk = try readChunk(toRead)
            if chunk.isEmpty {
                reachedEOF = true
                break
            }
            processSlice(chunk)
        }

        var hasMoreData = hasLeftoverInChunk
        if !hasMoreData && !reachedEOF {
            if let probe = try? readChunk(1), !probe.isEmpty {
                hasMoreData = true
            } else {
                reachedEOF = true
            }
        }

        if !stoppedByLineLimit && hasMoreData && bytesRead >= totalByteLimit {
            stoppedBySizeLimit = true
        }

        if !currentLine.isEmpty && lines.count < lineLimit {
            flushCurrentLine(truncatedBySize: stoppedBySizeLimit)
        }

        return HeadLinesResult(
            lines: lines,
            totalFileSize: max(totalFileSize, UInt64(bytesRead)),
            bytesRead: bytesRead,
            stoppedByLineLimit: stoppedByLineLimit,
            stoppedBySizeLimit: stoppedBySizeLimit,
            hasMoreData: hasMoreData || stoppedByLineLimit || stoppedBySizeLimit
        )
    }

    /// Streams raw UTF-8 text from the head of `url`, bounded strictly by `maxTotalBytes`.
    /// Preserves blank lines (required for Markdown structure) and trims truncated tails cleanly.
    public static func readHeadText(
        url: URL,
        maxTotalBytes: Int
    ) throws -> HeadTextResult {
        let total = fileSize(of: url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let totalByteLimit = max(1, maxTotalBytes)
        var buffer = Data()
        buffer.reserveCapacity(min(totalByteLimit, 65_536))

        var bytesRead = 0
        var reachedEOF = false

        // Strip leading UTF-8 BOM if present
        let bomProbe = try handle.read(upToCount: min(3, totalByteLimit)) ?? Data()
        if bomProbe.isEmpty {
            reachedEOF = true
        } else if bomProbe.count == 3 && bomProbe[0] == 0xEF && bomProbe[1] == 0xBB && bomProbe[2] == 0xBF {
            bytesRead += 3
        } else {
            buffer.append(bomProbe)
            bytesRead += bomProbe.count
        }

        let chunkSize = 32_768
        while !reachedEOF && bytesRead < totalByteLimit {
            let remaining = totalByteLimit - bytesRead
            let toRead = min(chunkSize, remaining)
            guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
                reachedEOF = true
                break
            }
            buffer.append(chunk)
            bytesRead += chunk.count
        }

        var hasMoreData = false
        if !reachedEOF {
            if let probe = try? handle.read(upToCount: 1), !probe.isEmpty {
                hasMoreData = true
            } else {
                reachedEOF = true
            }
        }

        let stoppedBySizeLimit = hasMoreData && bytesRead >= totalByteLimit
        if stoppedBySizeLimit {
            buffer = trimIncompleteUTF8Tail(buffer)
            // Avoid slicing halfway through a Markdown construct by backing up to a nearby newline.
            if let lastNewline = buffer.lastIndex(of: 0x0A),
               lastNewline > buffer.startIndex,
               (buffer.endIndex - lastNewline) <= 16_384 {
                buffer = Data(buffer[..<lastNewline])
            }
        }

        var text = String(decoding: buffer, as: UTF8.self)
        if text.utf8.contains(UInt8(ascii: "\r")) {
            text = text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        }

        return HeadTextResult(
            text: text,
            totalFileSize: max(total, UInt64(bytesRead)),
            bytesRead: bytesRead,
            stoppedBySizeLimit: stoppedBySizeLimit,
            hasMoreData: hasMoreData
        )
    }

    /// Reads at most `maxBytes` from an arbitrary byte source (e.g. a compressed archive stream).
    public static func readHeadBytes(
        totalFileSize: UInt64,
        maxBytes: Int,
        readChunk: (_ maxCount: Int) throws -> Data
    ) throws -> HeadBytesResult {
        let limit = max(1, maxBytes)
        var buffer = Data()
        buffer.reserveCapacity(min(limit, 65_536))

        let chunkSize = 32_768
        var reachedEOF = false

        while buffer.count < limit {
            let remaining = limit - buffer.count
            let chunk = try readChunk(min(chunkSize, remaining))
            if chunk.isEmpty {
                reachedEOF = true
                break
            }
            if buffer.count + chunk.count > limit {
                let take = limit - buffer.count
                buffer.append(chunk.prefix(take))
                return HeadBytesResult(
                    data: buffer,
                    totalFileSize: max(totalFileSize, UInt64(buffer.count)),
                    bytesRead: buffer.count,
                    truncatedBySizeLimit: true
                )
            }
            buffer.append(chunk)
        }

        var truncated = false
        if !reachedEOF {
            if let probe = try? readChunk(1), !probe.isEmpty {
                truncated = true
            }
        }

        return HeadBytesResult(
            data: buffer,
            totalFileSize: max(totalFileSize, UInt64(buffer.count)),
            bytesRead: buffer.count,
            truncatedBySizeLimit: truncated
        )
    }

    /// Removes trailing incomplete multi-byte UTF-8 sequence so truncated buffers decode cleanly without replacement chars.
    public static func trimIncompleteUTF8Tail(_ data: Data) -> Data {
        guard !data.isEmpty else { return data }
        let count = data.count
        let start = data.startIndex
        var trailingContinuations = 0

        var pos = count - 1
        while pos >= 0 && trailingContinuations < 4 {
            let b = data[start + pos]
            if (b & 0xC0) == 0x80 {
                trailingContinuations += 1
                pos -= 1
            } else {
                let expectedLength: Int
                if (b & 0x80) == 0 {
                    expectedLength = 1
                } else if (b & 0xE0) == 0xC0 {
                    expectedLength = 2
                } else if (b & 0xF0) == 0xE0 {
                    expectedLength = 3
                } else if (b & 0xF8) == 0xF0 {
                    expectedLength = 4
                } else {
                    return data
                }
                let actualLength = trailingContinuations + 1
                if actualLength < expectedLength {
                    return data.prefix(pos)
                }
                return data
            }
        }
        return data
    }
}
