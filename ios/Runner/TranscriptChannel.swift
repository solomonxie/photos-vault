import AVFoundation
import Flutter
import Speech

/// On-device speech to text for a video's audio (SpeechAnalyzer, iOS 26+).
/// Returns timed phrases; nothing leaves the phone.
enum TranscriptChannel {
  static let name = "byo.photos/transcript"

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: name, binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "available":
        if #available(iOS 26.0, *) {
          result(SpeechTranscriber.isAvailable)
        } else {
          result(false)
        }
      case "transcribe":
        guard #available(iOS 26.0, *),
          let args = call.arguments as? [String: Any],
          let path = args["path"] as? String
        else {
          result(FlutterError(code: "unsupported", message: nil, details: nil))
          return
        }
        let locale = args["locale"] as? String
        Task {
          do {
            try await Engine.run(path: path, localeId: locale) { line in
              DispatchQueue.main.async { channel.invokeMethod("line", arguments: line) }
            }
            DispatchQueue.main.async { result(nil) }
          } catch {
            DispatchQueue.main.async {
              result(FlutterError(code: "failed", message: "\(error)", details: nil))
            }
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  @available(iOS 26.0, *)
  private enum Engine {
    struct Unsupported: Error {}

    static func run(
      path: String, localeId: String?, onLine: @escaping ([String: Any]) -> Void
    ) async throws {
      let wanted = Locale(identifier: localeId ?? Locale.current.identifier)
      guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
        throw Unsupported()
      }
      let transcriber = SpeechTranscriber(
        locale: locale,
        transcriptionOptions: [],
        reportingOptions: [],
        attributeOptions: [.audioTimeRange]
      )
      if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
        try await request.downloadAndInstall()
      }
      var extracted: URL?
      defer { if let u = extracted { try? FileManager.default.removeItem(at: u) } }
      let file: AVAudioFile
      if let direct = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) {
        file = direct
      } else {
        let url = try await extractAudio(path)
        extracted = url
        file = try AVAudioFile(forReading: url)
      }
      let analyzer = SpeechAnalyzer(modules: [transcriber])
      let collected = Task {
        for try await item in transcriber.results {
          let text = String(item.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
          if text.isEmpty { continue }
          onLine([
            "start": item.range.start.seconds,
            "end": item.range.end.seconds,
            "text": text,
          ])
        }
      }
      if let last = try await analyzer.analyzeSequence(from: file) {
        try await analyzer.finalizeAndFinish(through: last)
      } else {
        await analyzer.cancelAndFinishNow()
      }
      try await collected.value
    }

    static func extractAudio(_ path: String) async throws -> URL {
      let out = FileManager.default.temporaryDirectory
        .appendingPathComponent("transcript-\(UUID().uuidString).m4a")
      let asset = AVURLAsset(url: URL(fileURLWithPath: path))
      guard let session = AVAssetExportSession(
        asset: asset,
        presetName: AVAssetExportPresetAppleM4A
      ) else { throw Unsupported() }
      try await session.export(to: out, as: .m4a)
      return out
    }
  }
}
