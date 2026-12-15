import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let accessibility = FlutterMethodChannel(
      name: "pulse/accessibility",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    accessibility.setMethodCallHandler { call, result in
      guard call.method == "isVoiceOverEnabled" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(NSWorkspace.shared.isVoiceOverEnabled)
    }

    super.awakeFromNib()
  }
}
