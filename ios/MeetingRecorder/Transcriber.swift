import Foundation

/// The words pass of the desktop engine (engine.py: chunks, normalize, decode, words_of), with the
/// same sherpa-onnx version and model files, so the iPad and the computer hear the same words.
struct Word: Codable, Hashable {
    var t: Double
    var end: Double
    var w: String
}

enum Models {
    static let asr = "sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming"
    static let asrName = "parakeet-unified-en-0.6b"
    static let voice = "nemo_en_titanet_large.onnx"

    /// Tests point this at a models folder on the Mac (a simulator can read the Mac's disk).
    nonisolated(unsafe) static var rootOverride: URL?

    /// Library/Application Support/models: kept out of the Files app and out of Documents.
    static var root: URL {
        rootOverride ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("models", isDirectory: true)
    }

    static var asrFiles: [URL] {
        ["encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"].map {
            root.appendingPathComponent(asr).appendingPathComponent($0)
        }
    }

    static var voiceFile: URL { root.appendingPathComponent(voice) }

    static var missing: [String] {
        (asrFiles + [voiceFile]).filter { !FileManager.default.fileExists(atPath: $0.path) }
            .map { $0.path.replacingOccurrences(of: root.path + "/", with: "") }
    }
}

enum Audio {
    static let rate = 16000

    /// audio.wav as written by WavWriter: 44-byte header, then 16-bit mono samples.
    static func read(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count > 44 else { return [] }
        let n = (data.count - 44) / 2
        var out = [Float](repeating: 0, count: n)
        data.withUnsafeBytes { raw in
            let p = raw.baseAddress!.advanced(by: 44)
            for i in 0..<n {
                let s = Int16(littleEndian: p.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                out[i] = Float(s) / 32768
            }
        }
        return out
    }

    /// engine.normalize: lift quiet speech to a 0.7 peak (99.9th percentile), at most 20x; leave silence alone.
    /// Peak from whole-number samples, gain in double precision: identical input to engine.py and Dart.
    static func normalize(_ x: ArraySlice<Float>) -> [Float] {
        guard !x.isEmpty else { return [] }
        let q = x.map { Int32(abs(($0 * 32768).rounded(.toNearestOrEven))) }.sorted()
        let pos = 0.999 * Double(q.count - 1)
        let lo = Int(pos), hi = min(lo + 1, q.count - 1)
        let peak = (Double(q[lo]) + (Double(q[hi]) - Double(q[lo])) * (pos - Double(lo))) / 32768
        if peak < 0.003 { return Array(x) }
        let gain = min(0.7 / peak, 20.0)
        return x.map { Float(max(-1, min(1, Double($0) * gain))) }
    }

    /// engine.chunks: cut at the quietest 0.2 s between 18 and 28 seconds in; nothing is dropped.
    static func cuts(_ audio: [Float], low: Double = 18, high: Double = 28) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start = 0
        let frame = rate / 5
        while start < audio.count {
            if audio.count - start <= Int(high * Double(rate)) {
                out.append(start..<audio.count)
                break
            }
            let a = start + Int(low * Double(rate)), b = start + Int(high * Double(rate))
            let n = (b - a) / frame
            // Whole-number energy of the 16-bit samples, as engine.py does: the same cut everywhere.
            var best = Int64.max, at = 0
            for i in 0..<n {
                var sum: Int64 = 0
                let base = a + i * frame
                for k in 0..<frame {
                    let q = Int64((audio[base + k] * 32768).rounded(.toNearestOrEven))
                    sum += q * q
                }
                if sum < best { best = sum; at = i }
            }
            let cut = a + at * frame + frame / 2
            out.append(start..<cut)
            start = cut
        }
        return out
    }
}

final class Transcriber {
    private let recognizer: SherpaOnnxOfflineRecognizer
    let threads: Int

    init(threads: Int) throws {
        if !Models.missing.isEmpty { throw TranscribeError.missingModels(Models.missing) }
        self.threads = threads
        let f = Models.asrFiles.map(\.path)
        let transducer = sherpaOnnxOfflineTransducerModelConfig(encoder: f[0], decoder: f[1], joiner: f[2])
        let model = sherpaOnnxOfflineModelConfig(tokens: f[3], transducer: transducer, numThreads: threads,
                                                 modelType: "nemo_transducer")
        var config = sherpaOnnxOfflineRecognizerConfig(featConfig: sherpaOnnxFeatureConfig(sampleRate: 16000, featureDim: 80),
                                                       modelConfig: model)
        recognizer = SherpaOnnxOfflineRecognizer(config: &config)
    }

    /// engine.read_words: every chunk decoded, word times offset into the recording.
    func words(_ audio: [Float], progress: (Double) -> Bool) -> [Word]? {
        var words: [Word] = []
        for piece in Audio.cuts(audio) {
            guard progress(Double(piece.lowerBound) / Double(max(audio.count, 1))) else { return nil }
            let stream = recognizer.createStream()
            stream.acceptWaveform(samples: Audio.normalize(audio[piece]), sampleRate: Audio.rate)
            recognizer.decode(stream: stream)
            let result = recognizer.getResult(stream: stream)
            words += Self.wordsOf(tokens: Self.tokens(of: result), times: result.timestamps,
                                  offset: Double(piece.lowerBound) / Double(Audio.rate))
        }
        _ = progress(1)
        return words
    }

    /// The wrapper's offline result has no tokens accessor; the C result has them.
    static func tokens(of result: SherpaOnnxOfflineRecognitionResult) -> [String] {
        let raw = result.result.pointee
        guard let arr = raw.tokens_arr else { return [] }
        return (0..<Int(raw.count)).compactMap { arr[$0].map { String(cString: $0) } }
    }

    /// engine.words_of: tokens starting with "▁" begin a word.
    static func wordsOf(tokens: [String], times: [Float], offset: Double) -> [Word] {
        var words: [Word] = []
        for (token, t) in zip(tokens, times) {
            let tok = token.replacingOccurrences(of: "\u{2581}", with: " ")
            let at = offset + Double(t)
            if tok.hasPrefix(" ") || words.isEmpty {
                words.append(Word(t: at, end: at + 0.08, w: tok.trimmingCharacters(in: .whitespaces)))
            } else {
                words[words.count - 1].w += tok
                words[words.count - 1].end = at + 0.08
            }
        }
        return words.filter { !$0.w.isEmpty }
    }
}

/// TitaNet voice prints, as speakers.embed makes them (unit length).
final class VoicePrinter {
    private let extractor: SherpaOnnxSpeakerEmbeddingExtractorWrapper

    init(threads: Int) {
        var config = sherpaOnnxSpeakerEmbeddingExtractorConfig(model: Models.voiceFile.path, numThreads: threads)
        extractor = SherpaOnnxSpeakerEmbeddingExtractorWrapper(config: &config)
    }

    func print(_ samples: [Float]) -> [Float] {
        let stream = extractor.createStream()
        stream.acceptWaveform(samples: samples, sampleRate: Audio.rate)
        stream.inputFinished()
        let v = extractor.compute(stream: stream)
        let norm = max(v.reduce(0) { $0 + $1 * $1 }.squareRoot(), 1e-9)
        return v.map { $0 / norm }
    }
}

enum TranscribeError: LocalizedError {
    case missingModels([String]), noAudio
    var errorDescription: String? {
        switch self {
        case .missingModels(let m): return "The speech models are not on this iPad yet (missing \(m.joined(separator: ", ")))."
        case .noAudio: return "The recording has no audio."
        }
    }
}

/// What one run measured, saved as bench-ipad-t<threads>.json beside the recording.
struct BenchResult: Codable {
    var device: String
    var model: String
    var threads: Int
    var audio_seconds: Double
    var load_seconds: Double
    var words_seconds: Double
    var prints_seconds: Double
    var background: String          // how it ran: continued-processing task, or in the foreground
    var finished: Bool              // false: iPadOS stopped it, words cover part of the recording
    var words: [Word]
    var print_windows: [[Double]]   // fixed 5 s windows, every 10 s, for comparing prints with the computer
    var prints: [[Float]]
    var when: String

    var speed: Double { words_seconds > 0 ? audio_seconds / words_seconds : 0 }
    var text: String { words.map(\.w).joined(separator: " ") }
}

enum Bench {
    /// The windows the computer's compare script embeds too: 5 s every 10 s, at most 8.
    static func windows(seconds: Double) -> [[Double]] {
        stride(from: 10.0, to: seconds - 5, by: 10).prefix(8).map { [$0, $0 + 5] }
    }

    static func run(_ folder: URL, threads: Int, background: String,
                    progress: @escaping (String, Double) -> Bool) throws -> BenchResult {
        let audio = try Audio.read(folder.appendingPathComponent("audio.wav"))
        guard !audio.isEmpty else { throw TranscribeError.noAudio }
        let seconds = Double(audio.count) / Double(Audio.rate)
        _ = progress("Loading the speech model", 0)
        var clock = Date()
        let transcriber = try Transcriber(threads: threads)
        let load = Date().timeIntervalSince(clock)
        clock = Date()
        let words = transcriber.words(audio) { progress("Writing the transcript", $0 * 0.95) }
        let wordsTime = Date().timeIntervalSince(clock)
        clock = Date()
        let windows = Bench.windows(seconds: seconds)
        var prints: [[Float]] = []
        if words != nil {
            _ = progress("Voice prints", 0.96)
            let printer = VoicePrinter(threads: threads)
            for w in windows {
                let a = Int(w[0] * Double(Audio.rate)), b = Int(w[1] * Double(Audio.rate))
                prints.append(printer.print(Audio.normalize(audio[a..<b])))
            }
        }
        let result = BenchResult(device: "iPad", model: Models.asrName, threads: threads, audio_seconds: seconds,
                                 load_seconds: load, words_seconds: wordsTime,
                                 prints_seconds: Date().timeIntervalSince(clock), background: background,
                                 finished: words != nil, words: words ?? [], print_windows: windows, prints: prints,
                                 when: Stamp.local(Date()))
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(result).write(to: folder.appendingPathComponent("bench-ipad-t\(threads).json"), options: .atomic)
        return result
    }

    static func load(_ folder: URL) -> [BenchResult] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("bench-ipad-") }
            .compactMap { try? JSONDecoder().decode(BenchResult.self, from: Data(contentsOf: $0)) }
            .sorted { $0.threads < $1.threads }
    }
}
