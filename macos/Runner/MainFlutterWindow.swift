import Cocoa
import FlutterMacOS
import UserNotifications

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let channel = FlutterMethodChannel(
      name: "com.xygodcyx.your_cinema/native",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "requestNotificationPermission":
        UNUserNotificationCenter.current().requestAuthorization(
          options: [.alert, .sound, .badge]
        ) { granted, _ in
          DispatchQueue.main.async {
            result(granted)
          }
        }
      case "showNotification":
        let args = call.arguments as? [String: Any]
        let id = args?["id"] as? Int ?? Int(Date().timeIntervalSince1970)
        let title = args?["title"] as? String ?? "Your Cinema"
        let body = args?["body"] as? String ?? ""
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(
          identifier: "your_cinema_\(id)",
          content: content,
          trigger: nil
        )
        UNUserNotificationCenter.current().add(req) { error in
          DispatchQueue.main.async {
            result(error == nil)
          }
        }
      case "getAppInfo":
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        result([
          "version": version,
          "buildNumber": buildNumber,
          "abis": [arch],
        ])
      case "installUpdatePackage":
        let args = call.arguments as? [String: Any]
        let path = args?["path"] as? String ?? ""
        if path.isEmpty || !FileManager.default.fileExists(atPath: path) {
          result("failed")
        } else {
          let opened = NSWorkspace.shared.open(URL(fileURLWithPath: path))
          result(opened ? "started" : "failed")
        }
      case "openUrl":
        let args = call.arguments as? [String: Any]
        let rawUrl = args?["url"] as? String ?? ""
        if let u = URL(string: rawUrl), !rawUrl.isEmpty {
          result(NSWorkspace.shared.open(u))
        } else {
          result(false)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}
