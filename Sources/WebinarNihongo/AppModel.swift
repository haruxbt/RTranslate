import AppKit
import SwiftUI
import Translation
import ScreenCaptureKit
import WebinarCore
import Combine
import SafariServices
import CoreImage

@MainActor
final class AppModel: ObservableObject {
    private var lastStopReason: String?
    @Published var settingsPage: SettingsPage = .overview
    @Published var dictionaryRequest: String?
    var safariRecentlyConnected: Bool { Date().timeIntervalSince(browserLastSeen) < 15 }
    @Published var status = "停止中：対象を選択してください"
    @Published var running = false
    @Published var busy = false
    @Published var windows: [SCWindow] = []
    @Published var selected: UInt32 = 0
    @Published var systemTargetSelected = false
    private var selectedFilter: SCContentFilter?
    private let sharingPicker = SharingPicker()
    private var extensionServer: ExtensionBridgeServer?
    let assets = AssetManager()
    let updates = UpdateChecker()
    private var updateObservation: AnyCancellable?
    private var browserLastSeen = Date.distantPast
    private var uninstallSelection: [String: Bool]?
    private var uninstallToken: String?
    @Published private(set) var pageReading = false
    private var pageTask: Task<Void, Never>?
    private var pageSession: UUID?
    private var pageMessage = "読み上げを開始できます"
    private var browserSession: String?
    private var browserHistoryID: UUID?
    private var browserPageURL: String?
    private var browserAudio: AudioBridge?
    private var browserActivity: NSObjectProtocol?
    private var browserSequence = 0
    private var browserLookahead = false
    private var browserEnded = false
    private var browserInputEnding = false
    private var browserInputFinished = false
    private var browserFinished = false
    private var browserEndTask: Task<Void, Never>?

    private var browserMediaStart: Double?
    private var inputLead: Double? {
        guard let start = browserMediaStart, let position = browserVideoPosition else { return nil }
        return start + Double(browserSequence) * 0.5 - position
    }
    private var browserClock = BrowserPlaybackClock()
    @Published private var browserVideoPosition: Double?

    private func updateBrowserPlayback(at now: Double) {
        let position = browserClock.position
        if browserVideoPosition != position {
            browserVideoPosition = position
            if let latest = lines.last(where: {
                $0.sessionID == sessionID && $0.japanese != nil &&
                BrowserPlaybackClock.isDue($0.mediaStart, at: position)
            })?.japanese, subtitle != latest { subtitle = latest }
        }
        voice.setVideoPosition(browserClock.playingPosition(at: now), ended: browserEnded,
                               paused: browserClock.paused)
    }
    private var browserWatchdog = BrowserInputWatchdog(now: ProcessInfo.processInfo.systemUptime)

    @Published var partial = ""
    @Published var subtitle = "日本語字幕はここに表示されます"
    @Published var lines: [TranscriptLine] = [] { didSet { historyDirty = true } }
    // Display only this capture session. `lines` remains the complete retained archive.
    @Published private(set) var displaySessionID: UUID?
    var timelineLines: [TranscriptLine] {
        guard let displaySessionID else { return [] }
        return lines.filter { $0.sessionID == displaySessionID }
    }
    private func beginTimelineSession() {
        displaySessionID = sessionID
        activeSpeechID = nil; subtitle = "日本語字幕はここに表示されます"
    }
    @Published var historyState = "履歴はこのMacに保存されます"
    @Published var targetName = ""
    @Published var activeSpeechID: UUID?
    private var historyDirty = false
    private var historyTicks = 0
    private let historyURL = HistoryStorage.current(in: FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask)[0])
    let studyArchive = StudyArchive(folder: FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("RTranslate/History/Studies", isDirectory: true))
    @Published var backend = UserDefaults.standard.string(forKey: "translationBackend") ?? "PLaMo" {
        didSet { UserDefaults.standard.set(backend, forKey: "translationBackend") }
    }
    @Published var translationConfig: TranslationSession.Configuration?
    @Published var audioLevel: Float = 0
    @Published var pendingCount = 0
    @Published var bufferingEnglish = false
    @Published var ocrEnabled = false
    @Published var slides: [SlideBlock] = []
    @Published var regionX = 0.0
    @Published var regionY = 0.12
    @Published var regionWidth = 1.0
    @Published var regionHeight = 0.76
    @Published var cropPreview: NSImage?
    @Published var cropStatus = "Safariを選び、プレビュー上をドラッグしてください"
    @Published var cropBusy = false
    private var livePreviewRequest: UUID?
    private let previewContext = CIContext()
    @Published var testText = "Do not grant access unless MFA is enabled. The recovery time objective is 24 hours."
    @Published var resourceStatus = ""
    @Published var measurementState = "計測ログOFF（保存しません）"
    private var measurementFile: FileHandle?
    let voice = VoiceQueue()
    let localWorker = LocalModelWorker()
    let listening = ListeningPreferences()
    private var assembler = ListeningAssembler()
    private var sessionID = UUID()
    private var capture: Capture?
    private var speech: SpeechEngine?
    private let apple = AppleTranslator()
    private let plamo = PlamoTranslator()
    private let ocr = SlideOCR()
    private let browserOCR = SlideOCR()
    private var browserSlideEpoch: String?
    private var browserSlideBusy = false
    private var browserSlideNeedsOCRReset = false
    private var browserSlideOCRError: String?
    private var browserSlideFailures = Set<String>()
    private var browserSlideHeading = ""
    private var browserSlideSpeech = ""
    private var gate = FinalRangeGate()
    private var generation = UUID()
    private var origin: Double?
    private var pending: [UUID] = []
    private var translateTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var timer: AnyCancellable?
    private var termination: AnyCancellable?
    private var frameBusy = false
    private var slideGeneration = UUID()
    private var slideTask: Task<Void, Never>?
    private var slideCache: [String: String] = [:]
    private var lastSound = ProcessInfo.processInfo.systemUptime
    init() {
        AppLifecycle.model = self
        updateObservation = updates.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        updates.check()
        voice.speechText = { [weak preferences = listening] text in preferences?.spoken(text) ?? text }
        voice.localSpeech = { [weak preferences = listening] text, speaker in
            guard let preferences else { return (text, []) }
            return preferences.voicevoxSpeech(text)
        }
        Task { [weak self] in await self?.listening.shared.refresh() }
        let worker = localWorker
        plamo.endpointProvider = { [weak worker] in worker?.endpoint }
        termination = NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification).sink { [weak self] _ in
            self?.assets.cancel(); self?.persistHistory(); self?.extensionServer?.stop(); self?.voice.voicevox.stop(); self?.localWorker.stop()
        }
        assets.onReady = { [weak self] in self?.loadPreparedAssets() }
        assets.prepare()
        voice.onBacklogLimit = { [weak self] in self?.stop(reason: "読み上げ待ちが120件を超えたため取得を停止。保存済みの訳は順に読み続けます。", finishVoice: true) }
        voice.onFailure = { [weak self] message in
            guard let self else { return }
            if self.pageReading { self.finishPage("ページの読み上げに失敗しました。\(message)") }
            else { self.stop(reason: "読み上げエラー：\(message)。未読は履歴に残しています。") }
        }
        do {
            try HistoryStorage.migrate(in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
        } catch {
            historyState = "旧履歴を移行できませんでした。元のファイルを保護するため自動保存を停止しました。"
            historyWritable = false
        }
        if FileManager.default.fileExists(atPath: historyURL.path) {
            do {
                let saved = try JSONDecoder().decode([TranscriptLine].self, from: Data(contentsOf: historyURL))
                lines = HistoryRetention.retained(saved)
                if let latest = lines.last(where: { $0.japanese != nil }) { subtitle = latest.japanese! }
                historyDirty = saved.count != lines.count || saved.contains(where: { $0.createdAt == nil })
                if historyWritable { historyState = "保存済みの履歴 \(lines.count)件 · 3か月保持" }
                persistHistory()
            } catch { historyState = "履歴を読み込めません。既存ファイルを保護するため自動保存を停止しました"; historyWritable = false }
        }
        voice.onState = { [weak self] id, state, time, manual in
            guard let self, let index = self.lines.firstIndex(where: { $0.id == id }) else { return }
            self.lines[index].note = (manual ? "再読：" : "") + state
            if time != nil { self.activeSpeechID = id }
            else if self.activeSpeechID == id { self.activeSpeechID = nil }
            if let time {
                if manual { self.lines[index].replayedAt = time }
                else if self.lines[index].speechAt == nil { self.lines[index].speechAt = time }
                if !manual, let start = self.lines[index].mediaStart, let position = self.browserVideoPosition {
                    self.writeMeasurement("video_speech_started", ["mediaStart": start, "videoPosition": position,
                                                                  "lateBy": position - start])
                }
                self.logLine(manual ? "replay_started" : "speech_started", self.lines[index])
            }
        }
        timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            guard let self else { return }
            if self.running {
                for unit in self.assembler.poll(at: ProcessInfo.processInfo.systemUptime, partial: self.partial) { self.addUnit(unit) }
                self.bufferingEnglish = self.assembler.snapshot != nil
            }
            self.historyTicks += 1
            if self.historyTicks % 30 == 0 { self.listening.shared.refreshPersonal() }
            if self.historyTicks % 3600 == 0 { self.pruneHistory() }
            if self.historyTicks % 3 == 0 { self.persistHistory() }
            self.writeMeasurement("checkpoint", ["running": self.running, "busy": self.busy, "lines": self.lines.count, "translationQueue": self.pendingCount, "speechQueue": self.voice.waiting, "speechPrepared": self.voice.preparedCount, "voicevoxCPUThreads": self.voice.voicevox.cpuThreads, "speechPreparedBytes": self.voice.preparedBytes, "speechLag": self.voice.lag, "speechPaused": self.voice.pausedForLag, "thermal": ProcessInfo.processInfo.thermalState.rawValue, "audioRMS": self.audioLevel, "status": self.status, "backend": self.backend, "voiceEnabled": self.voice.enabled, "ocrEnabled": self.ocrEnabled])
            if self.pageReading && !self.voice.enabled { self.finishPage("読み上げを停止しました。") }
            if self.browserLookahead && self.running { self.updateBrowserPlayback(at: ProcessInfo.processInfo.systemUptime) }
            self.voice.updateLag()
            if self.browserInputFinished && self.translateTask == nil && !self.voice.reading && self.voice.waiting == 0 {
                let reason = self.pending.isEmpty ? "動画の翻訳が終了しました" : self.status
                self.stop(reason: reason)
                self.browserFinished = true
            }
            if self.running, self.browserAudio != nil, !self.browserInputEnding, self.browserWatchdog.timedOut(at: ProcessInfo.processInfo.systemUptime, lookahead: self.browserLookahead, bufferedAhead: self.inputLead ?? 0) {
                self.stop(reason: "タブからの音声転送が止まったため停止しました")
            }
            let thermal = ProcessInfo.processInfo.thermalState.rawValue
            self.resourceStatus = "翻訳待ち \(self.pendingCount)件 · 熱状態 \(thermal)（0=通常）"
            if self.running && self.browserEnded {
                if !self.status.hasPrefix("翻訳停止：") { self.status = "動画終了・残りの翻訳を処理中" }
            } else if self.running, self.browserAudio != nil, self.browserWatchdog.paused {
                self.status = "動画の再生を待っています"
            } else if self.running && ProcessInfo.processInfo.systemUptime - self.lastSound > 15 {
                self.status = "取得中・15秒以上音声未検出：一時停止／対象／権限を確認"
            }
        }
        extensionServer = ExtensionBridgeServer { [weak self] request in
            guard let self else { return ["ok": false, "error": "アプリが終了しました"] }
            return await self.extensionRequest(request)
        }
        do { try extensionServer?.start() }
        catch { status = "拡張との接続準備：\(error.localizedDescription)" }
    }
    private var historyWritable = true
    private func pruneHistory() {
        let retained = HistoryRetention.retained(lines)
        if retained.count != lines.count || lines.contains(where: { $0.createdAt == nil }) {
            lines = retained
            subtitle = lines.last(where: { $0.japanese != nil })?.japanese ?? "日本語字幕はここに表示されます"
        }
    }
    func persistHistory() {
        guard historyDirty, historyWritable else { studyArchive.flush(); return }
        do {
            var stored = lines
            if let buffered = assembler.snapshot {
                var line = makeLine(buffered)
                line.note = "確定英文をまとめ中に保存。再開後に未翻訳を再試行できます。"
                stored.append(line)
                studyArchive.record(line)
            }
            let data = try JSONEncoder().encode(stored)
            try FileManager.default.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: historyURL, options: .atomic)
            historyDirty = false; historyState = "このMacに保存済み · \(lines.count)件"
        } catch { historyState = "履歴の保存に失敗しました。履歴を書き出してください：\(error.localizedDescription)" }
        studyArchive.flush()
    }
    func importHistory() {
        guard !running, !busy, pendingCount == 0 else { return }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        panel.message = "以前に書き出した文字履歴を追加します。現在の履歴は残ります。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let incoming = HistoryRetention.retained(try JSONDecoder().decode([TranscriptLine].self, from: Data(contentsOf: url)))
            pruneHistory()
            var ids = Set(lines.map(\.id))
            let additions = incoming.filter { ids.insert($0.id).inserted }
            guard lines.count + additions.count <= HistoryRetention.maximumLines else { status = "50,000区間の上限を超えるため読み込みませんでした"; return }
            lines.append(contentsOf: additions)
            if let last = lines.last(where: { $0.japanese != nil }) { subtitle = last.japanese! }
            persistHistory(); status = "履歴を\(additions.count)件追加しました"
        } catch { status = "履歴を読み込めませんでした：\(error.localizedDescription)" }
    }
    func refresh() async {
        guard !busy, !running else { return }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            windows = content.windows.filter { $0.owningApplication?.bundleIdentifier == "com.apple.Safari" && $0.frame.width > 100 }
            if !windows.contains(where: { $0.windowID == selected }) { selected = windows.first?.windowID ?? 0 }
            status = windows.isEmpty ? "Safariの表示中ウィンドウがありません" : "Safari対象を選び、翻訳開始してください"
        } catch { status = "画面収録権限を確認：\(error.localizedDescription)" }
    }
    func chooseSystemTarget() {
        guard !running, !busy else { return }
        sharingPicker.onSelection = { [weak self] filter in
            guard let self, !self.running, !self.busy else { return }
            guard filter.includedWindows.count == 1, let window = filter.includedWindows.first,
                  window.owningApplication?.bundleIdentifier == "com.apple.Safari" else {
                self.selectedFilter = nil; self.systemTargetSelected = false
                self.status = "Safariのウィンドウを1つ選択してください"; return
            }
            self.selectedFilter = filter; self.systemTargetSelected = true
            self.cropPreview = nil
            self.targetName = window.title ?? "Safari"
            self.status = "対象：\(window.title ?? "Safari")。翻訳開始まで取得しません"
        }
        sharingPicker.onCancel = { [weak self] in self?.status = "対象選択をキャンセルしました" }
        sharingPicker.onError = { [weak self] message in self?.status = "対象選択：\(message)" }
        sharingPicker.present()
    }
    func prepareTranslation() { translationConfig = .init(source: .init(identifier: "en"), target: .init(identifier: "ja")) }
    func translationPrepared(_ session: TranslationSession) async {
        do { try await session.prepareTranslation(); status = "Apple英日翻訳の準備完了" }
        catch { status = "翻訳準備：\(error.localizedDescription)" }
        translationConfig = nil
    }
    func start() {
        guard !pageReading else { status = "ページの読み上げを停止してから開始してください。"; return }
        guard !cropBusy else { status = "プレビュー取得の完了をお待ちください"; return }
        guard !running, !busy else { return }
        guard backend != "PLaMo" || localWorker.ready else { status = "設定でPLaMoモデルの準備を完了してください"; return }
        guard voice.engine != "VOICEVOX" || voice.voicevox.ready else { status = "設定でVOICEVOXの準備を完了してください"; return }
        let filter: SCContentFilter
        if let selectedFilter { filter = selectedFilter }
        else if let window = windows.first(where: { $0.windowID == selected }) { filter = SCContentFilter(desktopIndependentWindow: window) }
        else { return }
        voice.enabled = true
        browserSession = nil; browserHistoryID = nil; browserPageURL = nil; browserLookahead = false; browserMediaStart = nil
        busy = true; generation = UUID(); let token = generation
        gate = FinalRangeGate(); assembler = ListeningAssembler(); sessionID = UUID(); beginTimelineSession(); bufferingEnglish = false
        origin = nil; partial = ""; slides = []; slideGeneration = UUID()
        startTask = Task { [self] in
            let engine = SpeechEngine(); speech = engine
            do {
                status = "英語認識モデルを準備中（初回はダウンロードあり）"
                engine.onResult = { [weak self] result in
                    guard let self, self.generation == token else { return }; self.recognized(result)
                }
                engine.onError = { [weak self] message in self?.fail(message, token: token) }
                let bridge = try await engine.prepare(terms: listening.recognitionTerms)
                guard generation == token, !Task.isCancelled else { await engine.stop(); return }
                bridge.onOrigin = { [weak self] time in Task { @MainActor in
                    if self?.generation == token { self?.origin = time }
                } }
                bridge.onLevel = { [weak self] level in Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.audioLevel = level
                    if level > 0.002 { self.lastSound = ProcessInfo.processInfo.systemUptime; self.status = "取得中：Safari（タブ単位の音声分離は未保証）" }
                } }
                bridge.onError = { [weak self] message in Task { @MainActor in self?.fail(message, token: token) } }
                let capture = Capture(bridge: bridge); self.capture = capture
                capture.onError = { [weak self] message in Task { @MainActor in self?.fail(message, token: token) } }
                capture.onFrame = { [weak self] pixel in Task { @MainActor in
                    guard let self, self.generation == token else { return }; self.processFrame(pixel)
                } }
                status = "画面・システム音声収録の許可を確認中"
                try await capture.start(filter: filter)
                guard generation == token, !Task.isCancelled else { await capture.stop(); await engine.stop(); return }
                running = true; busy = false; lastSound = ProcessInfo.processInfo.systemUptime
                writeMeasurement("capture_started", ["backend": backend])
                status = "取得中：Safari（タブ単位の音声分離は未保証）"
            } catch {
                await engine.stop()
                if generation == token {
                    writeMeasurement("capture_start_failed", ["message": error.localizedDescription])
                    await capture?.stop(); capture = nil; speech = nil; busy = false; status = error.localizedDescription
                }
            }
        }
    }
    func stop(reason: String = "操作による停止", finishVoice: Bool = false) {
        if pageReading { finishPage("読み上げを停止しました。"); return }
        guard !busy || startTask != nil else { return }
        if !running && !busy && capture == nil && speech == nil && startTask == nil && translateTask == nil && slideTask == nil {
            if !finishVoice { voice.enabled = false }
            return // Preserve the first stop reason when late PCM/stop requests arrive.
        }
        lastStopReason = reason
        status = reason == "操作による停止" ? "停止しました（未確定の英語は保存しません）" : reason
        for unit in assembler.flush(reason: "停止時の確定英文") { addUnit(unit, enqueue: false) }
        bufferingEnglish = false
        studyArchive.flush()
        writeMeasurement("capture_stopping", ["reason": reason])
        generation = UUID(); slideGeneration = UUID(); browserSlideEpoch = nil; slides = []
        livePreviewRequest = nil; cropBusy = false
        sharingPicker.deactivate(); selectedFilter = nil; systemTargetSelected = false; selected = 0
        startTask?.cancel(); startTask = nil
        translateTask?.cancel(); translateTask = nil; slideTask?.cancel(); slideTask = nil
        apple.cancel(); if !finishVoice { voice.enabled = false }
        activeSpeechID = nil
        browserLookahead = false; browserMediaStart = nil; browserVideoPosition = nil; browserClock = BrowserPlaybackClock()
        browserEndTask?.cancel(); browserEndTask = nil
        browserEnded = false; browserInputEnding = false; browserInputFinished = false
        voice.setVideoPosition(nil)
        for id in pending {
            if let i = lines.firstIndex(where: { $0.id == id }), lines[i].japanese == nil { lines[i].note = "停止：未翻訳・履歴に保存" }
        }
        pending = []; pendingCount = 0; partial = ""; audioLevel = 0
        let oldCapture = capture, oldSpeech = speech
        capture = nil; speech = nil; browserAudio = nil; running = false; busy = true
        if let activity = browserActivity {
            ProcessInfo.processInfo.endActivity(activity)
            browserActivity = nil
        }
        Task {
            await oldCapture?.stop(); await oldSpeech?.stop(); await ocr.reset()
            busy = false
            status = reason == "操作による停止" ? "停止しました（未確定の英語は保存しません）" : reason
            writeMeasurement("capture_stopped", ["reason": reason])
        }
    }
    func shutdownGracefully() async {
        voice.enabled = false
        stop(reason: "更新・終了のため停止しました")
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while busy && ProcessInfo.processInfo.systemUptime < deadline { try? await Task.sleep(for: .milliseconds(100)) }
        try? await assets.stopForRemoval()
        voice.halt(); voice.voicevox.stop(); localWorker.stop()
        persistHistory(); stopMeasurement(); extensionServer?.stop()
    }
    private func fail(_ message: String, token: UUID) {
        guard generation == token else { return }
        writeMeasurement("pipeline_error", ["message": message])
        stop(reason: "エラー：\(message)")
    }
    private func recognized(_ result: RecognizedSpeech) {
        guard result.isFinal else { partial = result.text; return }
        guard gate.accept(start: result.start, duration: result.duration) else { return }
        partial = ""
        let end = origin.map { $0 + result.start + result.duration }
        let now = ProcessInfo.processInfo.systemUptime
        writeMeasurement("english_fragment", ["english": result.text, "audioEnd": end ?? now, "recognizedAt": now])
        let mediaStart = browserMediaStart.map { $0 + result.start }
        let mediaEnd = mediaStart.map { $0 + result.duration }
        for unit in assembler.append(result.text, audioEnd: end, mediaStart: mediaStart, mediaEnd: mediaEnd, at: now) {
            addUnit(unit)
        }
        bufferingEnglish = assembler.snapshot != nil; historyDirty = true
    }
    private func makeLine(_ unit: ListeningUnit) -> TranscriptLine {
        var line = TranscriptLine(id: unit.id, english: unit.english, audioEnd: unit.audioEnd, finalAt: ProcessInfo.processInfo.systemUptime)
        line.mediaStart = unit.mediaStart; line.mediaEnd = unit.mediaEnd
        line.recognizedAt = unit.recognizedAt; line.segmentationReason = unit.reason; line.sessionID = sessionID
        line.studyVideo = studyArchive.video(for: sessionID)
        let recent = lines.suffix(2).filter { $0.sessionID == sessionID }.map(\.english).joined(separator: " ")
        let corrected = ListeningText.correctSecurityTerms(unit.english, context: String(recent.suffix(600)))
        var input = ListeningText.english(corrected, smooth: listening.smooth, corrections: [])
        if listening.smooth {
            input = SpeechRepetition.removeEnglishEchoes(input)
            if let previous = lines.suffix(8).last(where: { $0.sessionID == sessionID && $0.skipTranslation != true }),
               let start = unit.mediaStart, let end = previous.mediaEnd, (-0.5...2.5).contains(start - end) {
                input = SpeechRepetition.removeBoundaryEcho(input, after: previous.translationInput ?? previous.english)
            }
            if input.isEmpty && !corrected.isEmpty { line.note = "重複または相づちのため読み上げ省略（原文は保存）" }
        }
        line.translationInput = input
        line.skipTranslation = input.isEmpty
        return line
    }
    private func addUnit(_ unit: ListeningUnit, enqueue: Bool = true) {
        var line = makeLine(unit)
        if line.skipTranslation == true && line.note == "翻訳待ち" { line.note = "相づち・フィラーのみのため読み上げ省略（原文は保存）" }
        else if !enqueue { line.note = "停止：未翻訳・原文を保存" }
        lines.append(line)
        studyArchive.record(line)
        if enqueue && line.skipTranslation != true { pending.append(line.id) }
        pendingCount = pending.count
        logLine("english_final", line)
        if enqueue && (pending.count > 80 || lines.count >= HistoryRetention.maximumLines) {
            stop(reason: "処理待ち／履歴上限に達したため停止。履歴を書き出してください。"); return
        }
        if enqueue { pump() }
    }
    func translateTest() {
        guard !pageReading, !running, !busy else { return }
        sessionID = UUID(); beginTimelineSession()
        var test = ListeningAssembler()
        for unit in test.append(testText, audioEnd: nil, at: ProcessInfo.processInfo.systemUptime) { addUnit(unit) }
        for unit in test.flush(reason: "英文テスト") { addUnit(unit) }
    }
    func retryUntranslated() {
        guard !pageReading, translateTask == nil else { return }
        pending = lines.filter { $0.japanese == nil && $0.skipTranslation != true }.map(\.id)
        pendingCount = pending.count; pump()
    }
    private func pump() {
        guard translateTask == nil else { return }
        let token = generation
        translateTask = Task {
            while !pending.isEmpty, !Task.isCancelled, generation == token {
                let id = pending[0]
                guard let index = lines.firstIndex(where: { $0.id == id }) else { pending.removeFirst(); continue }
                let translator: TextTranslator = backend == "Apple" ? apple : plamo
                let recent = lines.prefix(index).filter { $0.sessionID == lines[index].sessionID }.suffix(2)
                let context = "Cybersecurity webinar. " + String(recent.map { $0.translationInput ?? $0.english }.joined(separator: " ").suffix(1200))
                let input = lines[index].translationInput ?? ListeningText.english(ListeningText.correctSecurityTerms(lines[index].english), smooth: listening.smooth, corrections: [])
                plamo.glossary = listening.activeTerms(for: input + " " + context)
                do {
                    let rawJapanese = try await translator.translate(input, context: context)
                    guard generation == token, !Task.isCancelled else { return }
                    let cleaned = ListeningText.japanese(rawJapanese, smooth: listening.smooth)
                    let polished = listening.smooth ? SpeechRepetition.removeJapaneseEchoes(cleaned) : cleaned
                    let japanese = polished.isEmpty ? rawJapanese : polished
                    lines[index].originalJapanese = rawJapanese == japanese ? nil : rawJapanese
                    lines[index].japanese = japanese; lines[index].translatedAt = ProcessInfo.processInfo.systemUptime
                    lines[index].note = "翻訳完了"
                    let mediaStart = browserLookahead && lines[index].sessionID == sessionID ? lines[index].mediaStart : nil
                    if BrowserPlaybackClock.isDue(mediaStart, at: browserVideoPosition) { subtitle = japanese }
                    studyArchive.record(lines[index])
                    logLine("japanese", lines[index])
                    pending.removeFirst(); pendingCount = pending.count
                    let passages = browserAudio != nil ? CaptionPages.split(japanese) : [japanese]
                    if !passages.isEmpty { voice.enqueue(id: id, passages: passages, mediaStart: mediaStart) }
                } catch {
                    guard generation == token, !Task.isCancelled else { return }
                    lines[index].note = "翻訳失敗：\(error.localizedDescription)"
                    status = "翻訳停止：準備後「未翻訳を再試行」。取得は継続中なら英語を履歴に保存します。"
                    break
                }
            }
            if generation == token { translateTask = nil }
        }
    }
    func resetSlides() { slideGeneration = UUID(); slides = []; slideTask?.cancel(); Task { await ocr.reset() } }
    func captureCropPreview() {
        guard !cropBusy, !busy else { return }
        guard let filter = selectedFilter else {
            cropStatus = "先にSafariの対象ウィンドウを選択してください"; return
        }
        cropBusy = true; cropStatus = "対象ウィンドウの静止画を取得中…"
        if running {
            let request = UUID(); livePreviewRequest = request
            Task {
                try? await Task.sleep(for: .seconds(6))
                guard livePreviewRequest == request else { return }
                livePreviewRequest = nil; cropBusy = false
                cropStatus = "映像が届きませんでした。Safariの表示を確認して再試行してください。"
            }
            return
        }
        Task {
            defer { cropBusy = false }
            do {
                let image = try await CropFrameCapture().image(filter: filter)
                showCropPreview(image)
            } catch { cropStatus = "プレビュー取得：\(error.localizedDescription)" }
        }
    }
    private func showCropPreview(_ image: CGImage) {
        cropPreview = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        cropStatus = "スライド部分をドラッグして囲んでください。静止画は保存しません。"
    }
    func applyCrop(_ rect: CGRect) {
        guard rect.width >= 0.01, rect.height >= 0.01 else { return }
        regionX = rect.minX; regionY = 1 - rect.maxY; regionWidth = rect.width; regionHeight = rect.height
        resetSlides(); cropStatus = "選択範囲を反映しました（青枠内だけをOCRします）"
    }
    private func processFrame(_ pixel: CVPixelBuffer) {
        if livePreviewRequest != nil {
            let input = CIImage(cvPixelBuffer: pixel)
            if let image = previewContext.createCGImage(input, from: input.extent) {
                livePreviewRequest = nil; cropBusy = false; showCropPreview(image)
            }
        }
        guard running, ocrEnabled, !frameBusy else { return }
        frameBusy = true
        let token = generation
        let region = CGRect(x: regionX, y: regionY, width: min(regionWidth, 1 - regionX), height: min(regionHeight, 1 - regionY))
        Task {
            defer { frameBusy = false }
            do {
                guard let event = try await ocr.detect(pixel, region: region), generation == token, ocrEnabled else { return }
                applySlideEvent(event)
            } catch { status = "スライド認識：\(error.localizedDescription)" }
        }
    }
    private func applySlideEvent(_ event: SlideEvent) {
        slideGeneration = UUID()
        let version = slideGeneration
        slideTask?.cancel()
        slideTask = nil
        guard case let .ready(blocks) = event else { slides = []; return }
        slides = blocks
        let token = generation
        slideTask = Task {
            let translator: TextTranslator = backend == "Apple" ? apple : plamo
            for block in blocks {
                while pendingCount > 0, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                guard !Task.isCancelled, generation == token, slideGeneration == version,
                      ocrEnabled else { return }
                let key = backend + ":" + block.english
                do {
                    let translated: String
                    if let cached = slideCache[key] { translated = cached }
                    else {
                        plamo.glossary = listening.activeTerms(for: block.english)
                        translated = try await translator.translate(block.english, context: "Presentation slide")
                    }
                    guard !Task.isCancelled, slideGeneration == version else { return }
                    if slideCache.count > 1000 { slideCache.removeAll() }
                    slideCache[key] = translated
                    if let index = slides.firstIndex(where: { $0.id == block.id }) { slides[index].japanese = translated }
                } catch {
                    if !Task.isCancelled && slideGeneration == version {
                        status = "スライド翻訳失敗：\(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private func resetBrowserSlideTranslation() {
        slideGeneration = UUID()
        slideTask?.cancel()
        slideTask = nil
        slides = []
        browserSlideFailures.removeAll()
        browserSlideHeading = ""
        browserSlideSpeech = ""
        browserSlideNeedsOCRReset = true
        browserSlideOCRError = nil
    }

    private func updateBrowserSlide(_ blocks: [SlideBlock], at position: Double?) {
        let heading = blocks.filter { $0.bounds.midY > 0.65 }.max { $0.lineHeight < $1.lineHeight }?.english ?? ""
        if heading != browserSlideHeading { browserSlideFailures.removeAll() }
        browserSlideHeading = heading
        browserSlideSpeech = ""
        if let position {
            let relevant = lines.reversed().lazy.filter { [sessionID] line in
                guard line.sessionID == sessionID, let time = line.mediaStart else { return false }
                return time <= position + 10 && (line.mediaEnd ?? time) >= position - 8
            }.prefix(3).reversed()
            browserSlideSpeech = relevant.map { $0.translationInput ?? $0.english }.joined(separator: " ")
        }
        slides = blocks.map { block in
            var updated = block
            updated.japanese = slideCache[browserSlideCacheKey(block.english)]
            return updated
        }
        browserSlideFailures.formIntersection(blocks.map(\.english))
        guard slideTask == nil else { return }

        let version = slideGeneration
        slideTask = Task {
            defer { if slideGeneration == version { slideTask = nil } }
            let translator: TextTranslator = backend == "Apple" ? apple : plamo

            // Keep one slide translation in flight. Audio lookahead may keep its
            // queue nonempty for minutes, and OCR can change nearby small text
            // while the heading is still being translated.
            while !Task.isCancelled, slideGeneration == version,
                  let block = slides.filter({
                      $0.japanese == nil && !browserSlideFailures.contains($0.english)
                  }).max(by: { $0.lineHeight < $1.lineHeight }) {
                let key = browserSlideCacheKey(block.english)
                do {
                    let isBullet = block.english.hasPrefix("・ ")
                    let source = isBullet ? String(block.english.dropFirst(2)) : block.english
                    let adjacent = block.container.map { box in
                        slides.filter { $0.container == box && $0.english != block.english }.prefix(3).map(\.english)
                    } ?? []
                    let context = SlideTranslationText.context(heading: browserSlideHeading == source ? "" : browserSlideHeading,
                        adjacent: adjacent, speech: browserSlideSpeech)
                    let preferred = SlideTranslationText.terminology.filter {
                        let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: $0.source) + #"(?![\p{L}\p{N}])"#
                        return source.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
                    }
                    plamo.glossary = Array((preferred + listening.activeTerms(for: source)).prefix(16))
                    let raw = try await translator.translate(source, context: context)
                    let translated = isBullet ? "・" + raw.replacingOccurrences(
                        of: #"^\s*[・•&＆]\s*"#, with: "", options: .regularExpression
                    ) : raw
                    guard !Task.isCancelled, slideGeneration == version else { return }
                    if slideCache.count > 1000 { slideCache.removeAll() }
                    slideCache[key] = translated
                    guard key == browserSlideCacheKey(block.english) else { continue }
                    for index in slides.indices where slides[index].english == block.english {
                        slides[index].japanese = translated
                    }
                } catch {
                    guard !Task.isCancelled, slideGeneration == version else { return }
                    if key == browserSlideCacheKey(block.english) { browserSlideFailures.insert(block.english) }
                }
            }
        }
    }

    private func browserSlideCacheKey(_ text: String) -> String {
        backend + ":slide:" + sessionID.uuidString + ":" + browserSlideHeading + "\n" + text
    }

    private func browserSlide(_ request: [String: Any]) throws -> [String: Any] {
        guard running, browserAudio != nil,
              let epoch = request["epoch"] as? String, UUID(uuidString: epoch) != nil,
              let encoded = request["jpeg"] as? String, encoded.count <= 44_000,
              let jpeg = Data(base64Encoded: encoded) else { throw AppError.message("スライド画像を確認できません") }
        if browserSlideEpoch != epoch {
            browserSlideEpoch = epoch
            resetBrowserSlideTranslation()
        }
        if !browserSlideBusy {
            browserSlideBusy = true
            let token = generation
            let rawPosition = request["mediaTime"] as? Double
            let position = rawPosition.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? browserVideoPosition
            let reset = browserSlideNeedsOCRReset
            browserSlideNeedsOCRReset = false
            // Vision can take several seconds to load. Return the latest
            // translation immediately while it processes one image at a time.
            Task {
                defer { browserSlideBusy = false }
                if reset { await browserOCR.reset() }
                do {
                    let event = try await browserOCR.detect(jpeg: jpeg)
                    guard generation == token, browserSlideEpoch == epoch else { return }
                    browserSlideOCRError = nil
                    if case let .ready(blocks)? = event { updateBrowserSlide(blocks, at: position) }
                } catch {
                    guard generation == token, browserSlideEpoch == epoch else { return }
                    browserSlideOCRError = "スライドの文字を認識できませんでした。"
                }
            }
        }
        let blocks: [[String: Any]] = slides.compactMap { block in
            guard let text = block.japanese,
                  text.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(block.english) != .orderedSame
            else { return nil }
            var result: [String: Any] = ["id": block.id, "text": text, "x": block.bounds.minX,
                "y": 1 - block.bounds.maxY, "width": block.bounds.width, "height": block.bounds.height,
                "lineHeight": block.lineHeight]
            if let box = block.container {
                result["box"] = ["left": box.minX, "top": 1 - box.maxY, "right": box.maxX, "bottom": 1 - box.minY]
            }
            // OCR positions also define a safety stop when no border is visible
            // between text columns. Include original text still awaiting translation.
            let nearby = slides.lazy.filter {
                $0.bounds.minX >= block.bounds.maxX + 0.006 &&
                    min($0.bounds.maxY, block.bounds.maxY) > max($0.bounds.minY, block.bounds.minY)
            }.map { $0.bounds.minX }
            if let next = nearby.min() { result["nextColumn"] = next }
            return result
        }
        let slideMessage: String
        if !blocks.isEmpty { slideMessage = "スライド翻訳を表示中" }
        else if slides.isEmpty { slideMessage = browserSlideOCRError ?? "スライドの文字を確認中…" }
        else if slides.allSatisfy({ $0.japanese != nil }) { slideMessage = "スライドは原文のまま表示しています。" }
        else if slides.allSatisfy({ browserSlideFailures.contains($0.english) }) {
            slideMessage = "スライドを翻訳できませんでした。モデルの状態を確認してください。"
        } else { slideMessage = "スライドを翻訳中…" }
        return ["ok": true, "blocks": blocks, "slideMessage": slideMessage]
    }
    func readAgain(_ line: TranscriptLine) {
        guard !pageReading, let text = line.japanese else { return }
        voice.enabled = true; voice.enqueue(id: line.id, text: text, manual: true)
    }
    func jumpLatest() {
        guard !pageReading else { return }
        voice.halt(mark: "最新へ移動：未読・履歴に保存")
        if let line = lines.last(where: { $0.japanese != nil }) { readAgain(line) }
    }
    func chooseMeasurementFile() {
        guard measurementFile == nil else { return }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "webinar-measurement.jsonl"
        panel.message = "英語・日本語字幕、処理時刻、待ち件数をローカル保存します。音声と映像は保存しません。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard FileManager.default.createFile(atPath: url.path, contents: Data()) else { throw AppError.message("計測ファイルを作成できません") }
            measurementFile = try FileHandle(forWritingTo: url)
            measurementState = "計測ログ保存中：" + url.lastPathComponent
            writeMeasurement("measurement_started", ["backend": backend, "includesTranscripts": true])
        } catch { measurementState = "計測保存エラー：\(error.localizedDescription)" }
    }
    func stopMeasurement() {
        writeMeasurement("measurement_stopped", [:])
        try? measurementFile?.close(); measurementFile = nil
        measurementState = "計測ログOFF（保存を終了）"
    }
    private func logLine(_ event: String, _ line: TranscriptLine) {
        guard measurementFile != nil,
              let data = try? JSONEncoder().encode(line),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        writeMeasurement(event, object)
    }
    private func writeMeasurement(_ event: String, _ fields: [String: Any]) {
        guard let file = measurementFile else { return }
        var record = fields
        record["event"] = event; record["uptime"] = ProcessInfo.processInfo.systemUptime
        do {
            var data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
            data.append(10); try file.write(contentsOf: data)
        } catch {
            try? file.close(); measurementFile = nil
            measurementState = "計測保存エラー：\(error.localizedDescription)"
        }
    }
    func export() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel(); panel.nameFieldStringValue = "webinar-history.json"; panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(lines).write(to: url, options: .atomic)
            status = "履歴と時刻を書き出しました（音声・映像は保存しません）"
        } catch { status = error.localizedDescription }
    }
    var voiceManagementLocked: Bool {
        running || busy || pageReading || pendingCount > 0 || voice.reading
    }

    func changeVoicevoxThreads(_ threads: Int) async {
        guard !voiceManagementLocked, assets.ready, voice.waiting == 0, voice.voicevox.cpuThreads != threads else { return }
        busy = true
        defer { busy = false }
        voice.halt()
        await voice.voicevox.changeThreads(threads)
    }

    private func loadPreparedAssets() {
        if let root = BundledModels.resolve("voicevox", marker: "models/vvms", savedKey: "voicevoxRoot", overrideKey: "voicevoxExternalModel") { voice.voicevox.load(root: root) }
        if let root = BundledModels.resolve("plamo-3-translate-0.8b-MLX-4bit", marker: "config.json", savedKey: "plamoModelRoot", overrideKey: "plamoExternalModel") { localWorker.load(model: root) }
    }
    private func removalTargets(_ selection: [String: Bool]) throws -> [URL] {
        guard selection.keys.allSatisfy({ ["models", "history", "app"].contains($0) }), selection.values.contains(true) else { throw AppError.message("削除する項目を選んでください。") }
        var urls: [URL] = []
        if selection["models"] == true { urls.append(AssetManager.root) }
        if selection["history"] == true { urls.append(historyURL.deletingLastPathComponent()) }
        if selection["app"] == true { urls.append(Bundle.main.bundleURL) }
        return urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
    func managementRequest(_ command: String, selection: [String: Bool] = [:], token: String? = nil) async -> [String: Any] {
        guard ["assetsStatus", "assetsPrepare", "uninstallReview", "uninstall"].contains(command) else { return ["ok": false, "error": "操作が不明です"] }
        var value: [String: Any] = ["command": command, "selection": selection, "managementOrigin": "app"]
        if let token { value["token"] = token }
        return await extensionRequest(value)
    }
    private func safariExtensionEnabled() async -> Bool? {
        await withCheckedContinuation { continuation in
            SFSafariExtensionManager.getStateOfSafariExtension(withIdentifier: "local.webinarnihongo.app.safari") { state, _ in continuation.resume(returning: state?.isEnabled) }
        }
    }
    private func finishPage(_ message: String) {
        pageTask?.cancel()
        pageTask = nil
        pageReading = false
        pageMessage = message
        voice.enabled = false
    }

    private func pageReply(_ session: UUID) -> [String: Any] {
        guard session == pageSession else { return ["ok": true, "reading": false] }
        return ["ok": true, "reading": pageReading, "message": pageMessage]
    }

    private func handlePageRequest(_ command: String, _ request: [String: Any]) throws -> [String: Any] {
        guard let raw = request["session"] as? String, let session = UUID(uuidString: raw) else {
            throw AppError.message("対象のページを確認してください。")
        }
        if command == "pageStatus" { return pageReply(session) }
        if command == "pageStop" {
            if session == pageSession, pageReading { finishPage("読み上げを停止しました。") }
            return pageReply(session)
        }
        guard !pageReading, !running, !busy, translateTask == nil, pending.isEmpty, !voice.reading else {
            throw AppError.message("翻訳と読み上げを停止してから開始してください。")
        }
        guard let text = request["text"] as? String, text.utf8.count <= 48_000,
              let mode = request["mode"] as? String, ["original", "translate"].contains(mode) else {
            throw AppError.message("読み上げる本文と読み方を確認してください。")
        }
        let translate = mode == "translate"
        let chunks = PageReading.chunks(text, separateLanguages: translate)
        guard !chunks.isEmpty else { throw AppError.message("読み上げる本文が見つかりません。") }
        guard !translate || localWorker.ready else { throw AppError.message("PLaMoを準備中です。設定のモデル管理をご確認ください。") }
        guard voice.engine != "VOICEVOX" || voice.voicevox.ready else { throw AppError.message("VOICEVOXを準備中です。設定のモデル管理をご確認ください。") }

        browserSession = nil // Ignore late video control messages during page reading.
        pageSession = session
        pageReading = true
        pageMessage = translate ? "本文を翻訳しています…" : "読み上げを準備しています…"
        voice.enabled = true
        let pageTranslator = PlamoTranslator()
        pageTranslator.endpointProvider = plamo.endpointProvider
        pageTask = Task { [weak self] in
            guard let self else { return }
            do {
                var context = ""
                for chunk in chunks {
                    while self.voice.waiting >= 4 { try await Task.sleep(for: .milliseconds(150)) }
                    try Task.checkCancellation()
                    let spoken: String
                    if translate && PageReading.needsEnglishTranslation(chunk) {
                        pageTranslator.glossary = self.listening.activeTerms(for: chunk + " " + context)
                        let japanese = try await pageTranslator.translate(chunk, context: context)
                        guard !PageReading.containsUntranslatedProse(japanese) else {
                            throw AppError.message("日本語に訳せなかった英文があるため停止しました。")
                        }
                        spoken = japanese
                    } else {
                        spoken = chunk
                    }
                    try Task.checkCancellation()
                    context = String(chunk.suffix(420))
                    for fragment in PageReading.chunks(spoken) {
                        while self.voice.waiting >= 4 { try await Task.sleep(for: .milliseconds(150)) }
                        try Task.checkCancellation()
                        self.voice.enqueue(id: UUID(), text: fragment)
                    }
                    self.pageMessage = "ページを読み上げています"
                }
                while self.voice.reading || self.voice.waiting > 0 { try await Task.sleep(for: .milliseconds(150)) }
                try Task.checkCancellation()
                self.finishPage("最後まで読み上げました。")
            } catch {
                if !Task.isCancelled { self.finishPage("読み上げを停止しました。\(error.localizedDescription)") }
            }
        }
        return pageReply(session)
    }

    private func extensionRequest(_ request: [String: Any]) async -> [String: Any] {
        do {
            guard let command = request["command"] as? String else { throw AppError.message("操作が不明です") }
            if request["client"] as? String == "safari-extension" { browserLastSeen = Date() }
            if ["pageStart", "pageStop", "pageStatus"].contains(command) { return try handlePageRequest(command, request) }
            if command == "playbackGet" { return ["ok": true, "settings": playbackSettings(), "voicevoxCPUThreads": voice.voicevox.cpuThreads] }
            if command == "playbackSave" {
                guard let values = request["settings"] as? [String: Any] else { throw AppError.message("設定を確認してください。") }
                let changesEngine = (values["backend"] as? String ?? backend) != backend || (values["speechEngine"] as? String ?? voice.engine) != voice.engine
                guard !changesEngine || (!pageReading && !running && !busy && pendingCount == 0) else { throw AppError.message("翻訳方式・音声方式を変える場合は翻訳を停止してください。") }
                applyBrowserSettings(values)
                return ["ok": true, "settings": playbackSettings()]
            }
            if command == "openSettings" {
                guard let raw = request["page"] as? String, let page = SettingsPage(rawValue: raw) else { throw AppError.message("設定項目を確認してください。") }
                settingsPage = page
                if page == .dictionary, let word = request["word"] as? String, word.count <= 64 {
                    dictionaryRequest = word
                }
                NotificationCenter.default.post(name: .rTranslateOpenSettings, object: nil)
                return ["ok": true]
            }
            if command == "assetsStatus" {
                let available = assets.ready && (backend != "PLaMo" || localWorker.ready) && (voice.engine != "VOICEVOX" || voice.voicevox.ready)
                let loading = localWorker.state.contains("読み込み中") || voice.voicevox.state.contains("読み込み中")
                return ["ok": true, "ready": available, "diskReady": assets.ready, "message": assets.ready ? (available ? "利用可能（このMacの共通モデル）" : loading ? "モデルを読み込み中…" : "設定のモデルから再確認して読み込んでください。") : assets.message]
            }
            if command == "assetsPrepare" {
                guard !pageReading, !running, !busy, pendingCount == 0, !voice.reading else { throw AppError.message("翻訳と読み上げを停止してから準備してください。") }
                assets.prepare(); return ["ok": true]
            }
            if command == "uninstallReview" || command == "uninstall" {
                guard !pageReading, !running, !busy else { throw AppError.message("準備・翻訳・読み上げの完了をお待ちください。") }
                guard let selection = request["selection"] as? [String: Bool] else { throw AppError.message("削除内容を確認してください。") }
                let enabled = await safariExtensionEnabled()
                if request["managementOrigin"] as? String == "app", selection["models"] == true || selection["app"] == true {
                    guard enabled == false, Date().timeIntervalSince(browserLastSeen) > 300 else {
                        throw AppError.message("Safari拡張が有効、最近利用中、または状態を確認できません。拡張をOFFにしてしばらく待つか、拡張の歯車から共有データへの影響を確認して操作してください。")
                    }
                }
                let urls = try removalTargets(selection)
                if command == "uninstallReview" {
                    let bytes = urls.reduce(Int64(0)) { total, url in
                        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
                        return total + (files?.allObjects as? [URL] ?? []).reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
                    }
                    let token = UUID().uuidString; uninstallSelection = selection; uninstallToken = token
                    return ["ok": true, "token": token, "message": "選択した項目（約\(bytes / 1_048_576) MB）をゴミ箱へ移します。共有モデルを削除すると他の拡張でも再取得が必要です。アプリ削除後はSafari設定で拡張が利用できなくなります。"]
                }
                guard selection == uninstallSelection, request["token"] as? String == uninstallToken else { throw AppError.message("削除内容をもう一度確認してください。") }
                uninstallToken = nil; uninstallSelection = nil
                try await assets.stopForRemoval(); localWorker.stop(); voice.voicevox.stop(); voice.halt()
                if selection["history"] == true, let domain = Bundle.main.bundleIdentifier,
                   let preferences = UserDefaults.standard.persistentDomain(forName: domain) {
                    let folder = historyURL.deletingLastPathComponent(); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let data = try PropertyListSerialization.data(fromPropertyList: preferences, format: .xml, options: 0)
                    try data.write(to: folder.appendingPathComponent("settings-backup.plist"), options: .atomic)
                }
                let finalTargets = try removalTargets(selection)
                let _: Void = try await withCheckedThrowingContinuation { continuation in
                    NSWorkspace.shared.recycle(finalTargets) { _, error in
                        if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: ()) }
                    }
                }
                if selection["history"] == true {
                    historyWritable = false; lines = []; historyDirty = false; studyArchive.reset()
                    voice.speed = SpeechPacing.defaultSpeed; voice.volume = 0.6; voice.speakerID = 2; voice.autoSpeed = true
                    if let domain = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: domain) }
                }
                if selection["app"] == true { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.terminate(nil) } }
                return ["ok": true, "message": "選択した項目をゴミ箱へ移しました。必要ならゴミ箱から戻せます。"]
            }
            if command == "preview" {
                guard !pageReading, !voice.reading else { throw AppError.message("読み上げ中です。読み上げをOFFにしてから試聴してください。") }
                applyBrowserSettings(request["settings"] as? [String: Any] ?? [:])
                if !voice.voicevox.ready, !voice.voicevox.state.contains("読み込み中"),
                   let root = BundledModels.resolve("voicevox", marker: "models/vvms", savedKey: "voicevoxRoot", overrideKey: "voicevoxExternalModel") { voice.voicevox.load(root: root) }
                let deadline = ProcessInfo.processInfo.systemUptime + 6
                while voice.engine == "VOICEVOX" && !voice.voicevox.ready {
                    guard ProcessInfo.processInfo.systemUptime < deadline else { throw AppError.message("日本語音声の準備中です。少し待って試聴してください。") }
                    try await Task.sleep(for: .milliseconds(100))
                }
                voice.preview(); return ["ok": true, "message": "試聴しています"]
            }
            if command == "timelineForPage" {
                guard let raw = request["url"] as? String, raw.count <= 8000,
                      let url = URL(string: raw), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else {
                    throw AppError.message("表示するページを確認してください。")
                }
                guard browserPageURL == pageIdentity(url), browserHistoryID == displaySessionID, browserHistoryID != nil else {
                    return ["ok": true, "rows": [], "cursor": 0, "historySession": "", "pending": false,
                            "emptyMessage": running && browserAudio == nil ? "Macアプリ単体の翻訳です。ブラウザ内に表示する場合は、停止してSafari拡張から翻訳を開始してください。" : "このページの翻訳はまだありません。Safari拡張の翻訳開始を押してください。"]
                }
                return timelineResponse(request)
            }
            if command == "start" {
                guard assets.ready else { throw AppError.message("設定 → モデル管理で準備状況を確認してください。" ) }
                guard !pageReading, !running, !busy else { throw AppError.message("翻訳と読み上げを停止してから開始してください。") }
                guard let key = request["session"] as? String, UUID(uuidString: key) != nil,
                      let raw = request["url"] as? String, raw.count <= 8000, let url = URL(string: raw),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw AppError.message("対象タブを確認してください") }
                sharingPicker.deactivate(); selectedFilter = nil; systemTargetSelected = false; selected = 0
                browserSlideEpoch = nil
                slideGeneration = UUID(); slideTask?.cancel(); slides = []
                browserSession = key; browserSequence = 0; lastStopReason = nil; browserFinished = false
                origin = nil; browserMediaStart = nil; browserVideoPosition = nil; browserClock = BrowserPlaybackClock()
                browserLookahead = request["lookahead"] as? Bool == true
                voice.setVideoPosition(nil)
                sessionID = UUID(); browserHistoryID = sessionID; browserPageURL = pageIdentity(url); beginTimelineSession()
                targetName = String((request["title"] as? String ?? url.host ?? "Safari").prefix(300))
                if let video = StudyVideo(page: url, slot: request["videoSlot"] as? Int ?? 0, title: targetName) {
                    studyArchive.begin(video, session: sessionID)
                }
                applyBrowserSettings(request["settings"] as? [String: Any] ?? [:])
                if browserLookahead && voice.engine != "VOICEVOX" {
                    browserLookahead = false; browserSession = nil
                    throw AppError.message("先読み同期にはローカル音声を選んでください。")
                }
                voice.enabled = true
                busy = true; generation = UUID(); let token = generation
                gate = FinalRangeGate(); assembler = browserLookahead ? ListeningAssembler(maximumWait: 10, preferredMaximumWords: 42) : ListeningAssembler(); pending = []; pendingCount = 0; partial = ""; bufferingEnglish = false
                if !localWorker.ready, !localWorker.state.contains("読み込み中"),
                   let root = BundledModels.resolve("plamo-3-translate-0.8b-MLX-4bit", marker: "config.json", savedKey: "plamoModelRoot", overrideKey: "plamoExternalModel") {
                    localWorker.load(model: root)
                }
                if !voice.voicevox.ready, !voice.voicevox.state.contains("読み込み中"),
                   let root = BundledModels.resolve("voicevox", marker: "models/vvms", savedKey: "voicevoxRoot", overrideKey: "voicevoxExternalModel") {
                    voice.voicevox.load(root: root)
                }
                status = "翻訳と日本語音声を準備中…"
                startTask = Task { [self] in
                    let engine = SpeechEngine(); speech = engine
                    do {
                        let deadline = ProcessInfo.processInfo.systemUptime + 120
                        while (backend == "PLaMo" && !localWorker.ready) || (voice.engine == "VOICEVOX" && !voice.voicevox.ready) {
                            try Task.checkCancellation()
                            guard ProcessInfo.processInfo.systemUptime < deadline else { throw AppError.message("モデルを準備できませんでした。Macアプリの設定を確認してください") }
                            try await Task.sleep(for: .milliseconds(250))
                        }
                        engine.onResult = { [weak self] result in
                            guard let self, self.generation == token else { return }; self.recognized(result)
                        }
                        engine.onError = { [weak self] message in self?.fail(message, token: token) }
                        let bridge = try await engine.prepare(terms: listening.recognitionTerms)
                        guard generation == token, !Task.isCancelled else { await engine.stop(); return }
                        bridge.onOrigin = { [weak self] time in Task { @MainActor in if self?.generation == token { self?.origin = time } } }
                        bridge.onError = { [weak self] message in Task { @MainActor in self?.fail(message, token: token) } }
                        bridge.onLevel = { [weak self] level in Task { @MainActor in
                            guard let self, self.generation == token else { return }; self.audioLevel = level
                            if level > 0.002 { self.lastSound = ProcessInfo.processInfo.systemUptime; self.status = "タブ音声を取得中" }
                        } }
                        browserAudio = bridge; browserWatchdog = BrowserInputWatchdog(now: ProcessInfo.processInfo.systemUptime)
                        browserActivity = ProcessInfo.processInfo.beginActivity(
                            options: .userInitiatedAllowingIdleSystemSleep, reason: "Safari translation audio capture")
                        running = true; busy = false; status = "タブ音声を待っています"
                    } catch {
                        await engine.stop()
                        if generation == token { browserAudio = nil; running = false; busy = false; status = error.localizedDescription }
                    }
                }
                return ["ok": true, "preparing": true, "voiceEnabled": true]
            }
            guard let key = request["session"] as? String, key == browserSession else {
                throw AppError.message("対象タブのセッションが終了しました。もう一度開始してください。")
            }
            switch command {
            case "stop": stop(); return ["ok": true, "running": false]
            case "status": return browserState()
            case "settings": applyBrowserSettings(request["settings"] as? [String: Any] ?? [:]); return ["ok": true]
            case "voice":
                if let enabled = request["enabled"] as? Bool { voice.enabled = enabled } else { voice.enabled.toggle() }
                return browserState()
            case "heartbeat":
                if browserFinished { return ["ok": true, "finished": true] }
                guard running, browserAudio != nil, let paused = request["paused"] as? Bool else { throw AppError.message("取得状態を確認してください") }
                let now = ProcessInfo.processInfo.systemUptime
                if browserLookahead {
                    guard let clock = request["clock"] as? [String: Any], let serial = clock["serial"] as? Int,
                          serial >= 0, let position = clock["position"] as? Double, position.isFinite, position >= 0 else {
                        throw AppError.message("動画の再生時刻を確認できません。")
                    }
                    guard browserClock.update(serial: serial, position: position, paused: paused, at: now) else { return ["ok": true] }
                }
                if request["ended"] as? Bool == true { browserEnded = true }
                if browserLookahead { updateBrowserPlayback(at: now) }
                else { voice.setVideoPosition(nil, ended: browserEnded, paused: paused) }
                browserWatchdog.heartbeat(paused: paused, at: now)
                if paused && !browserEnded { status = "動画の再生を待っています" }
                return ["ok": true]
            case "endInput":
                if browserInputEnding || browserFinished { return ["ok": true] }
                guard running, let engine = speech, browserAudio != nil,
                      request["nextSequence"] as? Int == browserSequence else {
                    throw AppError.message("動画の最後の音声を確認できませんでした。")
                }
                browserEnded = true; browserInputEnding = true
                if browserLookahead { updateBrowserPlayback(at: ProcessInfo.processInfo.systemUptime) }
                else { voice.setVideoPosition(nil, ended: true) }
                let token = generation
                browserEndTask = Task { [weak self] in
                    do {
                        try await engine.finishInput()
                        guard let self, !Task.isCancelled, self.generation == token else { return }
                        for unit in self.assembler.flush(reason: "動画終了") { self.addUnit(unit) }
                        self.bufferingEnglish = false
                        self.browserInputFinished = true
                    } catch {
                        guard !Task.isCancelled else { return }
                        self?.fail(error.localizedDescription, token: token)
                    }
                }
                return ["ok": true]
            case "slideFrame": return try browserSlide(request)
            case "slideStop":
                if let epoch = request["epoch"] as? String, browserSlideEpoch == epoch {
                    browserSlideEpoch = nil
                    resetBrowserSlideTranslation()
                }
                return ["ok": true]
            case "pcm":
                guard running, let browserAudio else {
                    throw AppError.message("音声取得は停止しています：\(lastStopReason ?? status)。翻訳を開始し直してください。")
                }
                guard let seq = request["sequence"] as? Int, seq >= 0 else { throw AppError.message("音声データの連番を読み取れません。ページを再読み込みして翻訳を開始し直してください。") }
                guard let encoded = request["pcm"] as? String, encoded.count <= 24000,
                      let data = Data(base64Encoded: encoded), data.count == 16000 else { throw AppError.message("音声データの形式・サイズが一致しません。アプリと拡張を同じ版に更新し、ページを再読み込みしてください。") }
                if seq < browserSequence { return ["ok": true] } // acknowledged retry, not duplicated input
                guard !browserInputEnding else { throw AppError.message("動画の音声入力は終了しました。") }
                guard seq == browserSequence else { stop(reason: "音声区間が欠けたため停止しました"); throw AppError.message("音声転送の順序が一致しません") }
                if seq == 0 {
                    if let position = request["mediaStart"] as? Double, position.isFinite, position >= 0 {
                        browserMediaStart = position
                    } else if browserLookahead {
                        throw AppError.message("先読み音声の開始位置を確認できません。")
                    }
                }
                browserSequence += 1; browserWatchdog.packet(at: ProcessInfo.processInfo.systemUptime)
                browserAudio.consumePCM16(data)
                return ["ok": true]
            case "timeline":
                var result = timelineResponse(request)
                if request["captions"] as? Bool == true {
                    result["captionSpeech"] = voice.spokenText ?? ""
                }
                return result
            default: throw AppError.message("未対応の操作です")
            }
        } catch { return ["ok": false, "error": error.localizedDescription] }
    }
    private func pageIdentity(_ url: URL) -> String {
        var value = URLComponents(url: url, resolvingAgainstBaseURL: false)
        value?.fragment = nil
        return value?.string ?? url.absoluteString
    }
    private func timelineResponse(_ request: [String: Any]) -> [String: Any] {
        let entries = timelineLines.filter { $0.japanese != nil }
        let current = displaySessionID?.uuidString ?? ""
        let cursor = request["historySession"] as? String == current ? min(entries.count, max(0, request["cursor"] as? Int ?? 0)) : 0
        let page = entries.dropFirst(cursor).prefix(40)
        var result = browserState()
        result["rows"] = page.map { line in
            var row: [String: Any] = ["id": line.id.uuidString, "japanese": line.japanese ?? "",
                                       "receivedAt": line.createdAt?.timeIntervalSince1970 ?? 0]
            if let time = line.mediaStart { row["mediaStart"] = time }
            if let time = line.mediaEnd { row["mediaEnd"] = time }
            if request["captions"] as? Bool == true, let japanese = line.japanese { row["captionPages"] = CaptionPages.split(japanese) }
            return row
        }
        result["cursor"] = cursor + page.count; result["historySession"] = current
        result["pending"] = pendingCount > 0 || bufferingEnglish
        result["speakingID"] = entries.first(where: { $0.id == activeSpeechID })?.id.uuidString ?? ""
        result["current"] = entries.first(where: { $0.id == activeSpeechID })?.japanese
            ?? entries.last(where: { !browserLookahead || BrowserPlaybackClock.isDue($0.mediaStart, at: browserVideoPosition) })?.japanese ?? ""
        result["emptyMessage"] = busy ? "音声認識と翻訳を準備しています…" : running ? (browserSequence == 0 ? "動画の音声を待っています…" : "音声を認識・翻訳しています…") : "この回の翻訳は停止しています。"
        return result
    }
    private func browserState() -> [String: Any] {
        var result: [String: Any] = ["ok": true, "lookahead": browserLookahead, "preparedSpeech": voice.preparedCount,
         "running": running && browserAudio != nil, "preparing": busy && browserSession != nil && startTask != nil,
         "voiceEnabled": voice.enabled, "effectiveSpeed": voice.reading ? voice.effectiveSpeed : voice.speed,
         "paused": browserWatchdog.paused && !browserEnded, "ending": browserEnded, "message": status]
        if browserLookahead {
            result["speechLag"] = voice.lag
            if let inputLead { result["inputLead"] = inputLead }
        }
        return result
    }
    private func playbackSettings() -> [String: Any] {
        ["volume": Int((voice.volume * 100).rounded()), "speed": voice.speed, "speaker": voice.speakerID, "autoSpeed": voice.autoSpeed, "backend": backend, "speechEngine": voice.engine, "smooth": listening.smooth]
    }
    private func applyBrowserSettings(_ values: [String: Any]) {
        if !pageReading && !running && !busy && pendingCount == 0 {
            if let selected = values["backend"] as? String, ["PLaMo", "Apple"].contains(selected) { backend = selected }
            if let selected = values["speechEngine"] as? String, ["VOICEVOX", "Apple"].contains(selected) { voice.engine = selected }
        }
        if let smooth = values["smooth"] as? Bool { listening.smooth = smooth }
        if let volume = values["volume"] as? Double, volume.isFinite { voice.volume = Float(min(100, max(0, volume))) / 100 }
        if let speed = values["speed"] as? Double, speed.isFinite { voice.speed = SpeechPacing.normalized(speed) }
        if let speaker = values["speaker"] as? Int, VoiceQueue.canSelectSpeaker(speaker) { voice.speakerID = speaker }
        if let automatic = values["autoSpeed"] as? Bool { voice.autoSpeed = automatic }
    }

}
