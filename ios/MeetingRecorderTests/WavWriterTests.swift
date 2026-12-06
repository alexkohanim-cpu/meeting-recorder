import XCTest
@testable import MeetingRecorder

final class WavWriterTests: XCTestCase {
    private func temp(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }

    private func u32(_ d: Data, _ at: Int) -> UInt32 {
        d[at..<at + 4].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
    }

    func testClosedFileHasCorrectHeader() throws {
        let url = temp("a.wav")
        let w = try WavWriter(url: url)
        try w.append([Int16](repeating: 1000, count: 24000))
        try w.close()
        let d = try Data(contentsOf: url)
        XCTAssertEqual(d.count, 44 + 48000)
        XCTAssertEqual(d.prefix(4), Data("RIFF".utf8))
        XCTAssertEqual(u32(d, 4), 36 + 48000)
        XCTAssertEqual(u32(d, 24), 16000)
        XCTAssertEqual(u32(d, 40), 48000)
        XCTAssertEqual(w.seconds, 1.5, accuracy: 0.001)
    }

    func testHeaderIsCurrentWhileRecording() throws {
        let url = temp("b.wav")
        let w = try WavWriter(url: url)
        try w.append([Int16](repeating: 0, count: 16000 * 6))   // past the 5-second header refresh
        let d = try Data(contentsOf: url)
        XCTAssertEqual(u32(d, 40), UInt32(16000 * 6 * 2))
        try w.close()
    }

    func testRepairAfterCrash() throws {
        let url = temp("c.wav")
        var d = WavWriter.header(dataBytes: 0, rate: 16000)
        d.append(Data(count: 32000 + 1))   // one second plus a half sample, header never updated
        try d.write(to: url)
        let seconds = try WavWriter.repair(url)
        XCTAssertEqual(seconds, 1.0, accuracy: 0.001)
        let fixed = try Data(contentsOf: url)
        XCTAssertEqual(fixed.count, 44 + 32000)
        XCTAssertEqual(u32(fixed, 40), 32000)
    }

    func testMeetingInfoTimesMatchTheDesktopFormat() throws {
        let date = Date(timeIntervalSince1970: 1_765_000_000)
        let info = MeetingInfo.new(started: date)
        XCTAssertEqual(info.started.count, 19)              // 2025-12-06T05:46:40, no offset
        XCTAssertFalse(info.started.contains("Z"))
        XCTAssertTrue(info.started_utc.hasSuffix("Z"))
        XCTAssertEqual(info.startDate.timeIntervalSince1970, 1_765_000_000, accuracy: 1)
        let back = try JSONDecoder().decode(MeetingInfo.self, from: JSONEncoder().encode(info))
        XCTAssertEqual(back, info)
    }
}
