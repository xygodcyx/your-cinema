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
          result(Self.installMacUpdate(packagePath: path))
        }
      case "setFullscreen":
        let args = call.arguments as? [String: Any]
        let enabled = args?["enabled"] as? Bool ?? false
        DispatchQueue.main.async {
          let isCurrentlyFull = self.styleMask.contains(.fullScreen)
          if isCurrentlyFull != enabled {
            self.toggleFullScreen(nil)
          }
          result(true)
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

  /// macOS 端内热更新：
  /// - 若当前 `.app` 位于可写目录（如 `/Applications/Your Cinema.app`），拉起独立后台脚本等待本进程退出后
  ///   静默挂载 DMG / 解压 ZIP、原子覆盖当前 `.app`、清除 quarantine 并自动重新启动；
  /// - 若位于只读 DMG 或调试目录，则优雅回退打开安装包供用户手动拖入 Applications。
  private static func installMacUpdate(packagePath: String) -> String {
    let fm = FileManager.default
    let bundlePath = Bundle.main.bundlePath
    let parentDir = (bundlePath as NSString).deletingLastPathComponent
    let lowerPkg = packagePath.lowercased()
    let isSupportedArchive = lowerPkg.hasSuffix(".dmg") || lowerPkg.hasSuffix(".zip")
    let isDevBuild = bundlePath.contains("/Build/Products/")
    let isReadOnlyVolume = bundlePath.hasPrefix("/Volumes/")

    if isSupportedArchive &&
      bundlePath.hasSuffix(".app") &&
      !isDevBuild &&
      !isReadOnlyVolume &&
      fm.isWritableFile(atPath: parentDir) {
      let currentPid = ProcessInfo.processInfo.processIdentifier
      let scriptPath = (NSTemporaryDirectory() as NSString)
        .appendingPathComponent("your_cinema_apply_update_\(currentPid).sh")

      let script = """
      #!/bin/sh
      set -e
      PID="$1"
      PKG="$2"
      TARGET_APP="$3"
      SELF_SCRIPT="$4"
      STAGE_DIR="$(mktemp -d /tmp/yc_upd.XXXXXX)"
      MNT_DIR="$STAGE_DIR/mnt"
      mkdir -p "$MNT_DIR"

      cleanup() {
        hdiutil detach "$MNT_DIR" -quiet 2>/dev/null || true
        rm -rf "$STAGE_DIR" "$SELF_SCRIPT" 2>/dev/null || true
      }
      trap cleanup EXIT

      i=0
      while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 60 ]; do
        sleep 0.25
        i=$((i + 1))
      done

      case "$PKG" in
        *.dmg|*.DMG)
          hdiutil attach "$PKG" -nobrowse -readonly -quiet -mountpoint "$MNT_DIR"
          NEW_APP="$(find "$MNT_DIR" -maxdepth 2 -name '*.app' | head -n 1)"
          ;;
        *.zip|*.ZIP)
          ditto -x -k "$PKG" "$STAGE_DIR/unzipped"
          NEW_APP="$(find "$STAGE_DIR/unzipped" -maxdepth 2 -name '*.app' | head -n 1)"
          ;;
        *)
          exit 1
          ;;
      esac

      if [ -z "$NEW_APP" ] || [ ! -d "$NEW_APP" ]; then
        open "$PKG"
        exit 1
      fi

      TMP_TARGET="${TARGET_APP}.new"
      rm -rf "$TMP_TARGET"
      ditto "$NEW_APP" "$TMP_TARGET"
      xattr -dr com.apple.quarantine "$TMP_TARGET" 2>/dev/null || true
      rm -rf "$TARGET_APP"
      mv "$TMP_TARGET" "$TARGET_APP"
      open -n "$TARGET_APP"
      """

      do {
        try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [scriptPath, "\(currentPid)", packagePath, bundlePath, scriptPath]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
          NSApp.terminate(nil)
        }
        return "restarting"
      } catch {
        // 静默覆盖启动失败时回退打开安装包
      }
    }

    let opened = NSWorkspace.shared.open(URL(fileURLWithPath: packagePath))
    return opened ? "started" : "failed"
  }
}
