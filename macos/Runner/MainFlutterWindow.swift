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
      case "restartApp":
        Self.restartMacApp { ok in
          DispatchQueue.main.async {
            result(ok)
          }
        }
      case "installUpdatePackage":
        let args = call.arguments as? [String: Any]
        let path = args?["path"] as? String ?? ""
        if path.isEmpty || !FileManager.default.fileExists(atPath: path) {
          result("failed")
        } else {
          Self.installMacUpdate(packagePath: path) { status in
            DispatchQueue.main.async {
              result(status)
            }
          }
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

  /// 以双层脱离会话（nohup 后台转交 launchd）的方式启动脚本，并等待就绪握手文件后再返回
  private static func launchDetachedHelper(
    scriptPath: String,
    args: [String],
    readyFlagPath: String,
    logPath: String,
    completion: @escaping (Bool) -> Void
  ) {
    DispatchQueue.global(qos: .userInitiated).async {
      let fm = FileManager.default
      try? fm.removeItem(atPath: readyFlagPath)

      let launcher = Process()
      launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
      launcher.arguments = [
        "-c",
        "LOG=\"$1\"; shift; nohup /bin/sh \"$@\" >> \"$LOG\" 2>&1 </dev/null &",
        "_",
        logPath,
        scriptPath,
      ] + args
      launcher.standardOutput = FileHandle.nullDevice
      launcher.standardError = FileHandle.nullDevice

      do {
        try launcher.run()
        launcher.waitUntilExit()
      } catch {
        completion(false)
        return
      }

      let deadline = Date().addingTimeInterval(3.5)
      while Date() < deadline {
        if fm.fileExists(atPath: readyFlagPath) {
          completion(true)
          return
        }
        Thread.sleep(forTimeInterval: 0.04)
      }
      completion(fm.fileExists(atPath: readyFlagPath))
    }
  }

  /// 冷重启当前 macOS `.app`（用于 Shorebird 热更新补丁立即生效）
  private static func restartMacApp(completion: @escaping (Bool) -> Void) {
    let fm = FileManager.default
    let bundlePath = Bundle.main.bundlePath
    guard bundlePath.hasSuffix(".app") else {
      completion(false)
      return
    }

    let currentPid = ProcessInfo.processInfo.processIdentifier
    let scriptPath = (NSTemporaryDirectory() as NSString)
      .appendingPathComponent("your_cinema_restart_\(currentPid).sh")
    let readyFlagPath = (NSTemporaryDirectory() as NSString)
      .appendingPathComponent("your_cinema_restart_ready_\(currentPid).flag")
    let logPath = "/tmp/your_cinema_update.log"

    let script = """
    #!/bin/sh
    PID="$1"
    TARGET_APP="$2"
    READY_FLAG="$3"
    SELF_SCRIPT="$4"
    touch "$READY_FLAG"

    cleanup() {
      rm -f "$READY_FLAG" "$SELF_SCRIPT" 2>/dev/null || true
    }
    trap cleanup EXIT

    i=0
    while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 80 ]; do
      sleep 0.15
      i=$((i + 1))
    done
    sleep 0.2
    open -n "$TARGET_APP"
    """

    do {
      try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
      try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
    } catch {
      completion(false)
      return
    }

    launchDetachedHelper(
      scriptPath: scriptPath,
      args: ["\(currentPid)", bundlePath, readyFlagPath, scriptPath],
      readyFlagPath: readyFlagPath,
      logPath: logPath
    ) { started in
      if started {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
          NSApp.terminate(nil)
        }
      }
      completion(started)
    }
  }

  /// macOS 端内整包自更新：
  /// - 优先解压 `.zip`（不挂 DMG、不弹 Finder 窗口），也兼容旧版 `.dmg`；
  /// - 脱离当前进程组后等待退出，采用「备份旧版 -> 原子替换 -> 失败自动回滚」策略，
  ///   清除 quarantine 并自动重新启动；
  /// - 仅在只读卷、App Translocation、调试构建或目录不可写时回退打开安装包。
  private static func installMacUpdate(
    packagePath: String,
    completion: @escaping (String) -> Void
  ) {
    let fm = FileManager.default
    let bundlePath = Bundle.main.bundlePath
    let parentDir = (bundlePath as NSString).deletingLastPathComponent
    let lowerPkg = packagePath.lowercased()
    let isSupportedArchive = lowerPkg.hasSuffix(".zip") || lowerPkg.hasSuffix(".dmg")
    let isDevBuild = bundlePath.contains("/Build/Products/")
    let isReadOnlyVolume = bundlePath.hasPrefix("/Volumes/")
    let isTranslocated = bundlePath.contains("/AppTranslocation/")

    let fallbackOpen = {
      DispatchQueue.main.async {
        let opened = NSWorkspace.shared.open(URL(fileURLWithPath: packagePath))
        completion(opened ? "started" : "failed")
      }
    }

    guard isSupportedArchive,
      bundlePath.hasSuffix(".app"),
      !isDevBuild,
      !isReadOnlyVolume,
      !isTranslocated,
      fm.isWritableFile(atPath: parentDir)
    else {
      fallbackOpen()
      return
    }

    let currentPid = ProcessInfo.processInfo.processIdentifier
    let scriptPath = (NSTemporaryDirectory() as NSString)
      .appendingPathComponent("your_cinema_apply_update_\(currentPid).sh")
    let readyFlagPath = (NSTemporaryDirectory() as NSString)
      .appendingPathComponent("your_cinema_update_ready_\(currentPid).flag")
    let logPath = "/tmp/your_cinema_update.log"

    let script = """
    #!/bin/sh
    set -u
    PID="$1"
    PKG="$2"
    TARGET_APP="$3"
    READY_FLAG="$4"
    SELF_SCRIPT="$5"

    echo "[$(date '+%Y-%m-%d %H:%M:%S')] macOS updater started (pid=$$, parent=$PID)"
    touch "$READY_FLAG"

    STAGE_DIR="$(mktemp -d /tmp/yc_upd.XXXXXX)"
    MNT_DIR="$STAGE_DIR/mnt"
    mkdir -p "$MNT_DIR"

    cleanup() {
      hdiutil detach "$MNT_DIR" -force -quiet 2>/dev/null || true
      rm -rf "$STAGE_DIR" "$READY_FLAG" "$SELF_SCRIPT" 2>/dev/null || true
    }
    trap cleanup EXIT

    i=0
    while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 100 ]; do
      sleep 0.2
      i=$((i + 1))
    done
    sleep 0.25

    NEW_APP=""
    case "$PKG" in
      *.zip|*.ZIP)
        if ditto -x -k "$PKG" "$STAGE_DIR/unzipped"; then
          NEW_APP="$(find "$STAGE_DIR/unzipped" -maxdepth 2 -name '*.app' | head -n 1)"
        fi
        ;;
      *.dmg|*.DMG)
        if hdiutil attach "$PKG" -nobrowse -readonly -noverify -noautoopen -quiet -mountpoint "$MNT_DIR"; then
          NEW_APP="$(find "$MNT_DIR" -maxdepth 2 -name '*.app' | head -n 1)"
        fi
        ;;
    esac

    if [ -z "$NEW_APP" ] || [ ! -d "$NEW_APP" ] || [ ! -f "$NEW_APP/Contents/Info.plist" ]; then
      echo "Failed to extract valid .app from $PKG"
      open -n "$TARGET_APP" 2>/dev/null || true
      open "$PKG" 2>/dev/null || true
      exit 1
    fi

    TMP_TARGET="${TARGET_APP}.new"
    BACKUP_APP="${TARGET_APP}.bak"
    rm -rf "$TMP_TARGET" "$BACKUP_APP"

    if ! ditto "$NEW_APP" "$TMP_TARGET"; then
      echo "ditto failed"
      rm -rf "$TMP_TARGET"
      open -n "$TARGET_APP" 2>/dev/null || true
      exit 1
    fi

    xattr -dr com.apple.quarantine "$TMP_TARGET" 2>/dev/null || true

    if ! mv "$TARGET_APP" "$BACKUP_APP"; then
      echo "Failed to backup existing app"
      rm -rf "$TMP_TARGET"
      open -n "$TARGET_APP" 2>/dev/null || true
      exit 1
    fi

    if mv "$TMP_TARGET" "$TARGET_APP"; then
      rm -rf "$BACKUP_APP"
      echo "Updated $TARGET_APP successfully, relaunching..."
      open -n "$TARGET_APP"
    else
      echo "Atomic swap failed, rolling back..."
      mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null || true
      rm -rf "$TMP_TARGET"
      open -n "$TARGET_APP" 2>/dev/null || true
      exit 1
    fi
    """

    do {
      try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
      try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
    } catch {
      fallbackOpen()
      return
    }

    launchDetachedHelper(
      scriptPath: scriptPath,
      args: ["\(currentPid)", packagePath, bundlePath, readyFlagPath, scriptPath],
      readyFlagPath: readyFlagPath,
      logPath: logPath
    ) { started in
      if started {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
          NSApp.terminate(nil)
        }
        completion("restarting")
      } else {
        fallbackOpen()
      }
    }
  }
}
