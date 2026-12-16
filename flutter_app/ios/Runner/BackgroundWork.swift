import BackgroundTasks
import Flutter
import UIKit

/// iPadOS 26 continued-processing tasks for the Flutter app: a transcription keeps running when you
/// switch apps, and iPadOS shows its progress. Dart calls begin / progress / end on the
/// "meeting_recorder/background" channel and hears "expired" if iPadOS stops it early.
final class BackgroundWork: NSObject {
  static let shared = BackgroundWork()
  private var channel: FlutterMethodChannel?
  // Native callbacks and Flutter calls are serialized on the main queue.
  private final class Job {
    var task: AnyObject?
    var fraction = 0.0
    var stage = ""
    var identifier = ""
    var result: Bool?
  }
  private var jobs = [String: Job]()
  private let prefix = "com.alexkohanim.meetingRecorder.transcribe."

  func attach(_ messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "meeting_recorder/background", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      let args = call.arguments as? [String: Any] ?? [:]
      guard let key = args["id"] as? String else { return result(nil) }
      switch call.method {
      case "begin":
        result(self.begin(key, title: args["title"] as? String ?? "Transcribing", subtitle: args["subtitle"] as? String ?? ""))
      case "progress":
        self.progress(key, args["fraction"] as? Double ?? 0, stage: args["stage"] as? String ?? "")
        result(nil)
      case "end":
        self.end(key, success: args["success"] as? Bool ?? true)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    channel = ch
  }

  private func begin(_ key: String, title: String, subtitle: String) -> String {
    guard #available(iOS 26.0, *) else { return "unavailable" }
    guard jobs[key] == nil else { return "duplicate" }
    let job = Job()
    let id = prefix + UUID().uuidString
    job.identifier = id
    let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) {
      [weak self, job] launched in
      guard let self, let task = launched as? BGContinuedProcessingTask else {
        launched.setTaskCompleted(success: false)
        return
      }
      // A short job may have finished before iOS delivered its task.
      if let result = job.result {
        task.setTaskCompleted(success: result)
        return
      }
      guard self.jobs[key] === job else {
        task.setTaskCompleted(success: false)
        return
      }
      NSLog("Recorder background job %@ started", key)
      job.task = task
      task.progress.totalUnitCount = 1000
      task.progress.completedUnitCount = Int64(job.fraction * 1000)
      task.expirationHandler = { [weak self, weak job] in
        DispatchQueue.main.async {
          guard let self, let job, self.jobs[key] === job else { return }
          NSLog("Recorder background job %@ expired", key)
          self.end(key, success: false)
          self.channel?.invokeMethod("expired", arguments: key)
        }
      }
    }
    guard registered else { return "refused" }
    jobs[key] = job
    let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: subtitle)
    request.strategy = .fail
    do {
      try BGTaskScheduler.shared.submit(request)
      return "ok"
    } catch {
      NSLog("Recorder background job %@ refused", key)
      jobs.removeValue(forKey: key)
      return "refused"
    }
  }

  private func progress(_ key: String, _ fraction: Double, stage: String) {
    guard let job = jobs[key], fraction.isFinite else { return }
    job.fraction = min(max(fraction, 0), 1)
    guard #available(iOS 26.0, *), let task = job.task as? BGContinuedProcessingTask else { return }
    task.progress.completedUnitCount = Int64(job.fraction * 1000)
    if !stage.isEmpty && stage != job.stage {
      job.stage = stage
      task.updateTitle(task.title, subtitle: stage)
    }
  }

  private func end(_ key: String, success: Bool) {
    guard let job = jobs.removeValue(forKey: key) else { return }
    job.result = success
    NSLog("Recorder background job %@ ended (%@)", key, success ? "success" : "interrupted")
    if #available(iOS 26.0, *), job.task == nil {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: job.identifier)
    }
    if #available(iOS 26.0, *), let task = job.task as? BGContinuedProcessingTask {
      task.expirationHandler = nil
      if success { task.progress.completedUnitCount = task.progress.totalUnitCount }
      task.setTaskCompleted(success: success)
      job.task = nil
      job.stage = ""
    }
  }
}
