import 'dart:convert';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:xml/xml.dart';

import '../data/models/source_models.dart';
import '../data/models/video_models.dart';

class MacCmsVodRecord {
  const MacCmsVodRecord({
    required this.video,
    required this.lines,
  });

  final VideoItem video;
  final List<VideoSourceLine> lines;
}

class MacCmsPageResult {
  const MacCmsPageResult({
    required this.records,
    required this.page,
    required this.pageCount,
    required this.total,
    required this.latencyMs,
  });

  final List<MacCmsVodRecord> records;
  final int page;
  final int pageCount;
  final int total;
  final int latencyMs;
}

class SourceTestResult {
  const SourceTestResult({
    required this.ok,
    required this.latencyMs,
    required this.totalVideos,
    required this.message,
  });

  final bool ok;
  final int latencyMs;
  final int totalVideos;
  final String message;
}

class MacCmsClient {
  MacCmsClient({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 6),
                receiveTimeout: const Duration(seconds: 10),
                responseType: ResponseType.plain,
                headers: const {
                  'User-Agent':
                      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
                  'Accept': 'application/json, application/xml, text/xml, */*',
                },
              ),
            );

  final Dio _dio;

  static Uri buildRequestUri(
    CollectSource source, {
    String? keyword,
    String? ids,
    int page = 1,
    int? hours,
    String action = 'detail',
  }) {
    final base = Uri.parse(source.apiUrl.trim());
    final qp = Map<String, String>.from(base.queryParameters);
    qp['ac'] = action;
    qp['pg'] = page.toString();
    final lowerPath = base.path.toLowerCase();
    if (source.format == 'xml') {
      qp['at'] = 'xml';
    } else if (!lowerPath.contains('/at/json') && !lowerPath.contains('/at/xml')) {
      qp['at'] = 'json';
    }
    if (keyword != null && keyword.trim().isNotEmpty) {
      qp['wd'] = keyword.trim();
    }
    if (ids != null && ids.trim().isNotEmpty) {
      qp['ids'] = ids.trim();
    }
    if (hours != null && hours > 0) {
      qp['h'] = hours.toString();
    }
    return base.replace(queryParameters: qp);
  }

  Future<MacCmsPageResult> fetchPage(
    CollectSource source, {
    String? keyword,
    String? ids,
    int page = 1,
    int? hours,
    CancelToken? cancelToken,
  }) async {
    final sw = Stopwatch()..start();
    final uri = buildRequestUri(
      source,
      keyword: keyword,
      ids: ids,
      page: page,
      hours: hours,
    );

    final resp = await _dio.getUri<String>(uri, cancelToken: cancelToken);
    sw.stop();
    final body = (resp.data ?? '').trim();
    if (body.isEmpty) {
      return MacCmsPageResult(
        records: const [],
        page: page,
        pageCount: 0,
        total: 0,
        latencyMs: sw.elapsedMilliseconds,
      );
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final sourceId = source.id;
    final sourceName = source.name;
    final elapsed = sw.elapsedMilliseconds;

    // 在独立 Isolate 中解析 JSON / XML 与剧集线路，避免阻塞主线程渲染
    final parsed = await Isolate.run(
      () => parseResponsePayload(
        rawBody: body,
        sourceId: sourceId,
        sourceName: sourceName,
        nowMs: now,
        fallbackPage: page,
      ),
    );

    return MacCmsPageResult(
      records: parsed.records,
      page: parsed.page,
      pageCount: parsed.pageCount,
      total: parsed.total,
      latencyMs: elapsed,
    );
  }

  Future<SourceTestResult> testSource(CollectSource source) async {
    final sw = Stopwatch()..start();
    try {
      final result = await fetchPage(source, page: 1);
      sw.stop();
      if (result.records.isEmpty && result.total == 0) {
        return SourceTestResult(
          ok: false,
          latencyMs: sw.elapsedMilliseconds,
          totalVideos: 0,
          message: '无返回数据',
        );
      }
      return SourceTestResult(
        ok: true,
        latencyMs: result.latencyMs,
        totalVideos: result.total,
        message: '正常 ${result.latencyMs}ms',
      );
    } catch (e) {
      sw.stop();
      return SourceTestResult(
        ok: false,
        latencyMs: sw.elapsedMilliseconds,
        totalVideos: 0,
        message: '连接失败',
      );
    }
  }

  static ({
    List<MacCmsVodRecord> records,
    int page,
    int pageCount,
    int total,
  }) parseResponsePayload({
    required String rawBody,
    required int? sourceId,
    required String sourceName,
    required int nowMs,
    int fallbackPage = 1,
  }) {
    final trimmed = rawBody.trimLeft();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      return _parseJsonPayload(
        trimmed,
        sourceId: sourceId,
        sourceName: sourceName,
        nowMs: nowMs,
        fallbackPage: fallbackPage,
      );
    }
    if (trimmed.startsWith('<')) {
      return _parseXmlPayload(
        trimmed,
        sourceId: sourceId,
        sourceName: sourceName,
        nowMs: nowMs,
        fallbackPage: fallbackPage,
      );
    }
    return (
      records: const <MacCmsVodRecord>[],
      page: fallbackPage,
      pageCount: 0,
      total: 0,
    );
  }

  static bool _isBlockedType(String typeName) {
    const blocked = ['伦理', '解说', '足球', '篮球', '网球', '斯诺克'];
    for (final b in blocked) {
      if (typeName.contains(b)) return true;
    }
    return false;
  }

  static ({
    List<MacCmsVodRecord> records,
    int page,
    int pageCount,
    int total,
  }) _parseJsonPayload(
    String rawBody, {
    required int? sourceId,
    required String sourceName,
    required int nowMs,
    required int fallbackPage,
  }) {
    final decoded = jsonDecode(rawBody);
    if (decoded is! Map<String, dynamic>) {
      return (
        records: const <MacCmsVodRecord>[],
        page: fallbackPage,
        pageCount: 0,
        total: 0,
      );
    }

    final list = decoded['list'];
    if (list is! List) {
      return (
        records: const <MacCmsVodRecord>[],
        page: fallbackPage,
        pageCount: 0,
        total: 0,
      );
    }

    final page = int.tryParse('${decoded['page'] ?? fallbackPage}') ?? fallbackPage;
    final pageCount = int.tryParse('${decoded['pagecount'] ?? 1}') ?? 1;
    final total = int.tryParse('${decoded['total'] ?? list.length}') ?? list.length;

    final records = <MacCmsVodRecord>[];
    for (final entry in list) {
      if (entry is! Map<String, dynamic>) continue;
      final title = (entry['vod_name'] ?? '').toString().trim();
      if (title.isEmpty) continue;
      final typeName = (entry['type_name'] ?? '').toString().trim();
      if (_isBlockedType(typeName)) continue;

      final playFromRaw = (entry['vod_play_from'] ?? '').toString();
      final playUrlRaw = (entry['vod_play_url'] ?? '').toString();
      final downUrlRaw = (entry['vod_down_url'] ?? '').toString();
      final groups = EpisodeParser.parsePlayGroups(
        playFromRaw: playFromRaw,
        playUrlRaw: playUrlRaw,
        downUrlRaw: downUrlRaw,
      );
      if (groups.isEmpty) continue;

      final remoteVodId = (entry['vod_id'] ?? '').toString();
      final rawScore = (entry['vod_douban_score'] ?? entry['vod_score'] ?? '')
          .toString()
          .trim();
      final score = (rawScore == '0' || rawScore == '0.0') ? '' : rawScore;
      final doubanIdRaw = (entry['vod_douban_id'] ?? '').toString().trim();
      final doubanId = doubanIdRaw == '0' ? '' : doubanIdRaw;

      final cleanContent = HtmlCleaner.cleanSynopsis(
        (entry['vod_content'] ?? '').toString(),
      );
      final cleanBlurb = HtmlCleaner.cleanSynopsis(
        (entry['vod_blurb'] ?? '').toString(),
      );
      final summary = HtmlCleaner.pickBetterSynopsis(cleanContent, cleanBlurb);

      final video = VideoItem(
        normalizedKey: TextNormalizer.canonicalTitleKey(title),
        title: title,
        subtitle: (entry['vod_sub'] ?? '').toString().trim(),
        coverUrl: (entry['vod_pic'] ?? '').toString().trim(),
        typeName: typeName,
        year: (entry['vod_year'] ?? '').toString().trim(),
        releaseDate: (entry['vod_pubdate'] ?? '').toString().trim(),
        area: (entry['vod_area'] ?? '').toString().trim(),
        director: (entry['vod_director'] ?? '').toString().trim(),
        actors: (entry['vod_actor'] ?? '').toString().trim(),
        remarks: (entry['vod_remarks'] ?? '').toString().trim(),
        score: score,
        doubanId: doubanId,
        tags: (entry['vod_tag'] ?? entry['vod_class'] ?? '').toString().trim(),
        summary: summary,
        primarySourceName: sourceName,
        updatedAt: nowMs,
      );

      final lines = groups
          .map(
            (g) => VideoSourceLine(
              videoId: 0,
              sourceId: sourceId,
              sourceName: sourceName,
              playFrom: g.playFrom,
              playUrlRaw: g.playUrlRaw,
              downUrlRaw: g.downUrlRaw,
              remoteVodId: remoteVodId,
              updatedAt: nowMs,
            ),
          )
          .toList();

      records.add(MacCmsVodRecord(video: video, lines: lines));
    }

    return (
      records: records,
      page: page,
      pageCount: pageCount,
      total: total,
    );
  }

  static ({
    List<MacCmsVodRecord> records,
    int page,
    int pageCount,
    int total,
  }) _parseXmlPayload(
    String rawBody, {
    required int? sourceId,
    required String sourceName,
    required int nowMs,
    required int fallbackPage,
  }) {
    final doc = XmlDocument.parse(rawBody);
    final listEl = doc.findAllElements('list').firstOrNull;
    final page = int.tryParse(listEl?.getAttribute('page') ?? '') ?? fallbackPage;
    final pageCount = int.tryParse(listEl?.getAttribute('pagecount') ?? '') ?? 1;
    final total = int.tryParse(listEl?.getAttribute('recordcount') ?? '') ?? 0;

    final records = <MacCmsVodRecord>[];
    for (final v in doc.findAllElements('video')) {
      String textOf(String tag) =>
          v.findElements(tag).firstOrNull?.innerText.trim() ?? '';

      final title = textOf('name');
      if (title.isEmpty) continue;
      final typeName = textOf('type');
      if (_isBlockedType(typeName)) continue;

      final ddNodes = v.findAllElements('dd');
      final fromList = <String>[];
      final urlList = <String>[];
      for (final dd in ddNodes) {
        final flag = dd.getAttribute('flag')?.trim() ?? '默认线路';
        final content = dd.innerText.trim();
        if (content.isEmpty) continue;
        fromList.add(flag);
        urlList.add(content);
      }

      final groups = EpisodeParser.parsePlayGroups(
        playFromRaw: fromList.join(r'$$$'),
        playUrlRaw: urlList.join(r'$$$'),
      );
      if (groups.isEmpty) continue;

      final video = VideoItem(
        normalizedKey: TextNormalizer.canonicalTitleKey(title),
        title: title,
        coverUrl: textOf('pic'),
        typeName: typeName,
        year: textOf('year'),
        area: textOf('area'),
        director: textOf('director'),
        actors: textOf('actor'),
        remarks: textOf('note'),
        summary: HtmlCleaner.cleanSynopsis(textOf('des')),
        primarySourceName: sourceName,
        updatedAt: nowMs,
      );

      final remoteId = textOf('id');
      final lines = groups
          .map(
            (g) => VideoSourceLine(
              videoId: 0,
              sourceId: sourceId,
              sourceName: sourceName,
              playFrom: g.playFrom,
              playUrlRaw: g.playUrlRaw,
              remoteVodId: remoteId,
              updatedAt: nowMs,
            ),
          )
          .toList();

      records.add(MacCmsVodRecord(video: video, lines: lines));
    }

    return (
      records: records,
      page: page,
      pageCount: pageCount,
      total: total == 0 ? records.length : total,
    );
  }
}
