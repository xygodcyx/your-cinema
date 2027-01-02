import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shorebird_code_push/shorebird_code_push.dart';
import 'package:your_cinema/core/platform/native_bridge.dart';
import 'package:your_cinema/services/app_update_service.dart';
import 'package:your_cinema/ui/widgets/update_dialog.dart';

class _RealHttpOverrides extends HttpOverrides {}

class _FakeShorebirdUpdater implements ShorebirdUpdater {
  _FakeShorebirdUpdater({
    this.available = true,
    this.currentPatch,
    this.nextPatch,
    this.statusToReturn = UpdateStatus.upToDate,
    this.patchAfterUpdate,
    this.throwOnUpdate = false,
  });

  final bool available;
  Patch? currentPatch;
  Patch? nextPatch;
  UpdateStatus statusToReturn;
  Patch? patchAfterUpdate;
  bool throwOnUpdate;
  int checkCalls = 0;
  int updateCalls = 0;

  @override
  bool get isAvailable => available;

  @override
  Future<Patch?> readCurrentPatch() async => currentPatch;

  @override
  Future<Patch?> readNextPatch() async => nextPatch;

  @override
  Future<UpdateStatus> checkForUpdate({UpdateTrack? track}) async {
    checkCalls++;
    return statusToReturn;
  }

  @override
  Future<void> update({UpdateTrack? track}) async {
    updateCalls++;
    if (throwOnUpdate) {
      throw const UpdateException(
        reason: UpdateFailureReason.downloadFailed,
        message: 'network error',
      );
    }
    if (patchAfterUpdate != null) {
      nextPatch = patchAfterUpdate;
      statusToReturn = UpdateStatus.restartRequired;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppReleaseInfo 版本比较、校验与资产匹配', () {
    test('语义化版本比较准确处理多位数、v 前缀与预发布版', () {
      expect(AppReleaseInfo.compareSemVer('v1.4.0', '1.3.0'), greaterThan(0));
      expect(AppReleaseInfo.compareSemVer('1.10.0', '1.9.9'), greaterThan(0));
      expect(AppReleaseInfo.compareSemVer('v1.3.0+5', '1.3.0'), 0);
      expect(
        AppReleaseInfo.compareSemVer('1.4.0', '1.4.0-rc.1'),
        greaterThan(0),
      );
      expect(AppReleaseInfo.compareSemVer('1.2.9', '1.3.0'), lessThan(0));
    });

    test('SHA256SUMS.txt 解析支持标准格式与二进制星号前缀', () {
      const hashA =
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      const hashB =
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      final parsed = AppReleaseInfo.parseSha256Sums(
        '$hashA  your-cinema-v1.4.0-android-arm64-v8a.apk\n'
        '${hashB.toUpperCase()} *your-cinema-v1.4.0-macos.dmg\n'
        'invalid line\n',
      );
      expect(parsed['your-cinema-v1.4.0-android-arm64-v8a.apk'], hashA);
      expect(parsed['your-cinema-v1.4.0-macos.dmg'], hashB);
      expect(parsed.length, 2);
    });

    test('根据平台与 Android ABI 自动挑选最匹配的安装包（macOS 优先 .zip 并兼容 .dmg）', () {
      const assets = [
        ReleaseAsset(
          name: 'your-cinema-v1.4.0-android-arm64-v8a.apk',
          downloadUrl: 'https://example/arm64.apk',
          size: 20000000,
        ),
        ReleaseAsset(
          name: 'your-cinema-v1.4.0-android-armeabi-v7a.apk',
          downloadUrl: 'https://example/armv7.apk',
          size: 18000000,
        ),
        ReleaseAsset(
          name: 'your-cinema-v1.4.0-android-universal.apk',
          downloadUrl: 'https://example/universal.apk',
          size: 35000000,
        ),
        ReleaseAsset(
          name: 'your-cinema-v1.4.0-macos.dmg',
          downloadUrl: 'https://example/app.dmg',
          size: 40000000,
        ),
        ReleaseAsset(
          name: 'your-cinema-v1.4.0-macos.zip',
          downloadUrl: 'https://example/app.zip',
          size: 39000000,
        ),
        ReleaseAsset(
          name: 'your-cinema-v1.4.0-windows-x64.zip',
          downloadUrl: 'https://example/win.zip',
          size: 30000000,
        ),
      ];

      expect(
        AppReleaseInfo.selectBestAsset(
          assets,
          platformName: 'android',
          abis: const ['arm64-v8a', 'armeabi-v7a'],
        )?.name,
        'your-cinema-v1.4.0-android-arm64-v8a.apk',
      );
      expect(
        AppReleaseInfo.selectBestAsset(
          assets,
          platformName: 'android',
          abis: const ['armeabi-v7a'],
        )?.name,
        'your-cinema-v1.4.0-android-armeabi-v7a.apk',
      );
      expect(
        AppReleaseInfo.selectBestAsset(
          assets,
          platformName: 'android',
          abis: const ['x86_64'],
        )?.name,
        'your-cinema-v1.4.0-android-universal.apk',
      );
      expect(
        AppReleaseInfo.selectBestAsset(assets, platformName: 'macos')?.name,
        'your-cinema-v1.4.0-macos.zip',
      );
      expect(
        AppReleaseInfo.selectBestAsset(
          const [
            ReleaseAsset(
              name: 'your-cinema-v1.4.0-macos.dmg',
              downloadUrl: 'https://example/app.dmg',
              size: 40000000,
            ),
          ],
          platformName: 'macos',
        )?.name,
        'your-cinema-v1.4.0-macos.dmg',
      );
      expect(
        AppReleaseInfo.selectBestAsset(assets, platformName: 'windows')?.name,
        'your-cinema-v1.4.0-windows-x64.zip',
      );
    });
  });

  group('Windows 自更新 PowerShell UTF-16LE 编码与防闪退脚本', () {
    test('encodePowerShellCommand 精确编码含中文路径的 UTF-16LE Base64', () {
      const sample = r"$appDir = 'C:\Users\张三\桌面\Your Cinema [测试]'";
      final b64 = NativeBridge.encodePowerShellCommand(sample);
      final raw = base64Decode(b64);
      final data = ByteData.sublistView(raw);
      final decodedUnits = <int>[
        for (var i = 0; i < raw.length; i += 2) data.getUint16(i, Endian.little),
      ];
      expect(String.fromCharCodes(decodedUnits), sample);
    });

    test('buildWindowsUpdateScript 包含就绪握手、LiteralPath、文件锁重试与失败回拉', () {
      final script = NativeBridge.buildWindowsUpdateScript(
        parentPid: 12345,
        zipPath: r"C:\Users\张三\AppData\Local\Temp\your's.zip",
        appDir: r'D:\软件\Your Cinema [v1]',
        exePath: r'D:\软件\Your Cinema [v1]\your_cinema.exe',
        readyFlagPath: r'C:\Users\张三\AppData\Local\Temp\ready.flag',
        logPath: r'C:\Users\张三\AppData\Local\Temp\update.log',
      );

      expect(script, contains('your\'\'s.zip'));
      expect(script, contains('WriteAllText(\$readyFlag'));
      expect(script, contains('ZipFile]::ExtractToDirectory'));
      expect(script, contains('-LiteralPath'));
      expect(script, contains('Start-Process -FilePath \$exePath -WorkingDirectory \$appDir'));
      expect(script, contains('WScript.Shell'));
    });
  });

  group('Shorebird 真热更新与重启流转', () {
    test('检测到补丁后自动下载、更新 displayVersion 并通知重启生效（且对同补丁去重）', () async {
      SharedPreferences.setMockInitialValues({});
      final fake = _FakeShorebirdUpdater(
        available: true,
        currentPatch: const Patch(number: 1),
        nextPatch: const Patch(number: 1),
        statusToReturn: UpdateStatus.outdated,
        patchAfterUpdate: const Patch(number: 2),
      );

      final svc = AppUpdateService(
        shorebirdUpdater: fake,
        autoCheckCooldown: const Duration(hours: 6),
        hotPatchCooldown: Duration.zero,
      );
      addTearDown(svc.dispose);

      await svc.init(scheduleStartupCheck: false);
      expect(svc.hotUpdateSupported, isTrue);
      expect(svc.currentPatchNumber, 1);
      expect(svc.displayVersion, contains('补丁 #1'));
      expect(svc.hasHotPatchReady, isFalse);

      final readyEvents = <int?>[];
      final sub = svc.hotPatchReadyStream.listen(readyEvents.add);
      addTearDown(sub.cancel);

      final res = await svc.checkHotPatch(silent: true, autoDownload: true);
      expect(res.restartRequired, isTrue);
      expect(res.status, UpdateStatus.restartRequired);
      expect(fake.updateCalls, 1);
      expect(svc.hasHotPatchReady, isTrue);
      expect(svc.hasAnyUpdate, isTrue);
      expect(svc.nextPatchNumber, 2);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(readyEvents, [2]);

      // 再次检测同补丁不重复推送通知
      await svc.checkHotPatch(silent: true, autoDownload: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(readyEvents, [2]);
    });

    test('冷启动检测到已下载待重启补丁时立即通知，无需等待网络检查', () async {
      SharedPreferences.setMockInitialValues({});
      final fake = _FakeShorebirdUpdater(
        available: true,
        currentPatch: const Patch(number: 1),
        nextPatch: const Patch(number: 2),
        statusToReturn: UpdateStatus.restartRequired,
      );
      final svc = AppUpdateService(shorebirdUpdater: fake);
      addTearDown(svc.dispose);

      final readyEvents = <int?>[];
      final sub = svc.hotPatchReadyStream.listen(readyEvents.add);
      addTearDown(sub.cancel);

      await svc.init(scheduleStartupCheck: false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(svc.hasHotPatchReady, isTrue);
      expect(fake.checkCalls, 0);
      expect(readyEvents, [2]);
    });

    test('确认有新补丁且 update 成功后必定进入待重启态并提示重启', () async {
      SharedPreferences.setMockInitialValues({});
      final fake = _FakeShorebirdUpdater(
        available: true,
        currentPatch: null,
        nextPatch: null,
        statusToReturn: UpdateStatus.outdated,
      );
      final svc = AppUpdateService(shorebirdUpdater: fake);
      addTearDown(svc.dispose);
      await svc.init(scheduleStartupCheck: false);

      final readyEvents = <int?>[];
      final sub = svc.hotPatchReadyStream.listen(readyEvents.add);
      addTearDown(sub.cancel);

      final res = await svc.checkHotPatch(silent: true, autoDownload: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fake.updateCalls, 1);
      expect(res.restartRequired, isTrue);
      expect(res.status, UpdateStatus.restartRequired);
      expect(svc.hasHotPatchReady, isTrue);
      expect(readyEvents, [null]);
    });

    test('GitHub Release 接口不可达时，已就绪的 Shorebird 热更新仍正常返回', () async {
      SharedPreferences.setMockInitialValues({});
      final fake = _FakeShorebirdUpdater(
        available: true,
        currentPatch: null,
        nextPatch: null,
        statusToReturn: UpdateStatus.outdated,
        patchAfterUpdate: const Patch(number: 3),
      );

      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          req.response.statusCode = 500;
          await req.response.close();
        });

        final svc = AppUpdateService(
          shorebirdUpdater: fake,
          apiBaseUrl: 'http://127.0.0.1:${server.port}',
        );
        addTearDown(svc.dispose);
        await svc.init(scheduleStartupCheck: false);

        final res = await svc.checkForUpdates(silent: false);
        expect(res.restartRequired, isTrue);
        expect(res.error, isNull);
        expect(svc.hasHotPatchReady, isTrue);
        expect(svc.nextPatchNumber, 3);
      }, _RealHttpOverrides());
    });

    testWidgets('热更新就绪时 UpdateDialog 展示热更新重启界面而非整包安装按钮', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final fake = _FakeShorebirdUpdater(
        available: true,
        currentPatch: const Patch(number: 1),
        nextPatch: const Patch(number: 2),
        statusToReturn: UpdateStatus.restartRequired,
      );

      final svc = AppUpdateService(shorebirdUpdater: fake);
      await tester.runAsync(() => svc.init(scheduleStartupCheck: false));
      addTearDown(svc.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: svc,
          child: const MaterialApp(
            home: Scaffold(
              body: UpdateDialog(allowIgnore: false),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('热更新已就绪'), findsOneWidget);
      expect(find.textContaining('补丁 #2'), findsOneWidget);
      expect(find.text('立即重启'), findsOneWidget);
      expect(find.text('立即更新'), findsNothing);
    });

    test('热更新补丁下载异常时手动检测返回清晰错误且静默检测不打扰', () async {
      SharedPreferences.setMockInitialValues({});
      final fake = _FakeShorebirdUpdater(
        available: true,
        statusToReturn: UpdateStatus.outdated,
        throwOnUpdate: true,
      );
      final svc = AppUpdateService(shorebirdUpdater: fake);
      addTearDown(svc.dispose);
      await svc.init(scheduleStartupCheck: false);

      final silentRes = await svc.checkHotPatch(silent: true);
      expect(silentRes.restartRequired, isFalse);
      expect(silentRes.error, isNull);
      expect(svc.errorMessage, isEmpty);

      final manualRes = await svc.checkHotPatch(silent: false);
      expect(manualRes.restartRequired, isFalse);
      expect(manualRes.error, isNotNull);
      expect(svc.errorMessage, isNotEmpty);
    });

    test('Shorebird 检查已是最新时，即使 GitHub API 限流/失败也不误报检查更新错误', () async {
      SharedPreferences.setMockInitialValues({});
      final fake = _FakeShorebirdUpdater(
        available: true,
        currentPatch: const Patch(number: 1),
        nextPatch: const Patch(number: 1),
        statusToReturn: UpdateStatus.upToDate,
      );

      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          req.response.statusCode = 403;
          await req.response.close();
        });

        final svc = AppUpdateService(
          shorebirdUpdater: fake,
          apiBaseUrl: 'http://127.0.0.1:${server.port}',
        );
        addTearDown(svc.dispose);
        await svc.init(scheduleStartupCheck: false);

        final res = await svc.checkForUpdates(silent: false);
        expect(res.error, isNull);
        expect(res.restartRequired, isFalse);
        expect(svc.errorMessage, isEmpty);
      }, _RealHttpOverrides());
    });

    test('手动检查时可感知热更新不可用，不再误报已是最新版本', () async {
      SharedPreferences.setMockInitialValues({});
      late AppUpdateService svc;

      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'tag_name': 'v${svc.currentVersion}',
                'name': 'Your Cinema',
                'body': '',
                'html_url':
                    'https://github.com/xygodcyx/your-cinema/releases/tag/v${svc.currentVersion}',
                'published_at': '2026-12-31T08:00:00Z',
                'assets': const [],
              }),
            );
          await req.response.close();
        });

        svc = AppUpdateService(
          apiBaseUrl: 'http://127.0.0.1:${server.port}',
        );
        addTearDown(svc.dispose);
        await svc.init(scheduleStartupCheck: false);

        final res = await svc.checkForUpdates(silent: false);
        expect(svc.hotUpdateSupported, isFalse);
        expect(res.hasUpdate, isFalse);
        expect(res.restartRequired, isFalse);
        expect(res.error, contains('不支持热更新'));
        await server.close(force: true);
      }, _RealHttpOverrides());
    });

    testWidgets('同时存在热更新补丁与新版本 Release 时，UpdateDialog 优先展示热更新重启而非整包重装', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final fake = _FakeShorebirdUpdater(
        available: true,
        currentPatch: const Patch(number: 1),
        nextPatch: const Patch(number: 2),
        statusToReturn: UpdateStatus.restartRequired,
      );
      late AppUpdateService svc;

      await tester.runAsync(() async {
        await HttpOverrides.runWithHttpOverrides(() async {
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          server.listen((req) async {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'tag_name': 'v99.0.0',
                  'name': 'Your Cinema v99.0.0',
                  'body': '- feat: release',
                  'html_url':
                      'https://github.com/xygodcyx/your-cinema/releases/tag/v99.0.0',
                  'published_at': '2026-12-31T08:00:00Z',
                  'assets': [
                    {
                      'name': 'your-cinema-v99.0.0-android-universal.apk',
                      'browser_download_url':
                          'http://127.0.0.1:${server.port}/dl/app.apk',
                      'size': 25000000,
                    },
                  ],
                }),
              );
            await req.response.close();
          });

          svc = AppUpdateService(
            shorebirdUpdater: fake,
            apiBaseUrl: 'http://127.0.0.1:${server.port}',
            platformOverride: 'android',
          );
          await svc.init(scheduleStartupCheck: false);
          await svc.checkForUpdates(silent: false);
          await server.close(force: true);
        }, _RealHttpOverrides());
      });
      addTearDown(svc.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: svc,
          child: const MaterialApp(
            home: Scaffold(
              body: UpdateDialog(allowIgnore: false),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('热更新已就绪'), findsOneWidget);
      expect(find.text('立即重启'), findsOneWidget);
      expect(find.text('立即更新'), findsNothing);
    });
  });

  group('AppUpdateService GitHub Release 检测与日志展示', () {
    test('从 GitHub Release 接口拉取最新版本、解析提交日志并支持忽略此版', () async {
      SharedPreferences.setMockInitialValues({});

      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          if (req.uri.path == '/repos/xygodcyx/your-cinema/releases/latest') {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'tag_name': 'v9.9.0',
                  'name': 'Your Cinema v9.9.0',
                  'body': '## 更新日志（v1.3.0 -> v9.9.0）\n\n'
                      '- feat(update): 支持 GitHub Release 自动更新 (abc1234)\n'
                      '- fix(ui): 修复细节 (def5678)\n',
                  'html_url':
                      'https://github.com/xygodcyx/your-cinema/releases/tag/v9.9.0',
                  'published_at': '2026-12-31T08:00:00Z',
                  'assets': [
                    {
                      'name': 'your-cinema-v9.9.0-android-arm64-v8a.apk',
                      'browser_download_url':
                          'http://127.0.0.1:${server.port}/dl/app.apk',
                      'size': 25000000,
                    },
                    {
                      'name': 'your-cinema-v9.9.0-macos.zip',
                      'browser_download_url':
                          'http://127.0.0.1:${server.port}/dl/app.zip',
                      'size': 32000000,
                    },
                  ],
                }),
              );
          } else {
            req.response.statusCode = 404;
          }
          await req.response.close();
        });

        final svc = AppUpdateService(
          apiBaseUrl: 'http://127.0.0.1:${server.port}',
          autoCheckCooldown: Duration.zero,
        );
        addTearDown(svc.dispose);
        await svc.init(scheduleStartupCheck: false);

        final prompted = <AppReleaseInfo>[];
        final sub = svc.autoUpdateAvailable.listen(prompted.add);
        addTearDown(sub.cancel);

        final res = await svc.checkForUpdates(silent: true);
        expect(res.hasUpdate, isTrue);
        expect(svc.hasUpdate, isTrue);
        expect(svc.latestRelease?.tagName, 'v9.9.0');
        expect(svc.latestRelease?.notes, contains('feat(update)'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(prompted.length, 1);

        // 忽略该版本后，新实例静默检查不再重复弹窗
        await svc.ignoreVersion('v9.9.0');
        final svc2 = AppUpdateService(
          apiBaseUrl: 'http://127.0.0.1:${server.port}',
          autoCheckCooldown: Duration.zero,
        );
        addTearDown(svc2.dispose);
        await svc2.init(scheduleStartupCheck: false);
        final prompted2 = <AppReleaseInfo>[];
        final sub2 = svc2.autoUpdateAvailable.listen(prompted2.add);
        addTearDown(sub2.cancel);
        final res2 = await svc2.checkForUpdates(silent: true);
        expect(res2.hasUpdate, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(prompted2, isEmpty);
      }, _RealHttpOverrides());
    });

    testWidgets('UpdateDialog 正确渲染版本号、GitHub Release 提交日志与操作按钮', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      late AppUpdateService svc;

      await tester.runAsync(() async {
        await HttpOverrides.runWithHttpOverrides(() async {
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          server.listen((req) async {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'tag_name': 'v99.0.0',
                  'name': 'Your Cinema v99.0.0',
                  'body': '## 更新日志（v1.3.0 -> v99.0.0）\n\n'
                      '- feat(update): 自动检测 GitHub 更新 (111aaaa)\n'
                      '- feat(platform-sync): 对接小程序想看 (222bbbb)\n'
                      '\n完整提交对比: https://github.com/xygodcyx/your-cinema/compare/v1.3.0...v99.0.0',
                  'html_url':
                      'https://github.com/xygodcyx/your-cinema/releases/tag/v99.0.0',
                  'published_at': '2026-12-31T08:00:00Z',
                  'assets': [
                    {
                      'name': 'your-cinema-v99.0.0-macos.zip',
                      'browser_download_url':
                          'http://127.0.0.1:${server.port}/dl/app.zip',
                      'size': 30000000,
                    },
                  ],
                }),
              );
            await req.response.close();
          });

          svc = AppUpdateService(
            apiBaseUrl: 'http://127.0.0.1:${server.port}',
            platformOverride: 'macos',
          );
          await svc.init(scheduleStartupCheck: false);
          await svc.checkForUpdates(silent: false);
          await server.close(force: true);
        }, _RealHttpOverrides());
      });
      addTearDown(svc.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: svc,
          child: const MaterialApp(
            home: Scaffold(
              body: UpdateDialog(allowIgnore: true),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('发现新版本'), findsOneWidget);
      expect(find.text('v${svc.currentVersion} → v99.0.0'), findsOneWidget);
      expect(find.textContaining('自动检测 GitHub 更新'), findsOneWidget);
      expect(find.textContaining('对接小程序想看'), findsOneWidget);
      expect(find.text('忽略此版'), findsOneWidget);
      expect(find.text('稍后'), findsOneWidget);
      expect(find.text('立即更新'), findsOneWidget);
    });

    testWidgets('无当前平台安装包时 UpdateDialog 显示前往下载按钮', (tester) async {
      SharedPreferences.setMockInitialValues({});
      late AppUpdateService svc;

      await tester.runAsync(() async {
        await HttpOverrides.runWithHttpOverrides(() async {
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          server.listen((req) async {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'tag_name': 'v99.0.0',
                  'name': 'Your Cinema v99.0.0',
                  'body': '- feat: test',
                  'html_url':
                      'https://github.com/xygodcyx/your-cinema/releases/tag/v99.0.0',
                  'published_at': '2026-12-31T08:00:00Z',
                  'assets': [
                    {
                      'name': 'your-cinema-v99.0.0-macos.zip',
                      'browser_download_url':
                          'http://127.0.0.1:${server.port}/dl/app.zip',
                      'size': 30000000,
                    },
                  ],
                }),
              );
            await req.response.close();
          });

          svc = AppUpdateService(
            apiBaseUrl: 'http://127.0.0.1:${server.port}',
            platformOverride: 'linux',
          );
          await svc.init(scheduleStartupCheck: false);
          await svc.checkForUpdates(silent: false);
          await server.close(force: true);
        }, _RealHttpOverrides());
      });
      addTearDown(svc.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: svc,
          child: const MaterialApp(
            home: Scaffold(
              body: UpdateDialog(allowIgnore: false),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('前往下载'), findsOneWidget);
      expect(find.text('忽略此版'), findsNothing);
    });
  });
}
