import CoreGraphics
import Foundation
import WebinarCore
func XCTAssertTrue(_ value: Bool) { precondition(value) }
func XCTAssertFalse(_ value: Bool) { precondition(!value) }
func XCTAssertEqual<T: Equatable>(_ a: T, _ b: T) { precondition(a == b) }
@main struct PipelineTests {
    static func main() {
        let checks = PipelineTests()
        checks.testAudioIdentityPreservesRepeatedSpeech()
        checks.testSeparateSentencesEmitInOrder()
        checks.testShortSentenceGrouping()
        checks.testStableSlidesOnlyOncePerChange()
        checks.testSlideTextRegions()
        checks.testSpeechAccelerationWithoutSlowingUserChoice()
        checks.testSentenceIsNotCutAt22Words()
        checks.testConditionalContinuation()
        checks.testPauseAndDeadline()
        checks.testSnapshotAndLosslessStop()
        checks.testFillerCleanupPreservesMeaning()
        checks.testScopedDictionaryCorrection()
        checks.testSecurityHomophonesRequireContext()
        checks.testZeroDayTerminology()
        checks.testLegacyHistoryDecodes()
        checks.testJapanesePolish()
        checks.testSpeechRepetition()
        checks.testHistoryCalendarExpiration()
        checks.testLegacyHistoryMigrationIsStable()
        checks.testHistoryRetentionRoundTrip()
        checks.testBrowserPauseWatchdog()
        checks.testBrowserPlaybackClockAndGrouping()
        checks.testReadableJapanese()
        checks.testSpeechDictionary()
        checks.testGitHubReleaseUpdates()
        checks.testDictionaryRowEditing()
        checks.testPageReadingChunks()
        checks.testCaptionPages()
        checks.testHistoryStorageMigration()
        checks.testVideoStudyArchive()
        print("PASS: pipeline checks")
    }
    func testVideoStudyArchive() {
        let first = StudyVideo(page: URL(string: "https://EXAMPLE.test/video?v=abc&utm_source=one&token=remove#somewhere")!, title: "Title")!
        let second = StudyVideo(page: URL(string: "https://example.test/video?utm_source=two&v=abc")!, title: "Updated title")!
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(first.page.absoluteString, "https://example.test/video?v=abc")
        XCTAssertFalse(first.id == StudyVideo(page: second.page, slot: 1, title: "Another")!.id)
        XCTAssertFalse(first.id == StudyVideo(page: URL(string: "https://example.test/video?v=other")!, title: "Another")!.id)
        var study = VideoStudy(video: first)
        let session = UUID()
        var original = TranscriptLine(english: "A specific passage", audioEnd: nil, finalAt: 0)
        original.sessionID = session
        original.mediaStart = 12; original.mediaEnd = 14
        var again = TranscriptLine(english: "A specific passage.", audioEnd: nil, finalAt: 0)
        again.sessionID = UUID(); again.japanese = "確定訳"
        again.mediaStart = 12.5; again.mediaEnd = 14.5
        var later = TranscriptLine(english: "A specific passage", audioEnd: nil, finalAt: 0)
        later.sessionID = session
        later.mediaStart = 40; later.mediaEnd = 43
        study.merge([original, again, later])
        study.merge([original])
        XCTAssertEqual(study.lines.count, 3)
        XCTAssertEqual(study.orderedLines.map(\.id), [again.id, later.id])
        XCTAssertEqual(study.coverage, [12...14.5, 40...43])
        var unclocked = TranscriptLine(english: "Unclocked", audioEnd: nil, finalAt: 0)
        unclocked.sessionID = UUID()
        study.merge([unclocked])
        XCTAssertEqual(study.orderedLines.last?.id, unclocked.id)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VideoStudyStore(folder: folder)
        do {
            try store.save(study)
            XCTAssertEqual(try store.list().map(\.id), [first.id])
            XCTAssertEqual(try store.read(id: first.id).lines.count, 4)
        } catch { preconditionFailure(error.localizedDescription) }
    }
    func testHistoryStorageMigration() {
        let fm = FileManager.default
        let support = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: support) }
        let legacy = support.appendingPathComponent("WebinarNihongo/history.json")
        let destination = HistoryStorage.current(in: support)
        let original = TranscriptLine(english: "First", audioEnd: nil, finalAt: 1)
        let later = TranscriptLine(english: "Second", audioEnd: nil, finalAt: 2)
        do {
            try fm.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode([original])
            try data.write(to: legacy)
            try HistoryStorage.migrate(in: support)
            XCTAssertFalse(fm.fileExists(atPath: legacy.path))
            XCTAssertEqual(try Data(contentsOf: destination), data)
            try JSONEncoder().encode([original, later]).write(to: legacy)
            try HistoryStorage.migrate(in: support)
            try HistoryStorage.migrate(in: support)
            let migrated = try JSONDecoder().decode([TranscriptLine].self, from: Data(contentsOf: destination))
            XCTAssertEqual(migrated.map(\.id), [original.id, later.id])
            XCTAssertFalse(fm.fileExists(atPath: legacy.path))
            let archives = try fm.contentsOfDirectory(at: destination.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            XCTAssertEqual(archives.filter { $0.lastPathComponent.hasPrefix("legacy-") }.count, 1)
            try Data("invalid".utf8).write(to: legacy)
            do {
                try HistoryStorage.migrate(in: support)
                preconditionFailure("Invalid legacy file cannot be moved")
            } catch {
                XCTAssertTrue(fm.fileExists(atPath: legacy.path))
                XCTAssertEqual(try JSONDecoder().decode([TranscriptLine].self, from: Data(contentsOf: destination)).count, 2)
            }
        } catch { preconditionFailure("History migration failed: \(error)") }
    }
    func testCaptionPages() {
        let sample = "したがって、AIによって、ITセキュリティの専門家を含め、あらゆるチームがより少ないリソースでより多くの成果を上げることが間違いなく可能になるでしょう。"
        let longer = "さて、当社のサイバー脅威防御レポート調査において、長年および近年にわたって投げかけてきた質問の一つに、「特定の領域でITセキュリティ人材が不足しているか」というものがあります。長年のデータから、組織の80%が、例えばセキュリティアーキテクトといった特定の職務に適した熟練人材を確保できず、バックログを抱えているケースが少なくないことがわかっています。"
        XCTAssertEqual(CaptionPages.split(sample).count, 2)
        XCTAssertEqual(CaptionPages.split("はい。そうです。"), ["はい。そうです。"])
        for paragraph in [sample, longer] {
            let pages = CaptionPages.split(paragraph)
            XCTAssertEqual(pages.joined(), paragraph)
            XCTAssertTrue(pages.allSatisfy { $0.count >= 14 })
            XCTAssertTrue(pages.allSatisfy { $0.reduce(0) { $0 + ($1.isASCII ? 1 : 2) } <= 106 })
        }
        let payment = "追加の日程を予約すると、作業一覧に登録されます。おそらくその予約にはすでに追加料金を支払っているはずで、まもなく確認の通知が届きます。"
        let validation = "しかし、記録システムの設定を見直す作業において、それらの変更内容が妥当かどうかを検証・確認することは、資料の有無に大きく左右されます。"
        let report = "その結果、集計表にはサンプル環境で実行した操作が正確に反映されなくなっているという状態が続いています。"
        let noPunctuation = "今回の手続きで追加料金を支払っているはずでまもなく確認の通知が届きますので結果を管理者に伝えてください。"
        XCTAssertEqual(CaptionPages.split(payment).first, "追加の日程を予約すると、作業一覧に登録されます。")
        XCTAssertTrue(CaptionPages.split(validation).first?.hasSuffix("において、") == true)
        for paragraph in [payment, validation, report, noPunctuation] {
            let pages = CaptionPages.split(paragraph)
            XCTAssertEqual(pages.joined(), paragraph)
            XCTAssertTrue(pages.allSatisfy { $0.reduce(0) { $0 + ($1.isASCII ? 1 : 2) } <= 106 })
            XCTAssertFalse(pages.dropFirst().contains { $0.hasPrefix("はず") || $0.hasPrefix("ことは") || $0.hasPrefix("という") })
        }
        var watchdog = BrowserInputWatchdog(now: 0)
        watchdog.packet(at: 2)
        watchdog.heartbeat(paused: false, at: 26)
        XCTAssertFalse(watchdog.timedOut(at: 43, lookahead: true, bufferedAhead: 60))
        XCTAssertTrue(watchdog.timedOut(at: 43, lookahead: true, bufferedAhead: 1))
        XCTAssertTrue(watchdog.timedOut(at: 60, lookahead: true, bufferedAhead: 60))
    }
    func testPageReadingChunks() {
        let mixed = "OAuthを使います。 Confirm the grant before a review. 手順を確認します。"
        let chunks = PageReading.chunks(mixed, separateLanguages: true)
        XCTAssertEqual(chunks, ["OAuthを使います。", "Confirm the grant before a review.", "手順を確認します。"])
        XCTAssertEqual(chunks.filter(PageReading.needsEnglishTranslation), ["Confirm the grant before a review."])
        let long = Array(repeating: "words", count: 300).joined(separator: " ")
        let pieces = PageReading.chunks(long)
        XCTAssertEqual(pieces.joined(separator: " "), long)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 420 })
        XCTAssertTrue(PageReading.containsUntranslatedProse("設定を確認。 Review the settings before enabling this option."))
        XCTAssertFalse(PageReading.containsUntranslatedProse("OpenAI APIを使用します。"))
    }
    func testBrowserPlaybackClockAndGrouping() {
        XCTAssertFalse(BrowserPlaybackClock.isDue(60, at: 54.99, lead: BrowserPlaybackClock.speechLead))
        XCTAssertTrue(BrowserPlaybackClock.isDue(60, at: 55, lead: BrowserPlaybackClock.speechLead))
        XCTAssertFalse(BrowserPlaybackClock.isDue(60, at: nil, lead: BrowserPlaybackClock.speechLead))
        XCTAssertFalse(BrowserPlaybackClock.isDue(60, at: 55))
        var assembler = ListeningAssembler()
        XCTAssertTrue(assembler.append("We use multifactor authentication.", audioEnd: 10, mediaStart: 56, mediaEnd: 57, at: 100).isEmpty)
        XCTAssertTrue(assembler.append("That is a requirement.", audioEnd: 11, mediaStart: 58, mediaEnd: 60, at: 101).isEmpty)
        let unit = assembler.poll(at: 106).first!
        XCTAssertEqual(unit.mediaStart, 56)
        XCTAssertEqual(unit.mediaEnd, 60)
        XCTAssertEqual(unit.audioEnd, 11)
        var clock = BrowserPlaybackClock()
        XCTAssertFalse(BrowserPlaybackClock.isDue(unit.mediaStart, at: clock.playingPosition(at: 0)))
        XCTAssertTrue(BrowserPlaybackClock.isDue(nil, at: nil))
        XCTAssertTrue(clock.update(serial: 0, position: 55.9, paused: false, at: 1))
        XCTAssertFalse(BrowserPlaybackClock.isDue(unit.mediaStart, at: clock.playingPosition(at: 1)))
        XCTAssertTrue(clock.update(serial: 1, position: 56, paused: true, at: 2))
        XCTAssertFalse(BrowserPlaybackClock.isDue(unit.mediaStart, at: clock.playingPosition(at: 2)))
        XCTAssertFalse(clock.update(serial: 0, position: 100, paused: false, at: 2))
        XCTAssertTrue(clock.update(serial: 2, position: 56.1, paused: false, at: 3))
        XCTAssertTrue(BrowserPlaybackClock.isDue(unit.mediaStart, at: clock.playingPosition(at: 3)))
        XCTAssertFalse(BrowserPlaybackClock.isDue(unit.mediaStart, at: clock.playingPosition(at: 6)))
    }
    func testBrowserPauseWatchdog() {
        var watch = BrowserInputWatchdog(now: 0)
        XCTAssertFalse(watch.timedOut(at: 89)); XCTAssertTrue(watch.timedOut(at: 91))
        watch.heartbeat(paused: true, at: 1)
        for now in stride(from: 3.0, through: 201.0, by: 2) {
            watch.heartbeat(paused: true, at: now); XCTAssertFalse(watch.timedOut(at: now + 1))
        }
        XCTAssertTrue(watch.timedOut(at: 214)) // vanished paused tab still times out
        watch.packet(at: 202); watch.heartbeat(paused: false, at: 203)
        XCTAssertFalse(watch.timedOut(at: 204))
        watch.heartbeat(paused: false, at: 214)
        XCTAssertTrue(watch.timedOut(at: 216)) // heartbeats cannot hide missing playing PCM
        watch.heartbeat(paused: true, at: 217); watch.heartbeat(paused: false, at: 500)
        XCTAssertFalse(watch.timedOut(at: 501)) // resume gets fresh packet deadline
        watch.packet(at: 502); XCTAssertFalse(watch.timedOut(at: 503))
        watch.packet(at: 514); XCTAssertFalse(watch.timedOut(at: 515)) // PCM proves liveness
        XCTAssertTrue(watch.timedOut(at: 527))
    }
    func testAudioIdentityPreservesRepeatedSpeech() {
        var gate = FinalRangeGate()
        XCTAssertTrue(gate.accept(start: 0, duration: 2))
        XCTAssertFalse(gate.accept(start: 0, duration: 2))
        XCTAssertFalse(gate.accept(start: 1, duration: 2))
        XCTAssertTrue(gate.accept(start: 2, duration: 2))
        XCTAssertFalse(gate.accept(start: .nan, duration: 1))
    }
    func testSeparateSentencesEmitInOrder() {
        var assembler = ListeningAssembler()
        XCTAssertEqual(assembler.append("No.", audioEnd: 1, at: 2).count, 0)
        let first = assembler.append("MFA is required.", audioEnd: 3, at: 4)
        XCTAssertTrue(first.isEmpty)
        XCTAssertTrue(assembler.poll(at: 6).isEmpty)
        XCTAssertEqual(assembler.poll(at: 8).map(\.english), ["No. MFA is required."])
    }
    func testStableSlidesOnlyOncePerChange() {
        var gate = SlideStability()
        XCTAssertFalse(gate.observe([0, 0]))
        XCTAssertFalse(gate.observe([0, 0]))
        XCTAssertTrue(gate.observe([0, 0]))
        XCTAssertFalse(gate.observe([0, 0]))
        XCTAssertFalse(gate.observe([100, 100]))
        XCTAssertFalse(gate.observe([100, 100]))
        XCTAssertTrue(gate.observe([100, 100]))
    }
    func testSpeechAccelerationWithoutSlowingUserChoice() {
        var accelerated = false
        let short = Array(repeating: "短い文です。", count: 5).reduce(0.0) { $0 + SpeechPacing.estimatedSeconds($1, base: 1.2) }
        XCTAssertEqual(SpeechPacing.speed(base: 1.2, queuedSeconds: short, automatic: true, accelerated: &accelerated), 1.2)
        XCTAssertEqual(SpeechPacing.speed(base: 1.2, queuedSeconds: 16, automatic: true, accelerated: &accelerated), 1.4)
        XCTAssertEqual(SpeechPacing.speed(base: 1.2, queuedSeconds: 10, automatic: true, accelerated: &accelerated), 1.4)
        XCTAssertEqual(SpeechPacing.speed(base: 1.2, queuedSeconds: 7, automatic: true, accelerated: &accelerated), 1.2)
        XCTAssertEqual(SpeechPacing.speed(base: 1.4, queuedSeconds: 30, automatic: true, accelerated: &accelerated), 1.4)
        XCTAssertEqual(SpeechPacing.speed(base: 1.3, queuedSeconds: 30, automatic: false, accelerated: &accelerated), 1.3)
        XCTAssertEqual(SpeechPacing.speed(base: 1.2, queuedSeconds: 100, automatic: false, accelerated: &accelerated), 1.2)
        XCTAssertFalse(accelerated)
    }
    func testShortSentenceGrouping() {
        var assembler = ListeningAssembler()
        let fragments = ["It was not very long ago.", "So as an example, you do not need any special Google magic for this.", "Your organization can do the same.", "By combining the different data feeds.", "Most are open source, but some may also be developed in house."]
        var output: [ListeningUnit] = []
        for (i, text) in fragments.enumerated() {
            output += assembler.append(text, audioEnd: Double(i + 1), at: Double(i * 2))
            output += assembler.poll(at: Double(i * 2 + 1), partial: "next words")
        }
        output += assembler.poll(at: 12)
        XCTAssertEqual(output.map(\.english).joined(separator: " "), fragments.joined(separator: " "))
        XCTAssertTrue(output.count < fragments.count)
        XCTAssertEqual(output.first?.audioEnd, 3)
        // Continuous short sentences cannot postpone publication indefinitely.
        var continuous = ListeningAssembler()
        _ = continuous.append("Keep it safe.", audioEnd: 1, at: 0)
        _ = continuous.append("Check again.", audioEnd: 5, at: 5)
        XCTAssertTrue(continuous.poll(at: 13, partial: "and").isEmpty)
        XCTAssertEqual(continuous.poll(at: 14, partial: "and").count, 1)
    }
    func testReadableJapanese() {
        XCTAssertEqual(PronunciationText.displayed("監査を行った担当の方はSquareを確認しました。"), "監査をおこなった担当のかたはSquareを確認しました。")
        let preserved = "会場に行った。一方、方法と方向を確認する方がよい。担当の方針も変わらない。24時間は変更しない。"
        XCTAssertEqual(PronunciationText.displayed(preserved), preserved)
        XCTAssertEqual(PronunciationText.displayed("担当の方", terms: [GlossaryTerm(source: "担当の方", target: "ご担当者")]), "ご担当者")
    }
    func testSpeechDictionary() {
        let terms = [GlossaryTerm(source: "Square", target: "スクエア")]
        XCTAssertEqual(PronunciationText.replacing("SquareとSQUAREです。Squaredは保持。", terms: terms), "スクエアとスクエアです。Squaredは保持。")
        XCTAssertEqual(PronunciationText.replacing("SOC analystとSOC", terms: [GlossaryTerm(source: "SOC", target: "ソック"), GlossaryTerm(source: "SOC analyst", target: "SOC担当")]), "SOC担当とソック")
        XCTAssertEqual(PronunciationText.replacing("A", terms: [GlossaryTerm(source: "A", target: "$1")]), "$1")
    }
    func testSentenceIsNotCutAt22Words() {
        var assembler = ListeningAssembler()
        let sentence = "Do not disable multi factor authentication for any user or service account unless a documented exception has been reviewed and approved by the security operations center."
        XCTAssertEqual(assembler.append(sentence, audioEnd: 10, at: 11).count, 0)
        XCTAssertEqual(assembler.poll(at: 12).count, 0)
        let emitted = assembler.poll(at: 13)
        XCTAssertEqual(emitted.count, 1); XCTAssertEqual(emitted[0].english, sentence)
        XCTAssertEqual(assembler.poll(at: 20).count, 0)
    }
    func testConditionalContinuation() {
        var assembler = ListeningAssembler()
        _ = assembler.append("Do not grant access.", audioEnd: 1, at: 2)
        XCTAssertEqual(assembler.poll(at: 4, partial: "unless MFA").count, 0)
        XCTAssertEqual(assembler.append("unless MFA is enabled.", audioEnd: 5, at: 6).count, 0)
        let unit = assembler.poll(at: 10)[0]
        XCTAssertEqual(ListeningText.english(unit.english, smooth: true, corrections: []), "Do not grant access unless MFA is enabled.")
        var leading = ListeningAssembler()
        _ = leading.append("If MFA is disabled,", audioEnd: 1, at: 2)
        XCTAssertEqual(leading.poll(at: 7).count, 0)
        _ = leading.append("do not grant access.", audioEnd: 8, at: 9)
        XCTAssertEqual(leading.poll(at: 13)[0].english, "If MFA is disabled, do not grant access.")
    }
    func testPauseAndDeadline() {
        var assembler = ListeningAssembler()
        _ = assembler.append("We monitor threats in the SOC", audioEnd: 1, at: 2)
        XCTAssertEqual(assembler.poll(at: 5).count, 0)
        XCTAssertEqual(assembler.poll(at: 6).first?.reason, "発話の区切り")
        _ = assembler.append("Do not grant access unless", audioEnd: 10, at: 11)
        XCTAssertEqual(assembler.poll(at: 24).count, 0)
        XCTAssertEqual(assembler.poll(at: 25).first?.reason, "待ち時間上限・途中の可能性あり")
    }
    func testSnapshotAndLosslessStop() {
        var assembler = ListeningAssembler()
        _ = assembler.append("The SOC monitors", audioEnd: 1, at: 2)
        let id = assembler.snapshot!.id
        _ = assembler.append("security events", audioEnd: 3, at: 4)
        XCTAssertEqual(assembler.snapshot!.id, id)
        XCTAssertEqual(assembler.flush(reason: "停止")[0].english, "The SOC monitors security events")
        XCTAssertEqual(assembler.flush(reason: "停止").count, 0)
        let long = Array(repeating: "security", count: 450).joined(separator: " ")
        var all = assembler.append(long, audioEnd: 10, at: 11)
        all += assembler.flush(reason: "停止")
        XCTAssertEqual(all.map(\.english).joined(separator: " "), long)
        XCTAssertTrue(all.allSatisfy { $0.english.count <= 1600 })
    }
    func testFillerCleanupPreservesMeaning() {
        let original = "Um, do not disable MFA unless approval expires in 24 hours, right?"
        XCTAssertEqual(ListeningText.english(original, smooth: true, corrections: []), "do not disable MFA unless approval expires in 24 hours.")
        XCTAssertEqual(ListeningText.english("Right?", smooth: true, corrections: []), "")
        let meaningful = "No, no access is allowed. Turn right at the next door."
        XCTAssertEqual(ListeningText.english(meaningful, smooth: true, corrections: []), meaningful)
        XCTAssertEqual(ListeningText.english(original, smooth: false, corrections: []), original)
    }
    func testSecurityHomophonesRequireContext() {
        XCTAssertEqual(ListeningText.correctSecurityTerms("The Sock team uses SIEM."), "The SOC team uses SIEM.")
        XCTAssertEqual(ListeningText.correctSecurityTerms("Socks share alerts.", context: "We discussed incident response."), "SOCs share alerts.")
        XCTAssertEqual(ListeningText.correctSecurityTerms("We track S-bombs and S爆弾 in the software supply chain."), "We track SBOMs and SBOM in the software supply chain.")
        XCTAssertEqual(ListeningText.correctSecurityTerms("Build a C-bomb and a C爆弾.", context: "Cryptographic inventory."), "Build a CBOM and a CBOM.")
        let literal = "I bought socks and saw a C-bomb in a movie."
        XCTAssertEqual(ListeningText.correctSecurityTerms(literal), literal)
        XCTAssertEqual(ListeningText.correctSecurityTerms("I bought socks.", context: "We use SIEM."), "I bought socks.")
    }
    func testZeroDayTerminology() {
        let source = ListeningText.normalizeZeroDay("A zero day attack was detected zero days later.")
        XCTAssertEqual(source, "A zero-day attack was detected zero days later.")
        XCTAssertEqual(ListeningText.preserveZeroDay("0日の攻撃が0日後に検出された。", source: source), "ゼロデイ攻撃が0日後に検出された。")
        let bare = ListeningText.normalizeZeroDay("They found a zero day.")
        XCTAssertEqual(bare, "They found a zero-day.")
        XCTAssertEqual(ListeningText.preserveZeroDay("彼らは0日を発見した。", source: bare), "彼らはゼロデイを発見した。")
        let duration = "They waited zero days."
        XCTAssertEqual(ListeningText.normalizeZeroDay(duration), duration)
        XCTAssertEqual(ListeningText.preserveZeroDay("0日待った。", source: duration), "0日待った。")
        XCTAssertEqual(ListeningText.preserveZeroDay("140日後に0日脆弱性を修正。", source: source), "140日後にゼロデイ脆弱性を修正。")
        XCTAssertEqual(ListeningText.normalizeZeroDay("A zero day waiting period applies."), "A zero day waiting period applies.")
    }
    func testScopedDictionaryCorrection() {
        let entries = ListeningText.terms("Sock work = SOC work\nbad line\n<|plamo:bad = bad\nprice = $1")
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(ListeningText.english("Sock work automation.", smooth: true, corrections: entries), "SOC work automation.")
        XCTAssertEqual(ListeningText.english("Sock workforce and socks work.", smooth: true, corrections: entries), "Sock workforce and socks work.")
        XCTAssertEqual(ListeningText.english("price", smooth: false, corrections: entries), "$1")
    }
    func testLegacyHistoryDecodes() {
        let data = Data(#"{"id":"00000000-0000-0000-0000-000000000001","english":"Old history","note":"saved","finalAt":1}"#.utf8)
        let line = try! JSONDecoder().decode(TranscriptLine.self, from: data)
        XCTAssertEqual(line.english, "Old history"); XCTAssertTrue(line.translationInput == nil)
    }
    func testJapanesePolish() {
        XCTAssertEqual(ListeningText.japanese("ええと、これは本当に、本当に重要です。まあ、無効にしないでください。", smooth: true), "これは本当に重要です。無効にしないでください。")
        XCTAssertEqual(ListeningText.japanese("まあまあの結果です。24時間以内に変更しないでください。", smooth: true), "まあまあの結果です。24時間以内に変更しないでください。")
    }
    func testHistoryCalendarExpiration() {
        let iso = ISO8601DateFormatter()
        let created = iso.date(from: "2025-11-30T12:00:00Z")!
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var line = TranscriptLine(english: "Keep the full sentence.", audioEnd: nil, finalAt: 1)
        line.createdAt = created
        let boundary = iso.date(from: "2026-02-28T12:00:00Z")!
        XCTAssertEqual(HistoryRetention.retained([line], now: boundary.addingTimeInterval(-1), calendar: calendar).count, 1)
        XCTAssertEqual(HistoryRetention.retained([line], now: boundary, calendar: calendar).count, 0)
        // A calendar quarter is not a fixed 90-day interval (Nov 30 -> Feb 28 is 90 here).
        line.createdAt = iso.date(from: "2024-01-31T12:00:00Z")!
        let end = iso.date(from: "2024-04-30T12:00:00Z")!
        XCTAssertEqual(HistoryRetention.retained([line], now: end.addingTimeInterval(-1), calendar: calendar).count, 1)
        XCTAssertTrue(HistoryRetention.retained([line], now: end, calendar: calendar).isEmpty)
    }
    func testLegacyHistoryMigrationIsStable() {
        let raw = Data(#"{"id":"00000000-0000-0000-0000-000000000001","english":"Old history","note":"saved","finalAt":1}"#.utf8)
        let old = try! JSONDecoder().decode(TranscriptLine.self, from: raw)
        XCTAssertTrue(old.createdAt == nil)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let migrated = HistoryRetention.retained([old], now: now)
        XCTAssertEqual(migrated[0].id, old.id); XCTAssertEqual(migrated[0].createdAt, now)
        let decoded = try! JSONDecoder().decode([TranscriptLine].self, from: JSONEncoder().encode(migrated))
        let reloaded = HistoryRetention.retained(decoded, now: now.addingTimeInterval(86_400))
        XCTAssertEqual(reloaded[0].createdAt, now) // reopening never extends the expiry
        XCTAssertEqual(reloaded[0].english, "Old history")
    }
    func testHistoryRetentionRoundTrip() {
        let now = Date()
        var recent = TranscriptLine(english: "Do not change 24 hours.", audioEnd: 10, finalAt: 11)
        recent.createdAt = now; recent.japanese = "24時間を変更しないでください。"
        var expired = recent; expired.createdAt = Calendar.current.date(byAdding: .month, value: -4, to: now)
        let incoming = try! JSONDecoder().decode([TranscriptLine].self, from: JSONEncoder().encode([expired, recent]))
        let kept = HistoryRetention.retained(incoming, now: now)
        XCTAssertEqual(kept.count, 1); XCTAssertEqual(kept[0].japanese, recent.japanese)
        XCTAssertEqual(kept[0].audioEnd, 10); XCTAssertEqual(kept[0].createdAt, recent.createdAt)
    }

    func testGitHubReleaseUpdates() {
        let github = AppUpdateInfo(json: ["tag_name": "v0.3.10", "html_url": "https://github.com/example/app/releases/tag/v0.3.10"])!
        XCTAssertTrue(github.isNewer(than: "0.3.9")); XCTAssertFalse(github.isNewer(than: "0.3.10"))
        XCTAssertEqual(github.page?.scheme, "https")
        XCTAssertTrue(AppUpdateInfo(json: ["tag_name": "v0.4.0", "prerelease": true]) == nil)
        XCTAssertTrue(AppUpdateInfo(json: ["version": "latest"]) == nil)
        XCTAssertTrue(AppUpdateInfo(json: ["version": "1.0.0", "downloadURL": "http://example.test/file"])?.page == nil)
        XCTAssertEqual(AppUpdateInfo(json: ["version": "0.3.3"])?.version, "0.3.3")
    }

    func testDictionaryRowEditing() {
        let text = "SOC = SOC\ninvalid row kept\nSquare = スクエア"
        let added = try! DictionaryEdit.applying(to: text, original: nil, source: "MFA", target: "MFA")
        XCTAssertTrue(added.contains("invalid row kept")); XCTAssertTrue(added.contains("SOC = SOC"))
        let renamed = try! DictionaryEdit.applying(to: added, original: "SOC", source: "SIEM", target: "SIEM")
        XCTAssertFalse(renamed.contains("SOC = SOC")); XCTAssertTrue(renamed.contains("invalid row kept"))
        let removed = try! DictionaryEdit.applying(to: renamed, original: "Square", source: "", target: "", deleting: true)
        XCTAssertFalse(removed.contains("Square")); XCTAssertTrue(removed.contains("MFA = MFA"))
        XCTAssertTrue((try? DictionaryEdit.applying(to: text, original: nil, source: "bad=source", target: "value")) == nil)
        let full = (0..<100).map { "term\($0) = value" }.joined(separator: "\n")
        XCTAssertTrue((try? DictionaryEdit.applying(to: full, original: nil, source: "new", target: "value")) == nil)
        XCTAssertTrue((try? DictionaryEdit.applying(to: full, original: "term1", source: "term1", target: "updated")) != nil)
    }

    func testSlideTextRegions() {
        XCTAssertEqual(SlideTranslationText.correctAI("Al Governance and Al tools", technicalSlide: true), "AI Governance and AI tools")
        XCTAssertEqual(SlideTranslationText.correctAI("Al Has Made It Possible to Bypass Typical Security Controls", technicalSlide: true),
                       "AI Has Made It Possible to Bypass Typical Security Controls")
        XCTAssertEqual(SlideTranslationText.correctAI("Al Green has made a contribution", technicalSlide: true),
                       "Al Green has made a contribution")
        XCTAssertEqual(SlideTranslationText.correctAI("Al has made it possible", technicalSlide: false), "Al has made it possible")
        let context = SlideTranslationText.context(heading: "AI governance", adjacent: ["A payment requires approval"], speech: "Review by a person")
        XCTAssertTrue(context.contains("A payment requires approval") && context.contains("Review by a person"))
        let testBounds = CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.06)
        XCTAssertFalse(SlideTextRegion(text: "& Allow", bounds: testBounds).hasMultipleWords)
        XCTAssertTrue(SlideTextRegion(text: "Allow this action", bounds: testBounds).hasMultipleWords)
        XCTAssertEqual(SlideTextRegion(text: "& How it works", bounds: testBounds).translationSource, "・ How it works")
        let first = SlideTextRegion(text: "AI Has Upended",
            bounds: CGRect(x: 0.05, y: 0.55, width: 0.41, height: 0.071))
        let second = SlideTextRegion(text: "Cybersecurity",
            bounds: CGRect(x: 0.049, y: 0.45, width: 0.36, height: 0.070))
        let right = SlideTextRegion(text: "Speaker name",
            bounds: CGRect(x: 0.71, y: 0.46, width: 0.20, height: 0.068))
        let grouped = SlideTextRegion.group([second, right, first])
        XCTAssertEqual(grouped.map(\.text), ["AI Has Upended Cybersecurity", "Speaker name"])
        XCTAssertEqual(grouped.first?.bounds, first.bounds.union(second.bounds))
        XCTAssertEqual(grouped.first?.lineHeight, first.lineHeight)

        let bullet1 = SlideTextRegion(text: "01 How AI changed security",
            bounds: CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.04))
        let bullet2 = SlideTextRegion(text: "02 What governance requires",
            bounds: CGRect(x: 0.1, y: 0.45, width: 0.3, height: 0.04))
        XCTAssertEqual(SlideTextRegion.group([bullet1, bullet2]).count, 2)
        let body = SlideTextRegion(text: "Ransom payments by quarter",
            bounds: CGRect(x: 0.05, y: 0.51, width: 0.20, height: 0.025))
        XCTAssertEqual(SlideTextRegion.group([body, first]).count, 2)
        let upperCard = SlideTextRegion(text: first.text, bounds: first.bounds,
            container: CGRect(x: 0.03, y: 0.54, width: 0.5, height: 0.12))
        let lowerCard = SlideTextRegion(text: second.text, bounds: second.bounds,
            container: CGRect(x: 0.03, y: 0.42, width: 0.5, height: 0.12))
        XCTAssertEqual(SlideTextRegion.group([upperCard, lowerCard]).count, 2)
    }

    func testSpeechRepetition() {
        let first = "Keep the test files in this folder."
        let unique = "That lets everyone compare the figures before drafting a new report and sharing it with the wider team."
        XCTAssertEqual(SpeechRepetition.removeEnglishEchoes(first + " " + unique + " " + first), first + " " + unique)
        XCTAssertEqual(SpeechRepetition.removeBoundaryEcho(first + " Keep the explanation.", after: first), "Keep the explanation.")
        XCTAssertEqual(SpeechRepetition.removeBoundaryEcho(first, after: first), "")
        XCTAssertEqual(SpeechRepetition.removeBoundaryEcho("We should look at these results, but not by default.",
            after: "We should look at these results."), "We should look at these results, but not by default.")
        XCTAssertEqual(SpeechRepetition.removeEnglishEchoes("We should look at the report. We should look at the chart."),
            "We should look at the report. We should look at the chart.")
        XCTAssertEqual(SpeechRepetition.removeJapaneseEchoes("報告書は共有フォルダに保存します。次へ進みます。報告書は共有フォルダに保存します。"),
            "報告書は共有フォルダに保存します。次へ進みます。")
    }

}
