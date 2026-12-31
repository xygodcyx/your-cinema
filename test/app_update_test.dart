import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:your_cinema/services/app_update_service.dart';
import 'package:your_cinema/ui/widgets/update_dialog.dart';

class _RealHttpOverrides extends HttpOverrides {}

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

    test('根据平台与 Android ABI 自动挑选最匹配的安装包', () {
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
        'your-cinema-v1.4.0-macos.dmg',
      );
      expect(
        AppReleaseInfo.selectBestAsset(assets, platformName: 'windows')?.name,
        'your-cinema-v1.4.0-windows-x64.zip',
      );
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
                      'name': 'your-cinema-v9.9.0-macos.dmg',
                      'browser_download_url':
                          'http://127.0.0.1:${server.port}/dl/app.dmg',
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
                      'name': 'your-cinema-v99.0.0-macos.dmg',
                      'browser_download_url':
                          'http://127.0.0.1:${server.port}/dl/app.dmg',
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
                      'name': 'your-cinema-v99.0.0-macos.dmg',
                      'browser_download_url':
                          'http://127.0.0.1:${server.port}/dl/app.dmg',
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
