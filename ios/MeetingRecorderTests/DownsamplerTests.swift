import AVFoundation
import XCTest
@testable import MeetingRecorder

final class DownsamplerTests: XCTestCase {
    /// An iPad microphone delivers 48 kHz float in buffers; feed a 440 Hz tone, 4800 frames at a time.
    private func run(buffers: Int, channels: AVAudioChannelCount) throws -> [Int16] {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: channels)!
        let d = try XCTUnwrap(Downsampler(from: format))
        var out: [Int16] = []
        var n = 0
        for _ in 0..<buffers {
            let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
            b.frameLength = 4800
            for ch in 0..<Int(channels) {
                for i in 0..<4800 { b.floatChannelData![ch][i] = 0.5 * sin(2 * .pi * 440 * Float(n + i) / 48000) }
            }
            n += 4800
            out += d.convert(b)
        }
        return out
    }

    func testNoDriftOverTime() throws {
        // The converter holds back a fixed few milliseconds; it must not lose samples per buffer,
        // or transcript times would drift through a long meeting.
        // Losing even 11 samples a buffer would leave 2,200 missing after 200 buffers.
        for buffers in [20, 200] {
            let missing = buffers * 1600 - (try run(buffers: buffers, channels: 1).count)
            XCTAssertGreaterThanOrEqual(missing, 0)
            XCTAssertLessThan(missing, 400, "\(buffers) buffers")   // under 25 ms held back, however long
        }
    }

    func testMonoAndStereoKeepLevelWithoutClicks() throws {
        for channels: AVAudioChannelCount in [1, 2] {
            let out = try run(buffers: 20, channels: channels)
            let middle = out[4000..<28000]
            let peak = middle.map { abs(Int($0)) }.max() ?? 0
            XCTAssertEqual(Double(peak) / 32768, 0.5, accuracy: 0.05, "level kept, \(channels) channel(s)")
            // no clicks at buffer joins: neighbouring samples of a 440 Hz tone at 16 kHz differ by < 0.1
            let jump = zip(middle, middle.dropFirst()).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThan(Double(jump) / 32768, 0.1)
        }
    }
}
