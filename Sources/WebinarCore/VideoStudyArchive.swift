import CryptoKit
import Foundation

public struct StudyVideo: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let page: URL

    public init?(page: URL, slot: Int = 0, title: String) {
        guard (0...100_000).contains(slot), var parts = URLComponents(url: page, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        parts.scheme = scheme
        parts.host = host
        parts.user = nil
        parts.password = nil
        parts.fragment = nil
        if (scheme == "https" && parts.port == 443) || (scheme == "http" && parts.port == 80) { parts.port = nil }
        // A small allowlist preserves common video identifiers without retaining signed URLs.
        let identityKeys = Set(["v", "video", "videoid", "video_id", "id", "eventid", "sessionid"])
        let query = (parts.queryItems ?? []).filter {
            identityKeys.contains($0.name.lowercased()) &&
            $0.value?.range(of: #"^[A-Za-z0-9_-]{1,64}$"#, options: .regularExpression) != nil
        }.sorted { ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "") }
        parts.queryItems = query.isEmpty ? nil : query
        guard let safeURL = parts.url else { return nil }
        self.page = safeURL
        self.title = title.isEmpty ? host : String(title.prefix(300))
        self.id = SHA256.hash(data: Data("\(safeURL.absoluteString)\n\(slot)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
}

public struct VideoStudy: Codable, Identifiable, Sendable {
    public let video: StudyVideo
    public private(set) var lines: [TranscriptLine] = []
    public private(set) var updated = Date()
    public var id: String { video.id }
    public init(video: StudyVideo) { self.video = video }

    public mutating func merge(_ incoming: [TranscriptLine]) {
        var byID = Dictionary(lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for line in incoming {
            if byID[line.id]?.japanese != nil, line.japanese == nil { continue }
            byID[line.id] = line
        }
        lines = byID.values.sorted { a, b in
            let da = a.createdAt ?? .distantPast, db = b.createdAt ?? .distantPast
            return da == db ? a.id.uuidString < b.id.uuidString : da < db
        }
        updated = Date()
    }

    public var orderedLines: [TranscriptLine] {
        let timed = lines.filter { Self.mediaRange($0) != nil }.sorted {
            ($0.mediaStart ?? 0, $0.createdAt ?? .distantPast, $0.id.uuidString) <
            ($1.mediaStart ?? 0, $1.createdAt ?? .distantPast, $1.id.uuidString)
        }
        var result: [TranscriptLine] = []
        for line in timed {
            let start = line.mediaStart ?? 0
            let normalized = Self.normalized(line.english)
            let duplicate = result.indices.reversed()
                .prefix { start - (result[$0].mediaStart ?? 0) <= 2 }
                .first { index in
                    let previous = result[index]
                    return !normalized.isEmpty && previous.sessionID != line.sessionID &&
                        abs((line.mediaEnd ?? 0) - (previous.mediaEnd ?? 0)) <= 2 &&
                        Self.normalized(previous.english) == normalized
                }
            if let index = duplicate {
                if result[index].japanese == nil, line.japanese != nil {
                    let previous = result[index]
                    var preferred = line
                    preferred.mediaStart = previous.mediaStart
                    preferred.mediaEnd = previous.mediaEnd
                    result[index] = preferred
                }
            } else { result.append(line) }
        }
        return result + lines.filter { Self.mediaRange($0) == nil }
    }

    private static func mediaRange(_ line: TranscriptLine) -> ClosedRange<Double>? {
        guard let start = line.mediaStart, let end = line.mediaEnd,
              start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
        return start...end
    }

    public var coverage: [ClosedRange<Double>] {
        let ranges = lines.compactMap(Self.mediaRange).sorted { $0.lowerBound < $1.lowerBound }
        var result: [ClosedRange<Double>] = []
        for range in ranges {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else { result.append(range) }
        }
        return result
    }

    private static func normalized(_ text: String) -> [Substring] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }
    }
}

public struct VideoStudyStore: Sendable {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }
    public func read(id: String) throws -> VideoStudy {
        guard id.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil else { throw CocoaError(.fileReadInvalidFileName) }
        let data = try Data(contentsOf: file(id))
        return try JSONDecoder().decode(VideoStudy.self, from: data)
    }
    public func save(_ study: VideoStudy) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(study).write(to: file(study.id), options: .atomic)
    }
    public func list() throws -> [VideoStudy] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return try files.filter { $0.pathExtension == "json" }.map { try read(id: $0.deletingPathExtension().lastPathComponent) }
            .sorted { $0.updated > $1.updated }
    }
    private func file(_ id: String) -> URL { folder.appendingPathComponent(id).appendingPathExtension("json") }
}
