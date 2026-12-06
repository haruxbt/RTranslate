import Foundation

public enum HistoryStorage {
    public static func current(in support: URL) -> URL {
        support.appendingPathComponent("RTranslate/History/history.json")
    }

    /// Relocate the previous file only after validating the active history.
    /// On an interrupted merge, retrying keeps the same set of record IDs.
    public static func migrate(in support: URL) throws {
        let manager = FileManager.default
        let previous = support.appendingPathComponent("WebinarNihongo/history.json")
        guard manager.fileExists(atPath: previous.path) else { return }
        let destination = current(in: support)
        let folder = destination.deletingLastPathComponent()
        let decoder = JSONDecoder()
        let incoming = try decoder.decode([TranscriptLine].self, from: Data(contentsOf: previous))
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)

        guard manager.fileExists(atPath: destination.path) else {
            try manager.moveItem(at: previous, to: destination)
            return
        }
        var combined = try decoder.decode([TranscriptLine].self, from: Data(contentsOf: destination))
        var known = Set(combined.map(\.id))
        combined.append(contentsOf: incoming.filter { known.insert($0.id).inserted })
        let merged = try JSONEncoder().encode(combined)
        try merged.write(to: destination, options: .atomic)
        // Retain the original if two histories existed, including conflicting record versions.
        try manager.moveItem(at: previous, to: folder.appendingPathComponent("legacy-\(UUID().uuidString).json"))
    }
}
