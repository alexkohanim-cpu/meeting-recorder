import BackgroundTasks
import Flutter
import UIKit

/// iPadOS 26 continued-processing tasks for the Flutter app: a transcription keeps running when you
/// switch apps, and iPadOS shows its progress. Dart calls begin / progress / end on the
/// "meeting_recorder/background" channel and hears "expired" if iPadOS stops it early.
final class BackgroundWork: NSObject {
  static let shared = BackgroundWork()
  private var channel: FlutterMethodChannel?
  private var task: AnyObject?  // BGContinuedProcessingTask, while one runs
  private var fraction = 0.0
  private var stage = ""
  private let prefix = "com.alexkohanim.meetingRecorder.transcribe."

  func attach(_ messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "meeting_recorder/background", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "begin":
        result(self.begin(title: args["title"] as? String ?? "Transcribing", subtitle: args["subtitle"] as? String ?? ""))
      case "progress":
        self.progress(args["fraction"] as? Double ?? 0, stage: args["stage"] as? String ?? "")
        result(nil)
      case "end":
        self.end(success: args["success"] as? Bool ?? true)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    channel = ch
  }

  private func begin(title: String, subtitle: String) -> String {
    guard #available(iOS 26.0, *) else { return "unavailable: needs iPadOS 26" }
    fraction = 0
    stage = ""
    let id = prefix + String(UUID().uuidString.prefix(8))
    BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] launched in
      guard let continued = launched as? BGContinuedProcessingTask else {
        launched.setTaskCompleted(success: false)
        return
      }
      guard let self else {
        continued.setTaskCompleted(success: false)
        return
      }
      continued.progress.totalUnitCount = 1000
      continued.progress.completedUnitCount = Int64(self.fraction * 1000)
      continued.expirationHandler = { [weak self] in
        self?.task = nil
        self?.channel?.invokeMethod("expired", arguments: nil)
      }
      self.task = continued
    }
    let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: subtitle)
    request.strategy = .fail
    do {
      try BGTaskScheduler.shared.submit(request)
      return "ok"
    } catch {
      return "refused: \(error.localizedDescription)"
    }
  }

  private func progress(_ f: Double, stage newStage: String) {
    fraction = min(max(f, 0), 1)
    guard #available(iOS 26.0, *), let continued = task as? BGContinuedProcessingTask else { return }
    continued.progress.completedUnitCount = Int64(fraction * 1000)
    if !newStage.isEmpty && newStage != stage {
      stage = newStage
      continued.updateTitle(continued.title, subtitle: newStage)
    }
  }

  private func end(success: Bool) {
    if #available(iOS 26.0, *), let continued = task as? BGContinuedProcessingTask {
      continued.progress.completedUnitCount = continued.progress.totalUnitCount
      continued.setTaskCompleted(success: success)
    }
    task = nil
  }
}
