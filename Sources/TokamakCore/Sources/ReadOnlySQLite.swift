import Foundation
import SQLite3

/// Strictly read-only SQLite helper that never writes `-wal` or `-shm` files into the source directory.
///
/// - When no non-empty `-wal` sidecar exists, opens the database exclusively with
///   `mode=ro&immutable=1` (`SQLITE_OPEN_READONLY | SQLITE_OPEN_URI`).
/// - When a non-empty `-wal` sidecar exists, copies `<db>` and `<db>-wal` into an isolated
///   temporary directory and opens the temporary copy read-only so uncheckpointed WAL rows
///   are visible without ever touching the user's log directory (and works even on `chmod 555`
///   read-only directories).
internal enum ReadOnlySQLite {
    static func withConnection<T>(
        to url: URL,
        _ body: (OpaquePointer) throws -> T
    ) rethrows -> T? {
        let fm = FileManager.default
        let sourcePath = url.path(percentEncoded: false)
        guard fm.fileExists(atPath: sourcePath) else { return nil }

        let walPath = sourcePath + "-wal"
        let hasNonEmptyWAL: Bool
        if let walAttrs = try? fm.attributesOfItem(atPath: walPath),
           let walSize = (walAttrs[.size] as? NSNumber)?.uint64Value,
           walSize > 0 {
            hasNonEmptyWAL = true
        } else {
            hasNonEmptyWAL = false
        }

        if !hasNonEmptyWAL {
            let uri = "file:\(escapeURIPath(sourcePath))?mode=ro&immutable=1"
            var db: OpaquePointer?
            guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
                  let db else {
                if let db { sqlite3_close_v2(db) }
                return nil
            }
            defer { sqlite3_close_v2(db) }
            sqlite3_busy_timeout(db, 100)
            return try body(db)
        }

        // Snapshot <db> + <db>-wal into a private temporary directory so SQLite can read WAL pages
        // and create its own temporary -shm without ever writing into the user's log directory.
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("tokamak-sqlite-ro-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        defer { try? fm.removeItem(at: tempDir) }

        let tempDBURL = tempDir.appendingPathComponent("snapshot.sqlite", isDirectory: false)
        let tempWALURL = tempDir.appendingPathComponent("snapshot.sqlite-wal", isDirectory: false)
        do {
            try fm.copyItem(at: url, to: tempDBURL)
            try fm.copyItem(at: URL(fileURLWithPath: walPath), to: tempWALURL)
        } catch {
            return nil
        }

        let tempURI = "file:\(escapeURIPath(tempDBURL.path(percentEncoded: false)))?mode=ro"
        var db: OpaquePointer?
        guard sqlite3_open_v2(tempURI, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close_v2(db) }
            return nil
        }
        defer { sqlite3_close_v2(db) }
        sqlite3_busy_timeout(db, 100)
        return try body(db)
    }

    static func escapeURIPath(_ path: String) -> String {
        path
            .replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "?", with: "%3F")
            .replacingOccurrences(of: "#", with: "%23")
            .replacingOccurrences(of: " ", with: "%20")
    }
}
