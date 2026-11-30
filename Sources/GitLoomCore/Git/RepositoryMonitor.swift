import CoreServices
import Foundation

/// Watches a repository's working tree, gitDir, and shared refs directory via FSEvents with debounced burst coalescing.
public final class RepositoryMonitor: RepositoryMonitoring, Sendable {
    public let debounceInterval: Duration

    public init(debounceInterval: Duration = .milliseconds(150)) {
        self.debounceInterval = debounceInterval
    }

    public func observeChanges(for repository: RepositoryIdentity) -> AsyncStream<RepositoryChangeSignal> {
        let debounce = debounceInterval
        return AsyncStream { continuation in
            let watcher = FSEventsWatcher(
                repository: repository,
                debounceInterval: debounce,
                onSignal: { signal in
                    continuation.yield(signal)
                }
            )
            watcher.start()
            continuation.onTermination = { @Sendable _ in
                watcher.stop()
            }
        }
    }
}

private final class FSEventsWatcher: @unchecked Sendable {
    private let workingTreePath: String
    private let gitDirPath: String
    private let commonGitDirPath: String
    private let debounceSeconds: TimeInterval
    private let onSignal: @Sendable (RepositoryChangeSignal) -> Void
    private let queue = DispatchQueue(label: "com.gitloom.repository-monitor", qos: .utility)

    private var streamRef: FSEventStreamRef?
    private var pendingWorkItem: DispatchWorkItem?
    private var pendingSignal: RepositoryChangeSignal?
    private var stopped = false

    init(
        repository: RepositoryIdentity,
        debounceInterval: Duration,
        onSignal: @escaping @Sendable (RepositoryChangeSignal) -> Void
    ) {
        self.workingTreePath = URL(fileURLWithPath: repository.workingTreePath).resolvingSymlinksInPath().path
        self.gitDirPath = URL(fileURLWithPath: repository.gitDirPath).resolvingSymlinksInPath().path
        self.commonGitDirPath = URL(fileURLWithPath: repository.commonGitDirPath).resolvingSymlinksInPath().path
        let components = debounceInterval.components
        self.debounceSeconds = max(0.01, Double(components.seconds) + Double(components.attoseconds) / 1e18)
        self.onSignal = onSignal
    }

    func start() {
        queue.async { [self] in
            guard !stopped else { return }

            let commonRefsPath = URL(fileURLWithPath: commonGitDirPath).appendingPathComponent("refs").path
            var pathsToWatch: [String] = [workingTreePath]

            if !isSubpath(gitDirPath, of: workingTreePath) {
                pathsToWatch.append(gitDirPath)
            }
            if FileManager.default.fileExists(atPath: commonRefsPath),
               !isSubpath(commonRefsPath, of: workingTreePath),
               !isSubpath(commonRefsPath, of: gitDirPath) {
                pathsToWatch.append(commonRefsPath)
            }

            let retainPointer = Unmanaged.passRetained(self).toOpaque()
            var context = FSEventStreamContext(
                version: 0,
                info: retainPointer,
                retain: nil,
                release: { info in
                    guard let info else { return }
                    Unmanaged<FSEventsWatcher>.fromOpaque(info).release()
                },
                copyDescription: nil
            )

            let callback: FSEventStreamCallback = { _, clientCallBackInfo, numEvents, eventPaths, _, _ in
                guard let clientCallBackInfo else { return }
                let watcher = Unmanaged<FSEventsWatcher>.fromOpaque(clientCallBackInfo).takeUnretainedValue()
                let pathsArray = unsafeBitCast(eventPaths, to: NSArray.self)
                var paths: [String] = []
                paths.reserveCapacity(numEvents)
                for index in 0..<numEvents {
                    if let path = pathsArray[index] as? String {
                        paths.append(path)
                    }
                }
                watcher.handleEvents(paths: paths)
            }

            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagFileEvents |
                kFSEventStreamCreateFlagUseCFTypes |
                kFSEventStreamCreateFlagNoDefer
            )

            guard let stream = FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                pathsToWatch as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.02,
                flags
            ) else {
                Unmanaged<FSEventsWatcher>.fromOpaque(retainPointer).release()
                return
            }

            FSEventStreamSetDispatchQueue(stream, queue)
            if FSEventStreamStart(stream) {
                self.streamRef = stream
            } else {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
            }
        }
    }

    func stop() {
        queue.async { [self] in
            guard !stopped else { return }
            stopped = true
            pendingWorkItem?.cancel()
            pendingWorkItem = nil
            pendingSignal = nil

            if let stream = streamRef {
                streamRef = nil
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
            }
        }
    }

    private func handleEvents(paths: [String]) {
        guard !stopped else { return }

        var batchContainsMetadata = false
        var batchContainsRelevantEvent = false

        for rawPath in paths {
            let resolved = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().path
            if resolved.hasSuffix("/.DS_Store") {
                continue
            }
            batchContainsRelevantEvent = true
            if isSubpath(resolved, of: gitDirPath)
                || isSubpath(resolved, of: commonGitDirPath)
                || resolved.contains("/.git/")
                || resolved.hasSuffix("/.git") {
                batchContainsMetadata = true
            }
        }

        guard batchContainsRelevantEvent else { return }

        let nextSignal: RepositoryChangeSignal = batchContainsMetadata ? .gitMetadataChanged : .workingTreeChanged
        if pendingSignal == nil || nextSignal == .gitMetadataChanged {
            pendingSignal = nextSignal
        }

        pendingWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped, let signal = self.pendingSignal else { return }
            self.pendingSignal = nil
            self.pendingWorkItem = nil
            self.onSignal(signal)
        }
        pendingWorkItem = workItem
        queue.asyncAfter(deadline: .now() + debounceSeconds, execute: workItem)
    }

    private func isSubpath(_ path: String, of parent: String) -> Bool {
        if path == parent { return true }
        let prefix = parent.hasSuffix("/") ? parent : parent + "/"
        return path.hasPrefix(prefix)
    }
}
