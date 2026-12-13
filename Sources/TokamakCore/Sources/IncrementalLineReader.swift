import Foundation

public struct IncrementalReadResult: Sendable, Equatable {
    public let lines: [String]
    public let newOffset: UInt64
    public let didReset: Bool
    public let fileIdentifier: UInt64?
    public let fileSize: UInt64

    public init(
        lines: [String],
        newOffset: UInt64,
        didReset: Bool,
        fileIdentifier: UInt64?,
        fileSize: UInt64
    ) {
        self.lines = lines
        self.newOffset = newOffset
        self.didReset = didReset
        self.fileIdentifier = fileIdentifier
        self.fileSize = fileSize
    }
}

/// Strictly read-only, incremental UTF-8 line reader backed by byte offsets.
/// Never advances past an incomplete trailing line without a newline delimiter
/// when `includeTrailingPartialLine` is false, avoiding partial JSON reads while
/// another process is actively appending to a log file.
public enum IncrementalLineReader {
    private static let chunkSize = 64 * 1024

    public static func readNewLines(
        from url: URL,
        startingAt savedOffset: UInt64,
        previousFileIdentifier: UInt64? = nil,
        includeTrailingPartialLine: Bool = true
    ) throws -> IncrementalReadResult {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        let fileSize = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let fileIdentifier = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value

        let identifierChanged = previousFileIdentifier != nil && fileIdentifier != nil && previousFileIdentifier != fileIdentifier
        let wasTruncated = fileSize < savedOffset
        let didReset = identifierChanged || wasTruncated
        let startOffset: UInt64 = didReset ? 0 : savedOffset

        if startOffset >= fileSize {
            return IncrementalReadResult(
                lines: [],
                newOffset: startOffset,
                didReset: didReset,
                fileIdentifier: fileIdentifier,
                fileSize: fileSize
            )
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        if startOffset > 0 {
            try handle.seek(toOffset: startOffset)
        }

        var lines: [String] = []
        var pending = Data()
        var committedOffset = startOffset

        while true {
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                break
            }
            pending.append(chunk)

            var searchStart = pending.startIndex
            while let newlineIndex = pending[searchStart...].firstIndex(of: 0x0A) {
                let lineData = pending[searchStart..<newlineIndex]
                let byteLength = pending.distance(from: searchStart, to: newlineIndex) + 1
                committedOffset += UInt64(byteLength)

                if let line = decodeLine(lineData) {
                    lines.append(line)
                }
                searchStart = pending.index(after: newlineIndex)
            }

            if searchStart > pending.startIndex {
                pending.removeSubrange(pending.startIndex..<searchStart)
            }
        }

        if !pending.isEmpty && includeTrailingPartialLine {
            // Only consume a trailing line without '\n' if it parses as a complete JSON object
            // or non-empty trimmed line; if it looks like a truncated JSON write (starts with '{'
            // and doesn't end with '}'), leave committedOffset before it so the next read picks it up.
            if let trailing = decodeLine(pending) {
                let trimmed = trailing.trimmingCharacters(in: .whitespacesAndNewlines)
                let looksTruncatedJSON = trimmed.hasPrefix("{") && !trimmed.hasSuffix("}")
                if !looksTruncatedJSON {
                    lines.append(trailing)
                    committedOffset += UInt64(pending.count)
                }
            }
        }

        return IncrementalReadResult(
            lines: lines,
            newOffset: committedOffset,
            didReset: didReset,
            fileIdentifier: fileIdentifier,
            fileSize: fileSize
        )
    }

    private static func decodeLine(_ data: Data.SubSequence) -> String? {
        var slice = data
        if slice.last == 0x0D {
            slice = slice.dropLast()
        }
        return String(decoding: slice, as: UTF8.self)
    }
}
