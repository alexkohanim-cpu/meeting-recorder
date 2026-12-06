import AVFoundation
import Observation
import UIKit

@MainActor @Observable
final class Recorder {
    enum State { case idle, recording, paused }
    private(set) var state = State.idle
    private(set) var seconds: Double = 0
    private(set) var level: Float = 0          // 0...1 for the meter
    private(set) var folder: URL?
    var note: String?                          // what is happening, in plain words
    private var info: MeetingInfo?
    private var userPaused = false
    /// Microphones iPadOS offers now (built-in, USB-C, headset); nil choice = iPadOS decides.
    private(set) var inputs: [AVAudioSessionPortDescription] = []
    private(set) var chosenInput: String? = UserDefaults.standard.string(forKey: "input")
    private var routeObserver: NSObjectProtocol?

    /// Record alongside other apps: a presentation, a video or music playing does not stop the recording.
    static func prepareSession() throws {
        try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default,
                                                        options: [.defaultToSpeaker, .mixWithOthers])
    }

    init() {
        try? Self.prepareSession()
        refreshInputs()
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshInputs() }
        }
    }

    func refreshInputs() {
        let session = AVAudioSession.sharedInstance()
        inputs = session.availableInputs ?? []
        if let uid = chosenInput, let port = inputs.first(where: { $0.uid == uid }),
           session.preferredInput?.uid != uid {
            try? session.setPreferredInput(port)
        }
    }

    func choose(input uid: String?) {
        chosenInput = uid
        UserDefaults.standard.set(uid, forKey: "input")
        let port = inputs.first { $0.uid == uid }
        try? AVAudioSession.sharedInstance().setPreferredInput(port)
    }

    var currentInputName: String {
        AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "microphone"
    }
    private let capture = Capture()
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    func start(store: RecordingStore) async {
        guard state == .idle else { return }
        note = nil
        guard await AVAudioApplication.requestRecordPermission() else {
            note = "Meeting Recorder may not use the microphone. Turn it on in Settings › Apps › Meeting Recorder."
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try Self.prepareSession()
            refreshInputs()
            try session.setActive(true)
            let started = Date()
            let folder = try store.newFolder(started: started)
            let info = MeetingInfo.new(started: started)
            try store.save(info, in: folder)
            let writer = try WavWriter(url: folder.appendingPathComponent("audio.wav"), sampleRate: Int(Capture.rate))
            capture.onLevel = { [weak self] rms in
                let db = 20 * log10(max(rms, 1e-6))
                let v = min(max((db + 60) / 60, 0), 1)
                Task { @MainActor in self?.level = v }
            }
            capture.onError = { [weak self] message in Task { @MainActor in self?.note = message } }
            try capture.start(writer: writer)
            self.folder = folder
            self.info = info
            state = .recording
            userPaused = false
            seconds = 0
            note = "Recording from the \(capture.inputName). It carries on with the screen locked."
            watch()
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            store.reload()
        } catch {
            note = "Could not start recording: \(error.localizedDescription)"
            _ = capture.stop()
            try? AVAudioSession.sharedInstance().setActive(false)
        }
    }

    func pause() {
        guard state == .recording else { return }
        capture.pause()
        userPaused = true
        state = .paused
        level = 0
        note = "Paused. Nothing is recorded until you press Resume."
    }

    func resume() {
        guard state == .paused else { return }
        do {
            try capture.restart()
            userPaused = false
            state = .recording
            note = "Recording from the \(capture.inputName)."
        } catch {
            note = "Could not resume: \(error.localizedDescription)"
        }
    }

    func stop(store: RecordingStore) {
        guard state != .idle, let folder, var info else { return }
        timer?.invalidate()
        timer = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        info.seconds = capture.stop()
        info.finished = true
        try? store.save(info, in: folder)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        state = .idle
        level = 0
        seconds = info.seconds
        note = "Saved \(clock(info.seconds))."
        self.folder = nil
        self.info = nil
        store.reload()
    }

    private func tick() {
        seconds = capture.seconds
    }

    private func watch() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                            queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            let began = AVAudioSession.InterruptionType(rawValue: raw) == .began
            MainActor.assumeIsolated { self?.interrupted(began: began) }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.microphoneChanged() }
        })
        observers.append(center.addObserver(forName: UIApplication.willTerminateNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeOnQuit() }
        })
    }

    private func interrupted(began: Bool) {
        if began {
            guard state == .recording else { return }
            state = .paused
            level = 0
            note = "Paused: a call or another app took the microphone. Recording carries on when it ends."
        } else if state == .paused && !userPaused {
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                try capture.restart()
                state = .recording
                note = "Recording again after the interruption."
            } catch {
                note = "Could not carry on after the interruption. Press Resume."
                userPaused = true
            }
        }
    }

    private func microphoneChanged() {
        guard state == .recording else { return }
        do {
            try capture.restart()
            note = "Now recording from the \(capture.inputName)."
        } catch {
            state = .paused
            userPaused = true
            note = "The microphone changed and recording paused: \(error.localizedDescription) Press Resume."
        }
    }

    private func closeOnQuit() {
        guard state != .idle, let folder, var info else { return }
        info.seconds = capture.stop()
        info.finished = true
        if let data = try? JSONEncoder().encode(info) {
            try? data.write(to: folder.appendingPathComponent("meeting.json"), options: .atomic)
        }
    }
}
