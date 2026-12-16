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
    let updates = FlutterMethodChannel(
      name: "pulse/ios_updates",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    updates.setMethodCallHandler { call, result in
      guard call.method == "installedBuild" else {
        result(FlutterMethodNotImplemented)
        return
      }
      // Only test IPAs prepared by Pulse Deploy have a channel and signing deadline.
      guard let info = Bundle.main.infoDictionary,
            let channel = info["PulseUpdateChannel"] as? String,
            let expires = info["PulseSigningExpiry"] as? Int,
            let version = info["CFBundleShortVersionString"] as? String,
            let build = info["CFBundleVersion"] as? String,
            let bundle = Bundle.main.bundleIdentifier else {
        result(nil)
        return
      }
      result(["channel": channel, "bundle": bundle, "version": version,
              "build": build, "expires": expires] as [String: Any])
    }
  }
}
