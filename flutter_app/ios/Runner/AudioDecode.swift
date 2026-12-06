// The system's audio decoder for "Transcribe a file…" and "Add 2nd recording…" (lib/ui/decoder.dart):
// any recording AVFoundation reads (m4a, mp3, aac, wav, flac, caf, mp4) as raw 16 kHz mono 16-bit
// little-endian samples. The same file is in ios/Runner and macos/Runner.
import AVFoundation
#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif

enum AudioDecode {
  static func register(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "meeting_recorder/decode", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "decode", let args = call.arguments as? [String: Any],
            let source = args["source"] as? String, let out = args["out"] as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          try decode(source: source, out: out)
          DispatchQueue.main.async { result(nil) }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "decode", message: "The system could not read the recording: \(error.localizedDescription)", details: nil))
          }
        }
      }
    }
    channels.append(channel)
  }

  private static var channels: [FlutterMethodChannel] = []

  struct Failure: LocalizedError {
    let errorDescription: String?
  }

  static func decode(source: String, out: String) throws {
    let asset = AVURLAsset(url: URL(fileURLWithPath: source))
    guard let track = asset.tracks(withMediaType: .audio).first else { throw Failure(errorDescription: "no sound in it") }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVSampleRateKey: 16000,
      AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 16,
      AVLinearPCMIsFloatKey: false,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ])
    output.alwaysCopiesSampleData = false
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? Failure(errorDescription: "it cannot be opened") }
    FileManager.default.createFile(atPath: out, contents: nil)
    let file = try FileHandle(forWritingTo: URL(fileURLWithPath: out))
    defer { try? file.close() }
    while let sample = output.copyNextSampleBuffer() {
      guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
      let length = CMBlockBufferGetDataLength(block)
      var data = Data(count: length)
      let status = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
      if status != kCMBlockBufferNoErr { throw Failure(errorDescription: "it could not be read to the end") }
      file.write(data)
    }
    if reader.status == .failed { throw reader.error ?? Failure(errorDescription: "it could not be read to the end") }
  }
}
