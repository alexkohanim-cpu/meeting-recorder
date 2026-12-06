import Foundation
import Observation

/// meeting.json beside audio.wav. The desktop app's inbox.py reads it; keep the two in step.
struct MeetingInfo: Codable, Hashable {
    var format = "meeting-recorder.recording"
    var format_version = 1
    var title: String
    var started: String       // local wall-clock time without an offset, as the desktop app writes it
    var started_utc: String
    var seconds: Double
    var finished: Bool
    var device: String
    var app_version: String

    static func new(started: Date) -> MeetingInfo {
        MeetingInfo(title: "", started: Stamp.local(started), started_utc: Stamp.utc(started), seconds: 0,
                    finished: false, device: "iPad",
                    app_version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")
    }

    var startDate: Date { Stamp.parseUTC(started_utc) ?? Stamp.parseLocal(started) ?? .distantPast }
}

enum Stamp {
    private static func formatter(_ format: String, utc: Bool = false) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = utc ? TimeZone(identifier: "UTC") : .current
        f.dateFormat = format
        return f
    }
    static let localFormat = formatter("yyyy-MM-dd'T'HH:mm:ss")
    static let folderFormat = formatter("yyyy-MM-dd_HHmmss")
    static let fileFormat = formatter("MMM d 'at' HH-mm")   // the desktop engine reads "Dec 5 at 14-30" from a file name
    static let utcFormat = formatter("yyyy-MM-dd'T'HH:mm:ss'Z'", utc: true)

    static func local(_ d: Date) -> String { localFormat.string(from: d) }
    static func utc(_ d: Date) -> String { utcFormat.string(from: d) }
    static func parseLocal(_ s: String) -> Date? { localFormat.date(from: s) }
    static func parseUTC(_ s: String) -> Date? { utcFormat.date(from: s) }
}

func clock(_ seconds: Double) -> String {
    let t = max(0, Int(seconds))
    let (h, m, s) = (t / 3600, t / 60 % 60, t % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

struct Recording: Identifiable, Hashable {
    let folder: URL
    var info: MeetingInfo
    var id: String { folder.lastPathComponent }
    var audio: URL { folder.appendingPathComponent("audio.wav") }
    var started: Date { info.startDate }
    var displayTitle: String {
        let t = info.title.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "Meeting " + started.formatted(.dateTime.month(.abbreviated).day().hour().minute()) : t
    }
}

/// Recordings live in the app's Documents folder, one folder each, visible in the Files app
/// under On My iPad › Meeting Recorder.
@MainActor @Observable
final class RecordingStore {
    private(set) var recordings: [Recording] = []
    let root: URL

    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    func reload() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        recordings = dirs.compactMap { dir in
            guard let info = Self.read(dir) else { return nil }
            return Recording(folder: dir, info: info)
        }.sorted { $0.started > $1.started }
    }

    static func read(_ folder: URL) -> MeetingInfo? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("meeting.json")) else { return nil }
        return try? JSONDecoder().decode(MeetingInfo.self, from: data)
    }

    func newFolder(started: Date) throws -> URL {
        var folder = root.appendingPathComponent(Stamp.folderFormat.string(from: started))
        var n = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = root.appendingPathComponent(Stamp.folderFormat.string(from: started) + "-\(n)")
            n += 1
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func save(_ info: MeetingInfo, in folder: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(info).write(to: folder.appendingPathComponent("meeting.json"), options: .atomic)
    }

    func rename(_ r: Recording, to title: String) {
        var info = Self.read(r.folder) ?? r.info
        info.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        try? save(info, in: r.folder)
        reload()
    }

    func delete(_ r: Recording) {
        try? FileManager.default.removeItem(at: r.folder)
        reload()
    }

    /// A recording cut short by a crash or a killed app: fix its WAV header and mark it finished.
    func recoverUnfinished() {
        reload()
        for r in recordings where !r.info.finished {
            var info = r.info
            info.seconds = (try? WavWriter.repair(r.audio)) ?? 0
            info.finished = true
            try? save(info, in: r.folder)
        }
        reload()
    }

    /// A copy named like "Weekly sync Dec 5 at 14-30.wav" for sharing: the desktop app reads the
    /// meeting's date and time from that name. A hard link, so it costs no space.
    func shareCopy(_ r: Recording) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = r.info.title.trimmingCharacters(in: .whitespaces).isEmpty ? "Meeting" : r.info.title
        let safe = base.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|")).joined(separator: "-")
        let url = dir.appendingPathComponent("\(safe) \(Stamp.fileFormat.string(from: r.started)).wav")
        try? FileManager.default.removeItem(at: url)
        if (try? FileManager.default.linkItem(at: r.audio, to: url)) == nil {
            try? FileManager.default.copyItem(at: r.audio, to: url)
        }
        return url
    }
}
