import AVFoundation

enum CaptureError: LocalizedError {
    case noMicrophone, noConverter
    var errorDescription: String? {
        switch self {
        case .noMicrophone: return "No microphone is available."
        case .noConverter: return "The microphone's sound format is not supported."
        }
    }
}

/// Microphone to 16 kHz mono 16-bit samples (what the desktop engine uses) written to a WavWriter.
/// The tap runs on the audio thread; writes go to a serial queue; reports arrive on any thread.
final class Capture: @unchecked Sendable {
    static let rate = 16000.0
    private let engine = AVAudioEngine()
    private let io = DispatchQueue(label: "meeting-recorder.capture")
    private var writer: WavWriter?
    var onLevel: ((Float) -> Void)?
    var onError: ((String) -> Void)?

    var seconds: Double { io.sync { writer?.seconds ?? 0 } }

    func start(writer: WavWriter) throws {
        io.sync { self.writer = writer }
        try installTap()
        engine.prepare()
        try engine.start()
    }

    /// After a call, Siri or a microphone change: take the input's current format again and carry on.
    func restart() throws {
        engine.stop()
        try installTap()
        engine.prepare()
        try engine.start()
    }

    func pause() { engine.pause() }
    func resume() throws { try engine.start() }

    /// Stop and close the file. Returns the recording's length in seconds.
    func stop() -> Double {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        return io.sync {
            try? writer?.close()
            let s = writer?.seconds ?? 0
            writer = nil
            return s
        }
    }

    var inputName: String {
        AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "microphone"
    }

    private func installTap() throws {
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noMicrophone }
        guard let downsampler = Downsampler(from: format) else { throw CaptureError.noConverter }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.take(buffer, downsampler)
        }
    }

    private func take(_ buffer: AVAudioPCMBuffer, _ downsampler: Downsampler) {
        let samples = downsampler.convert(buffer)
        guard !samples.isEmpty else { return }
        var sum: Float = 0
        for s in samples {
            let f = Float(s) / 32768
            sum += f * f
        }
        onLevel?((sum / Float(samples.count)).squareRoot())
        io.async { [weak self] in
            guard let self, let writer = self.writer else { return }
            do { try writer.append(samples) } catch { self.onError?("Could not save the audio: \(error.localizedDescription)") }
        }
    }
}

/// Any microphone format to 16 kHz mono 16-bit, one buffer at a time, keeping the resampler's
/// history between buffers so there are no clicks at the joins.
final class Downsampler {
    let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Capture.rate, channels: 1, interleaved: true)!
    private let converter: AVAudioConverter

    init?(from format: AVAudioFormat) {
        guard let c = AVAudioConverter(from: format, to: target) else { return nil }
        if format.channelCount > 1 { c.channelMap = [0] }   // mono: take the first channel
        converter = c
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        let room = AVAudioFrameCount(Double(buffer.frameLength) * Capture.rate / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: room) else { return [] }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if fed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = out.int16ChannelData, out.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: channel[0], count: Int(out.frameLength)))
    }
}
