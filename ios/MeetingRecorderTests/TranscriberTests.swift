import XCTest
@testable import MeetingRecorder

final class TranscriberTests: XCTestCase {
    func testWordsJoinTokensLikeTheDesktop() {
        // engine.words_of: "▁" starts a word, other tokens extend it; times offset into the recording
        let words = Transcriber.wordsOf(tokens: ["\u{2581}Hel", "lo", "\u{2581}there", "."], times: [0.1, 0.2, 0.5, 0.7], offset: 30)
        XCTAssertEqual(words.map(\.w), ["Hello", "there."])
        XCTAssertEqual(words[0].t, 30.1, accuracy: 1e-6)
        XCTAssertEqual(words[0].end, 30.28, accuracy: 1e-5)
        XCTAssertEqual(words[1].end, 30.78, accuracy: 1e-5)
    }

    func testCutsCoverEverythingAtTheQuietestPoint() {
        var audio = [Float](repeating: 0.5, count: 16000 * 70)
        for i in (16000 * 22)..<(16000 * 22 + 3200) { audio[i] = 0 }   // a silence 22 s in
        let cuts = Audio.cuts(audio)
        XCTAssertEqual(cuts.first?.lowerBound, 0)
        XCTAssertEqual(cuts.last?.upperBound, audio.count)
        for (a, b) in zip(cuts, cuts.dropFirst()) { XCTAssertEqual(a.upperBound, b.lowerBound) }
        XCTAssertEqual(cuts[0].upperBound, 16000 * 22 + 1600)        // the middle of the silent 0.2 s
        XCTAssertTrue(cuts.dropLast().allSatisfy { $0.count <= 16000 * 28 })
    }

    func testNormalizeLiftsQuietSpeechButNotSilence() {
        let quiet = (0..<16000).map { Float(sin(Double($0) / 10)) * 0.05 }
        let lifted = Audio.normalize(quiet[...])
        XCTAssertEqual(Double(lifted.map(abs).max()!), 0.7, accuracy: 0.01)
        let silence = [Float](repeating: 0.001, count: 16000)
        XCTAssertEqual(Audio.normalize(silence[...]), silence)
    }

    func testWindowsMatchTheCompareScript() {
        XCTAssertEqual(Bench.windows(seconds: 77.7), [[10, 15], [20, 25], [30, 35], [40, 45], [50, 55], [60, 65], [70, 75]])
        XCTAssertEqual(Bench.windows(seconds: 3600).count, 8)
    }
}

/// Runs the real models when the Mac has them (MEETING_TEST_MODELS, default
/// ~/Developer/MeetingRecorder-models, holding the models and a recording folder named by
/// MEETING_TEST_RECORDING, default bench/recording); skipped elsewhere.
final class RealModelTests: XCTestCase {
    func testRealRecordingTranscribes() throws {
        let env = ProcessInfo.processInfo.environment
        let base = URL(fileURLWithPath: env["MEETING_TEST_MODELS"]
            ?? NSString(string: "~/Developer/MeetingRecorder-models").expandingTildeInPath)
        let source = base.appendingPathComponent(env["MEETING_TEST_RECORDING"] ?? "bench/recording")
        guard FileManager.default.fileExists(atPath: source.appendingPathComponent("audio.wav").path) else {
            throw XCTSkip("no models or recording on this Mac")
        }
        Models.rootOverride = base
        defer { Models.rootOverride = nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: source, to: folder)
        let r = try Bench.run(folder, threads: 4, background: "simulator test") { _, _ in true }
        XCTAssertTrue(r.finished)
        XCTAssertGreaterThan(r.words.count, 150)
        XCTAssertTrue(r.text.contains("iPad"), r.text)
        XCTAssertEqual(r.prints.count, 7)
        XCTAssertEqual(r.prints[0].count, 192)
        let saved = base.appendingPathComponent("bench77-simulator-t4.json")
        try? FileManager.default.removeItem(at: saved)
        try FileManager.default.copyItem(at: folder.appendingPathComponent("bench-ipad-t4.json"), to: saved)
        print("SIMULATOR words \(r.words.count) in \(r.words_seconds) s, load \(r.load_seconds) s")
    }
}
