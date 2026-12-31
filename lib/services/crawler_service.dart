import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../data/db/app_database.dart';
import '../data/models/source_models.dart';
import '../data/models/video_models.dart';
import 'maccms_client.dart';

class CrawlState {
  const CrawlState({
    this.running = false,
    this.currentSource = '',
    this.currentPage = 0,
    this.totalPages = 0,
    this.savedCount = 0,
    this.statusText = '',
    this.logs = const [],
  });

  final bool running;
  final String currentSource;
  final int currentPage;
  final int totalPages;
  final int savedCount;
  final String statusText;
  final List<String> logs;

  double get progress =>
      totalPages > 0 ? (currentPage / totalPages).clamp(0.0, 1.0) : 0.0;
}

class SourceCrawlerService extends ChangeNotifier {
  SourceCrawlerService({
    AppDatabase? db,
    MacCmsClient? client,
  })  : _db = db ?? AppDatabase.instance,
        _client = client ?? MacCmsClient();

  final AppDatabase _db;
  final MacCmsClient _client;

  CrawlState _state = const CrawlState();
  CrawlState get state => _state;

  CancelToken? _cancelToken;

  void _update(CrawlState next) {
    _state = next;
    notifyListeners();
  }

  void _appendLog(String line, {int? savedCount, int? page, int? totalPages, String? source}) {
    final nextLogs = [..._state.logs, line];
    final trimmed = nextLogs.length > 60
        ? nextLogs.sublist(nextLogs.length - 60)
        : nextLogs;
    _update(
      CrawlState(
        running: _state.running,
        currentSource: source ?? _state.currentSource,
        currentPage: page ?? _state.currentPage,
        totalPages: totalPages ?? _state.totalPages,
        savedCount: savedCount ?? _state.savedCount,
        statusText: line,
        logs: trimmed,
      ),
    );
  }

  void cancel() {
    _cancelToken?.cancel('用户取消采集');
    if (_state.running) {
      _update(
        CrawlState(
          running: false,
          currentSource: _state.currentSource,
          currentPage: _state.currentPage,
          totalPages: _state.totalPages,
          savedCount: _state.savedCount,
          statusText: '已停止',
          logs: [..._state.logs, '采集已停止'],
        ),
      );
    }
  }

  /// 自定义资源库爬取：支持按最近小时 / 关键词 / 指定页数，并发分页拉取并批量写入 SQLite
  Future<void> startCrawl({
    List<CollectSource>? targetSources,
    int? recentHours,
    String? keyword,
    int maxPagesPerSource = 5,
    int concurrency = 3,
  }) async {
    if (_state.running) return;
    final sources = targetSources ??
        await _db.getCollectSources(onlyEnabled: true);
    if (sources.isEmpty) {
      _update(
        const CrawlState(
          running: false,
          statusText: '暂无已启用的资源站',
          logs: ['暂无已启用的资源站'],
        ),
      );
      return;
    }

    _cancelToken = CancelToken();
    var totalSaved = 0;

    _update(
      CrawlState(
        running: true,
        currentSource: sources.first.name,
        statusText: '开始采集 ${sources.length} 个资源站',
        logs: ['开始采集 ${sources.length} 个资源站'],
      ),
    );

    try {
      for (final src in sources) {
        if (_cancelToken!.isCancelled) break;
        _appendLog('连接 ${src.name}', source: src.name, page: 0, totalPages: 1);

        MacCmsPageResult first;
        try {
          first = await _client.fetchPage(
            src,
            keyword: keyword,
            hours: recentHours,
            page: 1,
            cancelToken: _cancelToken,
          );
        } catch (_) {
          _appendLog('${src.name} 请求失败');
          if (src.id != null) {
            await _db.updateCollectSourceStatus(
              id: src.id!,
              lastStatus: '采集失败',
              lastSyncAt: DateTime.now().millisecondsSinceEpoch,
            );
          }
          continue;
        }

        final targetPages = first.pageCount <= 0
            ? 1
            : (maxPagesPerSource > 0 && first.pageCount > maxPagesPerSource
                ? maxPagesPerSource
                : first.pageCount);

        var srcSaved = 0;
        if (first.records.isNotEmpty) {
          await _db.upsertVideosBatch(
            first.records.map((r) => (r.video, r.lines)).toList(),
          );
          srcSaved += first.records.length;
          totalSaved += first.records.length;
        }
        _appendLog(
          '${src.name} 第 1/$targetPages 页 · +${first.records.length}',
          page: 1,
          totalPages: targetPages,
          savedCount: totalSaved,
        );

        // 并发分页拉取剩余页面
        for (var pg = 2; pg <= targetPages; pg += concurrency) {
          if (_cancelToken!.isCancelled) break;
          final batchPages = <int>[
            for (var p = pg; p < pg + concurrency && p <= targetPages; p++) p,
          ];
          final results = await Future.wait(
            batchPages.map((p) async {
              try {
                return await _client.fetchPage(
                  src,
                  keyword: keyword,
                  hours: recentHours,
                  page: p,
                  cancelToken: _cancelToken,
                );
              } catch (_) {
                return null;
              }
            }),
          );

          final batchWrite = <(VideoItem, List<VideoSourceLine>)>[];
          for (final res in results) {
            if (res == null) continue;
            for (final rec in res.records) {
              batchWrite.add((rec.video, rec.lines));
            }
          }

          if (batchWrite.isNotEmpty) {
            await _db.upsertVideosBatch(batchWrite);
            srcSaved += batchWrite.length;
            totalSaved += batchWrite.length;
          }
          _appendLog(
            '${src.name} 第 ${batchPages.last}/$targetPages 页 · +${batchWrite.length}',
            page: batchPages.last,
            totalPages: targetPages,
            savedCount: totalSaved,
          );
        }

        if (src.id != null) {
          await _db.updateCollectSourceStatus(
            id: src.id!,
            latencyMs: first.latencyMs,
            lastStatus: '已入库 $srcSaved 条',
            lastSyncAt: DateTime.now().millisecondsSinceEpoch,
          );
        }
      }
    } finally {
      final cancelled = _cancelToken?.isCancelled ?? false;
      _update(
        CrawlState(
          running: false,
          currentSource: _state.currentSource,
          currentPage: _state.totalPages,
          totalPages: _state.totalPages,
          savedCount: totalSaved,
          statusText: cancelled ? '已停止 · 共入库 $totalSaved 条' : '完成 · 共入库 $totalSaved 条',
          logs: [
            ..._state.logs,
            cancelled ? '已停止 · 共入库 $totalSaved 条' : '采集完成 · 共入库 $totalSaved 条',
          ],
        ),
      );
    }
  }
}
