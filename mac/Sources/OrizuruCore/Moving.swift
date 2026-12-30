import Foundation

/// Orizuru was called Cairn at first. This brings along the library from then.
public enum Moving {
    public static let oldApp = "app.cairn.mac"

    /// Moves everything in one step, or nothing at all. False if there was nothing to move, or there's a library here already.
    @discardableResult
    public static func library(from old: URL, to new: URL) throws -> Bool {
        let files = FileManager.default
        guard files.fileExists(atPath: old.appending(path: "library.db").path), !files.fileExists(atPath: new.appending(path: "library.db").path) else { return false }
        // An empty folder may be there already. One with something in it isn't ours to replace.
        if files.fileExists(atPath: new.path) {
            guard try files.contentsOfDirectory(atPath: new.path).allSatisfy({ $0 == ".DS_Store" }) else { throw LookupError("Your library from Cairn can't be moved, because there's something else in \(new.path).") }
            try files.removeItem(at: new)
        }
        try files.moveItem(at: old, to: new)
        return true
    }

    /// Settings that were made then and not since.
    public static func settings(_ old: [String: Any], to new: UserDefaults, existing: [String: Any]) {
        for (name, value) in old where existing[name] == nil { new.set(value, forKey: name) }
    }
}
