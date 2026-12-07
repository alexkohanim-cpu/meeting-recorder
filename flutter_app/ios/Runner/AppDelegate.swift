import AuthenticationServices
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BackgroundWork") {
      BackgroundWork.shared.attach(registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AudioDecode") {
      AudioDecode.register(registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WebAuth") {
      WebAuth.shared.attach(registrar.messenger())
    }
  }
}

/// OneDrive sign-in (lib/sync/web_auth.dart): Apple's sign-in sheet opens the page and hands back
/// the address Microsoft redirects to (the app's own URL scheme).
final class WebAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
  static let shared = WebAuth()
  private var session: ASWebAuthenticationSession?

  func attach(_ messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "meeting_recorder/web_auth", binaryMessenger: messenger).setMethodCallHandler {
      [weak self] call, result in
      guard call.method == "authenticate", let args = call.arguments as? [String: String],
        let url = URL(string: args["url"] ?? ""), let scheme = args["scheme"]
      else { return result(FlutterMethodNotImplemented) }
      let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { back, error in
        if let back = back {
          result(back.absoluteString)
        } else {
          result(FlutterError(code: "cancelled", message: error?.localizedDescription ?? "Sign-in was cancelled.", details: nil))
        }
        self?.session = nil
      }
      session.presentationContextProvider = self
      session.prefersEphemeralWebBrowserSession = false
      self?.session = session
      session.start()
    }
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
  }
}
