import BackgroundTasks
import Foundation
import Observation
import UIKit

/// Runs a transcription as an iPadOS 26 continued-processing task: it keeps going when you switch
/// to another app, with its progress shown by the system. Older systems run it in the foreground.
@MainActor @Observable
final class TranscribeJobs {
    private(set) var running: String?     // the recording's folder name
    private(set) var stage = ""
    private(set) var fraction = 0.0
    private(set) var how = ""
    var message: String?
    private(set) var results: [String: [BenchResult]] = [:]
    private let prefix = "com.alexkohanim.MeetingRecorder.transcribe."

    func results(for r: Recording) -> [BenchResult] {
        if let cached = results[r.id] { return cached }
        let loaded = Bench.load(r.folder)
        results[r.id] = loaded
        return loaded
    }

    func start(_ r: Recording, threads: Int) {
        guard running == nil else { return }
        message = nil
        if !Models.missing.isEmpty {
            message = TranscribeError.missingModels(Models.missing).localizedDescription
            return
        }
        running = r.id
        stage = "Starting"
        fraction = 0
        if #available(iOS 26.0, *) {
            let id = prefix + String(UUID().uuidString.prefix(8))
            let folder = r.folder, title = r.displayTitle
            BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { [weak self] task in
                guard let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self?.work(folder: folder, id: r.id, threads: threads, task: task)
            }
            let request = BGContinuedProcessingTaskRequest(identifier: id, title: "Transcribing", subtitle: title)
            request.strategy = .fail
            do {
                try BGTaskScheduler.shared.submit(request)
                how = "background task"
                return
            } catch {
                message = "iPadOS would not start a background task (\(error.localizedDescription)); transcribing with the app open."
            }
        }
        how = "foreground"
        let folder = r.folder
        let id = r.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.work(folder: folder, id: id, threads: threads, task: nil)
        }
    }

    /// Runs on a background queue.
    nonisolated private func work(folder: URL, id: String, threads: Int, task: AnyObject?) {
        let cancelled = Flag()
        var progress: Progress?
        if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
            task.expirationHandler = { cancelled.set() }
            task.progress.totalUnitCount = 1000
            progress = task.progress
        }
        let label = task == nil ? "foreground" : "background task"
        var outcome: Result<BenchResult, Error>
        do {
            let r = try Bench.run(folder, threads: threads, background: label) { stage, f in
                progress?.completedUnitCount = Int64(f * 1000)
                Task { @MainActor [weak self] in
                    self?.stage = stage
                    self?.fraction = f
                }
                return !cancelled.isSet
            }
            outcome = .success(r)
        } catch {
            outcome = .failure(error)
        }
        if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
            task.setTaskCompleted(success: (try? outcome.get())?.finished ?? false)
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.running = nil
            switch outcome {
            case .success(let r):
                self.results[id] = nil
                self.message = r.finished ? nil : "iPadOS stopped the transcription before the end."
            case .failure(let e):
                self.message = e.localizedDescription
            }
        }
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
