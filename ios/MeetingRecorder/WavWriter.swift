import Foundation

/// A 16-bit mono WAV file that stays playable while it is written: the header's sizes are
/// rewritten every few seconds, so a crash or a killed app loses at most those seconds.
final class WavWriter {
    let url: URL
    let sampleRate: Int
    private let handle: FileHandle
    private(set) var frames: Int64 = 0
    private var sinceHeader = 0
    private var closed = false

    init(url: URL, sampleRate: Int = 16000) throws {
        self.url = url
        self.sampleRate = sampleRate
        guard FileManager.default.createFile(atPath: url.path,
                                             contents: WavWriter.header(dataBytes: 0, rate: sampleRate)) else {
            throw CocoaError(.fileWriteUnknown)
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    var seconds: Double { Double(frames) / Double(sampleRate) }

    static func header(dataBytes: UInt32, rate: Int) -> Data {
        var d = Data()
        func text(_ s: String) { d.append(contentsOf: Array(s.utf8)) }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        text("RIFF"); u32(36 &+ dataBytes); text("WAVE")
        text("fmt "); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        text("data"); u32(dataBytes)
        return d
    }

    func append(_ samples: [Int16]) throws {
        guard !closed, !samples.isEmpty else { return }
        let data = samples.map { $0.littleEndian }.withUnsafeBufferPointer { Data(buffer: $0) }
        try handle.write(contentsOf: data)
        frames += Int64(samples.count)
        sinceHeader += samples.count
        if sinceHeader >= sampleRate * 5 {
            try writeHeader()
            sinceHeader = 0
        }
    }

    private func writeHeader() throws {
        let bytes = UInt32(clamping: frames * 2)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: WavWriter.header(dataBytes: bytes, rate: sampleRate))
        try handle.seekToEnd()
        try handle.synchronize()
    }

    func close() throws {
        guard !closed else { return }
        closed = true
        try writeHeader()
        try handle.close()
    }

    /// Fix the header of a WAV left behind by a crash, from the file's length. Returns its seconds.
    @discardableResult
    static func repair(_ url: URL) throws -> Double {
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size >= 44 else { return 0 }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 44) ?? Data()
        var rate = 16000
        if head.count == 44, head.prefix(4) == Data("RIFF".utf8) {
            let r = head[24..<28].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
            if r >= 8000 && r <= 192000 { rate = Int(r) }
        }
        let dataBytes = (size - 44) / 2 * 2
        if dataBytes + 44 != size { try handle.truncate(atOffset: UInt64(dataBytes + 44)) }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header(dataBytes: UInt32(clamping: dataBytes), rate: rate))
        return Double(dataBytes) / Double(rate * 2)
    }
}
