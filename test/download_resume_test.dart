import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:your_cinema/data/db/app_database.dart';
import 'package:your_cinema/data/models/media_models.dart';
import 'package:your_cinema/services/download_manager.dart';

class _FailingAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    throw DioException(requestOptions: options, error: 'offline');
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DownloadManager 自动续传', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    setUp(() async {
      await AppDatabase.instance.useTestingDatabasePath(inMemoryDatabasePath);
    });

    tearDown(() async {
      await AppDatabase.instance.closeForTesting();
    });

    DownloadTask mkTask(
      String key,
      DownloadStatus status,
      int createdAt,
    ) {
      return DownloadTask(
        taskKey: key,
        videoTitle: '测试影片',
        episodeTitle: '第1集',
        sourceName: '测试源',
        sourceUrl: 'https://cdn.example/$key.mp4',
        mediaFormat: 'mp4',
        localPath: '/tmp/yc_$key.mp4',
        status: status,
        createdAt: createdAt,
        updatedAt: createdAt,
      );
    }

    test('启动后自动继续被中断/失败的任务，仅保留手动暂停', () async {
      final db = AppDatabase.instance;
      await db.upsertDownload(mkTask('paused', DownloadStatus.paused, 1));
      await db.upsertDownload(mkTask('downloading', DownloadStatus.downloading, 2));
      await db.upsertDownload(mkTask('failed', DownloadStatus.failed, 3));
      await db.upsertDownload(mkTask('queued', DownloadStatus.queued, 4));

      final dio = Dio()..httpClientAdapter = _FailingAdapter();
      final manager = DownloadManager(db: db, dio: dio);
      addTearDown(manager.dispose);

      await manager.init();
      // 等待初始下载失败并进入自动重试队列（retry 定时器为 3 秒，不会在测试内触发）
      await Future<void>.delayed(const Duration(milliseconds: 120));

      final byKey = {for (final t in manager.tasks) t.taskKey: t};
      expect(byKey['paused']!.status, DownloadStatus.paused);
      for (final key in ['downloading', 'failed', 'queued']) {
        expect(
          byKey[key]!.status,
          isNot(DownloadStatus.paused),
          reason: '$key 不应因中断被当作手动暂停',
        );
        expect(byKey[key]!.status, isNot(DownloadStatus.failed));
      }
      // 所有未暂停任务都会进入自动重试，而不是停在失败态等待用户手动点击
      expect(byKey['downloading']!.errorMessage, '重试中');
      expect(byKey['failed']!.errorMessage, '重试中');
      expect(byKey['queued']!.errorMessage, '重试中');
    });
  });
}
