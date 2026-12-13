import Foundation

public struct IncrementalScanSummary: Sendable, Equatable {
    public let newOffset: UInt64
    public let didReset: Bool
    public let fileIdentifier: UInt64?
    public let fileSize: UInt64

    public init(
        newOffset: UInt64,
        didReset: Bool,
        fileIdentifier: UInt64?,
        fileSize: UInt64
    ) {
        self.newOffset = newOffset
        self.didReset = didReset
        self.fileIdentifier = fileIdentifier
        self.fileSize = fileSize
    }
}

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

/// Strictly read-only, streaming incremental line reader backed by byte offsets.
/// Never advances past an incomplete trailing JSON line without a newline delimiter,
/// avoiding partial reads while another process is actively appending to a log file.
public enum IncrementalLineReader {
    static let chunkSize = 64 * 1024

    public static func forEachNewLine(
        from url: URL,
        startingAt savedOffset: UInt64,
        previousFileIdentifier: UInt64? = nil,
        forceReset: Bool = false,
        includeTrailingPartialLine: Bool = true,
        onReset: () -> Void = {},
        handler: (Data) -> Void
    ) throws -> IncrementalScanSummary {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        let fileSize = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let fileIdentifier = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value

        let identifierChanged = previousFileIdentifier != nil && fileIdentifier != nil && previousFileIdentifier != fileIdentifier
        let wasTruncated = fileSize < savedOffset
        let didReset = forceReset || identifierChanged || wasTruncated
        let startOffset: UInt64 = didReset ? 0 : savedOffset

        if didReset {
            onReset()
        }

        if startOffset >= fileSize {
            return IncrementalScanSummary(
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

        var pending = Data()
        var committedOffset = startOffset

        while true {
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                break
            }

            let previousCount = pending.count
            pending.append(chunk)

            var lineStart = pending.startIndex
            var searchStart = pending.index(pending.startIndex, offsetBy: previousCount)

            while let newlineIndex = pending[searchStart...].firstIndex(of: 0x0A) {
                let rawLine = pending[lineStart..<newlineIndex]
                let byteLength = pending.distance(from: lineStart, to: newlineIndex) + 1
                committedOffset += UInt64(byteLength)

                handler(stripTrailingCR(rawLine))

                lineStart = pending.index(after: newlineIndex)
                searchStart = lineStart
            }

            if lineStart > pending.startIndex {
                pending.removeSubrange(pending.startIndex..<lineStart)
            }
        }

        if !pending.isEmpty && includeTrailingPartialLine {
            let trimmedData = stripTrailingCR(pending)
            if isCompleteTrailingLine(trimmedData) {
                handler(trimmedData)
                committedOffset += UInt64(pending.count)
            }
        }

        return IncrementalScanSummary(
            newOffset: committedOffset,
            didReset: didReset,
            fileIdentifier: fileIdentifier,
            fileSize: fileSize
        )
    }

    public static func readNewLines(
        from url: URL,
        startingAt savedOffset: UInt64,
        previousFileIdentifier: UInt64? = nil,
        forceReset: Bool = false,
        includeTrailingPartialLine: Bool = true
    ) throws -> IncrementalReadResult {
        var lines: [String] = []
        let summary = try forEachNewLine(
            from: url,
            startingAt: savedOffset,
            previousFileIdentifier: previousFileIdentifier,
            forceReset: forceReset,
            includeTrailingPartialLine: includeTrailingPartialLine
        ) { lineData in
            lines.append(String(decoding: lineData, as: UTF8.self))
        }

        return IncrementalReadResult(
            lines: lines,
            newOffset: summary.newOffset,
            didReset: summary.didReset,
            fileIdentifier: summary.fileIdentifier,
            fileSize: summary.fileSize
        )
    }

    private static func stripTrailingCR(_ data: Data) -> Data {
        if data.last == 0x0D {
            return Data(data.dropLast())
        }
        return Data(data)
    }

    private static func isCompleteTrailingLine(_ data: Data) -> Bool {
        guard let firstNonWhitespace = data.first(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D && $0 != 0x0A }) else {
            return true
        }
        // If it starts like a JSON object or array, only consume it without a trailing '\n'
        // when it is genuinely complete JSON; otherwise wait for the writer to finish.
        if firstNonWhitespace == 0x7B || firstNonWhitespace == 0x5B {
            return (try? JSONSerialization.jsonObject(with: data)) != nil
        }
        return true
    }
}
