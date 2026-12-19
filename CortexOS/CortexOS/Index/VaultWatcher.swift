import CoreServices
import Foundation

/// Vigia a pasta do vault com FSEvents e avisa quando algo visível muda.
/// Mudanças só em pastas ocultas (`.git/`, `.obsidian/`, `.trash/`) são ignoradas.
nonisolated final class VaultWatcher: @unchecked Sendable {
    private let rootPath: String
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "local.cortexos.vault-watcher")
    private var stream: FSEventStreamRef?

    init(url: URL, onChange: @escaping @Sendable () -> Void) {
        // O FSEvents informa caminhos reais (por exemplo /private/var/…), então compara com o realpath.
        let path = url.standardizedFileURL.path
        rootPath = realpath(path, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? path
        self.onChange = onChange
    }

    deinit { stop() }

    func start() {
        guard stream == nil else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<VaultWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue()
            let list = (array as? [String]) ?? []
            watcher.handle(Array(list.prefix(count)))
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes
                                             | kFSEventStreamCreateFlagFileEvents
                                             | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [rootPath] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               0.25, flags) else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func handle(_ paths: [String]) {
        let prefix = rootPath + "/"
        let relevant = paths.contains { path in
            guard path.hasPrefix(prefix) else { return path == rootPath }
            return !path.dropFirst(prefix.count).split(separator: "/").contains { $0.hasPrefix(".") }
        }
        if relevant { onChange() }
    }
}
