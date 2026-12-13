import SwiftUI
import UniformTypeIdentifiers
import WebinarCore

func studyClock(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < 100_000_000 else { return "—" }
    let value = Int(seconds)
    return String(format: "%d:%02d", value / 60, value % 60)
}

struct StudyLibraryView: View {
    @ObservedObject var archive: StudyArchive
    let canScan: Bool
    @State private var studies: [VideoStudy] = []
    @State private var selectedID: String?
    @State private var scope = Scope.both
    @State private var rows: [TranscriptLine] = []
    @State private var gaps: [ClosedRange<Double>] = []
    @State private var report: ReportSelection?
    @State private var scanTask: Task<Void, Never>?
    @State private var candidates: [QualityCandidate] = []
    @State private var message = ""
    @State private var progress = 0

    private enum Scope: String, CaseIterable, Identifiable {
        case both = "対訳", english = "英語", japanese = "日本語"
        var id: Self { self }
    }
    private struct ReportSelection: Identifiable {
        let id = UUID()
        let index: Int?
        var candidate: QualityCandidate? = nil
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedID) {
                ForEach(studies) { study in
                    VStack(alignment: .leading) {
                        Text(study.video.title).lineLimit(2)
                        Text(study.video.page.host ?? "").font(.caption).foregroundStyle(.secondary)
                    }.tag(study.id)
                }
            }.navigationTitle("視聴記録").navigationSplitViewColumnWidth(min: 175, ideal: 215)
        } detail: {
            if let study = studies.first(where: { $0.id == selectedID }) {
                detail(study)
            } else {
                ContentUnavailableView("視聴記録はまだありません", systemImage: "text.book.closed",
                                       description: Text("Safari拡張から動画を翻訳すると、英語と日本語がここに保存されます。"))
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !archive.error.isEmpty { Text("保存エラー · " + archive.error).font(.caption).padding(8) }
        }
        .frame(minWidth: 800, minHeight: 605)
        .task { reload() }
        .onChange(of: archive.revision) { _, _ in reload() }
        .onChange(of: selectedID) { _, _ in selectStudy() }
        .onDisappear { scanTask?.cancel() }
        .sheet(item: $report) { item in
            let selected = item.index.flatMap { rows.indices.contains($0) ? rows[$0] : nil }
            let original = studies.first { $0.id == selectedID }?.lines ?? rows
            let index = selected.flatMap { row in original.firstIndex { $0.id == row.id } }
            QualityReportView(lines: original, initialIndex: index, candidate: item.candidate)
        }
    }

    private func detail(_ study: VideoStudy) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(study.video.title).font(.title2.bold()).lineLimit(2)
            Text("\(rows.count)区間 · \(Set(study.lines.compactMap(\.sessionID)).count)回の視聴記録").font(.caption).foregroundStyle(.secondary)
            if !gaps.isEmpty {
                DisclosureGroup("文字起こしの記録がない区間 · \(gaps.count)件") {
                    ScrollView {
                        Text(gaps.map { studyClock($0.lowerBound) + "–" + studyClock($0.upperBound) }.joined(separator: "、"))
                            .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 76)
                }
            }
            HStack {
                Picker("表示", selection: $scope) {
                    ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).fixedSize()
                Spacer()
                Button("全文を書き出す…") { export() }.disabled(rows.isEmpty)
                Button(scanTask == nil ? "AIで誤りを探す" : "探索を停止") { toggleScan() }
                    .disabled(rows.isEmpty || ((!QualityModel.available || !canScan) && scanTask == nil))
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            else if !QualityModel.available {
                Text("AIでの確認にはApple Intelligenceが必要です。").font(.caption).foregroundStyle(.secondary)
            }
            if scanTask != nil { ProgressView(value: Double(progress), total: Double(max(1,rows.count))) }
            if !candidates.isEmpty {
                DisclosureGroup("AIが見つけた確認候補 · \(candidates.count)件") {
                    ScrollView {
                        VStack(alignment: .leading) {
                            ForEach(candidates) { item in
                                Button("\(item.kind.label) · \(item.actual) → \(item.expected)") {
                                    if let index = rows.firstIndex(where: { $0.id == item.lineID }) {
                                        report = ReportSelection(index: index, candidate: item)
                                    }
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 106)
                }
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, line in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(line.mediaStart.map(studyClock) ?? "動画時刻なし").monospacedDigit().foregroundStyle(.secondary)
                                Spacer()
                                Button("誤りを報告…") { report = ReportSelection(index: index) }.buttonStyle(.link)
                            }.font(.caption)
                            if scope != .japanese { Text(line.english).textSelection(.enabled) }
                            if scope != .english { Text(line.japanese ?? "翻訳なし").foregroundStyle(line.japanese == nil ? .secondary : .primary).textSelection(.enabled) }
                            Divider()
                        }
                    }
                }
            }
        }.padding(20).navigationTitle("全文・対訳")
    }

    private func reload() {
        do {
            studies = try archive.list()
            if selectedID == nil || !studies.contains(where: { $0.id == selectedID }) { selectedID = studies.first?.id }
            if scanTask == nil && report == nil { updateLines() }
        } catch { message = "記録を読み込めませんでした。" }
    }

    private func selectStudy() {
        scanTask?.cancel(); scanTask = nil
        candidates = []; report = nil; message = ""
        updateLines()
    }

    private func updateLines() {
        let study = studies.first { $0.id == selectedID }
        rows = study?.orderedLines ?? []
        let spans = study?.coverage ?? []
        gaps = zip(spans, spans.dropFirst()).compactMap { first, second in
            second.lowerBound - first.upperBound > 3 ? first.upperBound...second.lowerBound : nil
        }
        if let first = spans.first, first.lowerBound > 3 { gaps.insert(0...first.lowerBound, at: 0) }
    }

    private func toggleScan() {
        if let scanTask { scanTask.cancel(); return }
        let captured = rows
        let id = selectedID
        progress = 0; candidates = []; message = "このMacで全文を確認中…"
        scanTask = Task {
            defer { if selectedID == id { scanTask = nil } }
            do {
                let result = try await QualityModel.scan(captured) { position, findings in
                    guard !Task.isCancelled, selectedID == id else { return }
                    progress = position
                    candidates = findings
                }
                guard !Task.isCancelled, selectedID == id else { return }
                candidates = result
                message = "全文を確認しました。報告に含める内容を確認できます。"
            } catch is CancellationError {
                if selectedID == id { message = "確認を中断しました。" }
            } catch {
                if selectedID == id { message = "区間 \(progress) まで確認しました。AIでの確認を完了できませんでした。" }
            }
        }
    }

    private func export() {
        let text = rows.map { row -> String in
            var parts = [row.mediaStart.map(studyClock) ?? "動画時刻なし"]
            if scope != .japanese { parts.append(row.english) }
            if scope != .english { parts.append(row.japanese ?? "翻訳なし") }
            return parts.joined(separator: "\n")
        }.joined(separator: "\n\n")
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "RTranslate-全文.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try text.write(to: url, atomically: true, encoding: .utf8) }
        catch { message = "全文を書き出せませんでした。" }
    }
}
