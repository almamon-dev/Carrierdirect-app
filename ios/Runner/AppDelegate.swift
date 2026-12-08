import Flutter
import UIKit
import GoogleMaps

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if let apiKey = (Bundle.main.object(forInfoDictionaryKey: "GMSApiKey") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
       !apiKey.isEmpty {
      GMSServices.provideAPIKey(apiKey)
    } else if let envKey = ProcessInfo.processInfo.environment["GOOGLE_MAPS_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !envKey.isEmpty {
      GMSServices.provideAPIKey(envKey)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
