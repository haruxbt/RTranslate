import Combine
import Foundation
import WebinarCore

@MainActor
final class StudyArchive: ObservableObject {
    private let store: VideoStudyStore
    private var videos: [UUID: StudyVideo] = [:]
    private var pending: [String: (video: StudyVideo, rows: [UUID: TranscriptLine])] = [:]
    @Published private(set) var revision = 0
    @Published private(set) var error = ""

    init(folder: URL) { store = VideoStudyStore(folder: folder) }

    func begin(_ video: StudyVideo, session: UUID) {
        videos[session] = video
    }

    func video(for session: UUID) -> StudyVideo? { videos[session] }

    func record(_ line: TranscriptLine) {
        guard let video = line.studyVideo else { return }
        pending[video.id, default: (video, [:])].rows[line.id] = line
    }

    func flush() {
        guard !pending.isEmpty else { return }
        var failed: [String] = []
        for (id, batch) in pending {
            do {
                var study: VideoStudy
                do { study = try store.read(id: id) }
                catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile {
                    study = VideoStudy(video: batch.video)
                }
                study.merge(Array(batch.rows.values))
                try store.save(study)
                pending[id] = nil
                revision += 1
            } catch { failed.append(error.localizedDescription) }
        }
        error = failed.first ?? ""
    }

    func list() throws -> [VideoStudy] { try store.list() }
    func reset() { pending.removeAll(); videos.removeAll(); error = ""; revision += 1 }
}
