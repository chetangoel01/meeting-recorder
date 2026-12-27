import Foundation

// How the notes are read and written. In iCloud Drive another process moves
// the same files around, so there every change is announced to it first; on
// this device alone, nothing needs to be.
struct LibraryFiles: Sendable {
    let isInCloud: Bool

    func write(_ text: String, to url: URL) throws {
        try change(url, options: .forReplacing) { try text.write(to: $0, atomically: true, encoding: .utf8) }
    }

    func read(_ url: URL) throws -> String {
        guard isInCloud else { return try String(contentsOf: url, encoding: .utf8) }
        // Reading a file that is still in iCloud would wait for the download.
        guard Self.isDownloaded(url) else { throw CocoaError(.ubiquitousFileUnavailable) }
        return try coordinate { coordinator, problem, finish in
            coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: problem) { url in
                finish { try String(contentsOf: url, encoding: .utf8) }
            }
        }
    }

    func copy(_ source: URL, to destination: URL) throws {
        try change(destination, options: .forReplacing) { try FileManager.default.copyItem(at: source, to: $0) }
    }

    func move(_ source: URL, to destination: URL) throws {
        guard isInCloud else { return try FileManager.default.moveItem(at: source, to: destination) }
        try coordinate { coordinator, problem, finish in
            coordinator.coordinate(
                writingItemAt: source, options: .forMoving,
                writingItemAt: destination, options: .forReplacing,
                error: problem
            ) { from, to in
                finish {
                    try FileManager.default.moveItem(at: from, to: to)
                    coordinator.item(at: from, didMoveTo: to)
                }
            }
        }
    }

    func remove(_ url: URL) throws {
        try change(url, options: .forDeleting) { try FileManager.default.removeItem(at: $0) }
    }

#if os(macOS)
    func trash(_ url: URL) throws {
        try change(url, options: .forDeleting) { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    }
#else
    // The iPhone has no Trash, so the app asks before it gets here. iCloud
    // Drive keeps deleted files for a while under Recently Deleted.
    func trash(_ url: URL) throws {
        try remove(url)
    }
#endif

    // Files outside iCloud are always there.
    static func isDownloaded(_ url: URL) -> Bool {
        var url = url
        url.removeAllCachedResourceValues()
        let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        return status != .notDownloaded
    }

    // MARK: - Coordination

    private func change(
        _ url: URL,
        options: NSFileCoordinator.WritingOptions,
        _ action: @escaping (URL) throws -> Void
    ) throws {
        guard isInCloud else { return try action(url) }
        try coordinate { coordinator, problem, finish in
            coordinator.coordinate(writingItemAt: url, options: options, error: problem) { url in
                finish { try action(url) }
            }
        }
    }

    // The coordinator calls back before it returns, or reports why it didn't.
    private func coordinate<Value>(
        _ body: (NSFileCoordinator, NSErrorPointer, (() throws -> Value) -> Void) -> Void
    ) throws -> Value {
        var result: Result<Value, any Error>?
        var problem: NSError?
        body(NSFileCoordinator(), &problem) { action in result = Result { try action() } }
        if let problem { throw problem }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }
}
