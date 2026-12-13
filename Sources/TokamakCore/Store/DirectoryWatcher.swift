import CoreServices
import Foundation

/// Strictly read-only recursive directory watcher backed by macOS `FSEventStream`.
/// Coalesces bursts of filesystem writes via a debounce interval before invoking `onChange`.
public final class DirectoryWatcher: @unchecked Sendable {
    private final class CallbackContext {
        weak var watcher: DirectoryWatcher?

        init(watcher: DirectoryWatcher) {
            self.watcher = watcher
        }
    }

    private let directories: [URL]
    private let debounceInterval: TimeInterval
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.tokamak.directory-watcher", qos: .utility)

    // Protected by `queue` while active; exclusively owned in `deinit`.
    private var stream: FSEventStreamRef?
    private var pendingWorkItem: DispatchWorkItem?
    private var isRunning = false

    public init(
        directories: [URL],
        debounceInterval: TimeInterval = 0.4,
        onChange: @escaping @Sendable () -> Void
    ) {
        self.directories = directories
        self.debounceInterval = max(0.05, debounceInterval)
        self.onChange = onChange
    }

    deinit {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        isRunning = false
    }

    public func start() {
        queue.sync {
            startLocked()
        }
    }

    public func stop() {
        queue.sync {
            stopLocked()
        }
    }

    private func startLocked() {
        guard !isRunning else { return }

        let paths = normalizedWatchPaths(from: directories)
        guard !paths.isEmpty else { return }

        let contextBox = CallbackContext(watcher: self)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(contextBox).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<CallbackContext>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<CallbackContext>.fromOpaque(info).release()
            },
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, clientCallBackInfo, _, _, _, _ in
            guard let clientCallBackInfo else { return }
            let box = Unmanaged<CallbackContext>.fromOpaque(clientCallBackInfo).takeUnretainedValue()
            box.watcher?.scheduleDebouncedNotificationLocked()
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )
        let streamLatency = CFTimeInterval(min(debounceInterval, 0.2))

        let createdStream = withExtendedLifetime(contextBox) {
            FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                paths as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                streamLatency,
                flags
            )
        }

        guard let createdStream else { return }

        FSEventStreamSetDispatchQueue(createdStream, queue)
        if FSEventStreamStart(createdStream) {
            self.stream = createdStream
            self.isRunning = true
        } else {
            FSEventStreamInvalidate(createdStream)
            FSEventStreamRelease(createdStream)
        }
    }

    private func stopLocked() {
        isRunning = false
        pendingWorkItem?.cancel()
        pendingWorkItem = nil

        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    private func scheduleDebouncedNotificationLocked() {
        guard isRunning else { return }

        pendingWorkItem?.cancel()
        let handler = onChange
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.pendingWorkItem = nil
            // Dispatch outside `self.queue` so callers can safely invoke `stop()` from `onChange`.
            DispatchQueue.global(qos: .utility).async {
                handler()
            }
        }
        pendingWorkItem = workItem
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)
    }

    private func normalizedWatchPaths(from urls: [URL]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []

        for url in urls {
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            let path = resolved.path(percentEncoded: false)
            guard !path.isEmpty else { continue }
            if seen.insert(path).inserted {
                result.append(path)
            }
        }

        return result
    }
}
