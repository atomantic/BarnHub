import Foundation

enum FileCoordination {
    /// Keeps access to the resolved URL within the coordination window, so
    /// File Providers can make the item available before it is read.
    static func read<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        var result: Result<T, Error>?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { resolved in
            result = Result { try body(resolved) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }
}
