import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/ui/responsive.dart';
import '../../data/db/app_database.dart';
import '../../data/models/celebrity_models.dart';
import '../../data/models/chart_models.dart';
import '../../data/models/media_models.dart';
import '../../data/models/video_models.dart';
import '../../services/celebrity_service.dart';
import '../../services/community_comment_service.dart';
import '../../services/download_manager.dart';
import '../../services/search_engine.dart';
import '../../services/series_auto_download_service.dart';
import '../../services/stream_speed_tester.dart';
import '../widgets/app_snack_bar.dart';
import '../widgets/cast_sheet.dart';
import '../widgets/community_reviews_section.dart';
import '../widgets/credits_section.dart';
import '../widgets/episode_picker_section.dart';
import '../widgets/loading_progress_bar.dart';
import '../widgets/poster_image.dart';
import '../widgets/skeleton.dart';
import '../widgets/swipe_navigation.dart';
import 'home_shell.dart';
import 'library_page.dart';
import 'player_page.dart';

class VideoDetailPage extends StatefulWidget {
  const VideoDetailPage._({
    this.initialVideo,
    this.chartEntry,
    this.fetchFreshSources = true,
  });

  factory VideoDetailPage.fromVideo({
    required VideoItem video,
    bool fetchFreshSources = true,
  }) =>
      VideoDetailPage._(
        initialVideo: video,
        fetchFreshSources: fetchFreshSources,
      );

  factory VideoDetailPage.fromChart({required ChartEntry entry}) =>
      VideoDetailPage._(chartEntry: entry, fetchFreshSources: true);

  final VideoItem? initialVideo;
  final ChartEntry? chartEntry;
  final bool fetchFreshSources;

  @override
  State<VideoDetailPage> createState() => _VideoDetailPageState();
}

class _VideoDetailPageState extends State<VideoDetailPage> {
  VideoItem? _video;
  int? _storedVideoId;
  WatchHistoryEntry? _history;
  bool _isInLibrary = false;
  bool _hydrating = true;
  bool _resolvingSources = false;
  int _resolveDone = 0;
  int _resolveTotal = 0;
  bool _speedTesting = false;
  int _speedDone = 0;
  int _speedTotal = 0;
  bool _synopsisLoading = false;
  bool _epMetaLoading = false;
  List<CelebrityCredit> _castCredits = const [];
  bool _loadingCast = false;
  CancelToken? _castToken;
  int _selectedSourceIdx = 0;
  String? _userSelectedSourceKey;
  bool _episodeSortDescending = false;
  int _refreshSeq = 0;
  Map<int, String> _episodeNames = const {};
  String _remoteSynopsis = '';
  CancelToken? _cancelToken;
  CancelToken? _speedToken;
  CancelToken? _epMetaToken;
  CancelToken? _synopsisToken;

  String _sourceIdentity(VideoSourceLine s) => '${s.sourceName}|${s.playFrom}';

  List<String> _distinctSourceNames(List<VideoSourceLine> list) {
    final counts = <String, int>{};
    return [
      for (final s in list)
        () {
          final c = (counts[s.sourceName] ?? 0) + 1;
          counts[s.sourceName] = c;
          return c == 1 ? s.sourceName : '${s.sourceName} $c';
        }(),
    ];
  }

  String get _title {
    final c = widget.chartEntry?.title ?? '';
    if (c.isNotEmpty) return c;
    return _video?.title ?? '';
  }

  String get _coverUrl {
    final c = widget.chartEntry?.coverUrl ?? '';
    if (c.isNotEmpty) return c;
    return _video?.coverUrl ?? '';
  }

  String get _score {
    final c = widget.chartEntry?.score ?? '';
    if (c.isNotEmpty) return c;
    return _video?.score ?? '';
  }

  String get _displayDate {
    final v = _video?.displayDate ?? '';
    if (v.isNotEmpty) return v;
    return widget.chartEntry?.displayDate ?? '';
  }

  String get _region {
    final v = _video?.area ?? '';
    if (v.isNotEmpty) return v;
    return widget.chartEntry?.region ?? '';
  }

  String get _genres {
    final c = widget.chartEntry?.genres ?? '';
    if (c.isNotEmpty) return c;
    return _video?.typeName ?? '';
  }

  String get _director {
    final v = _video?.director ?? '';
    if (v.isNotEmpty) return v;
    return widget.chartEntry?.director ?? '';
  }

  String get _actors {
    final v = _video?.actors ?? '';
    if (v.isNotEmpty) return v;
    return widget.chartEntry?.actors ?? '';
  }

  String get _summary {
    final v = HtmlCleaner.cleanSynopsis(_video?.summary);
    if (v.isNotEmpty) return v;
    final remote = HtmlCleaner.cleanSynopsis(_remoteSynopsis);
    if (remote.isNotEmpty) return remote;
    return HtmlCleaner.cleanSynopsis(widget.chartEntry?.quote);
  }

  List<VideoSourceLine> get _sources => _video?.sources ?? const [];

  VideoSourceLine? get _activeSource =>
      (_selectedSourceIdx >= 0 && _selectedSourceIdx < _sources.length)
          ? _sources[_selectedSourceIdx]
          : null;

  @override
  void initState() {
    super.initState();
    _storedVideoId = widget.initialVideo?.id;
    _video = widget.fetchFreshSources
        ? widget.initialVideo?.copyWith(sources: const [])
        : widget.initialVideo;
    // 本地信息、片源匹配、简介、分集标题、演员表与评论区并行加载，互不阻塞
    _loadSynopsisIfMissing();
    _loadEpisodeTitlesIfMulti();
    _loadCastCredits();
    _hydrate();
  }

  Future<void> _loadCastCredits() async {
    if (_loadingCast) return;
    final svc = context.read<CelebrityService?>();
    if (svc == null) return;
    final doubanId = _video?.doubanId.isNotEmpty == true
        ? _video!.doubanId.trim()
        : (widget.chartEntry?.doubanId.trim() ?? '');
    _loadingCast = true;
    if (mounted) setState(() {});
    _castToken?.cancel();
    final token = CancelToken();
    _castToken = token;
    try {
      final credits = await svc.fetchVideoCredits(
        doubanId: doubanId,
        title: _title,
        cancelToken: token,
      );
      if (!mounted || token.isCancelled) return;
      if (credits.isNotEmpty) {
        setState(() => _castCredits = credits);
      }
    } catch (_) {
    } finally {
      if (mounted && identical(_castToken, token)) {
        setState(() => _loadingCast = false);
      }
    }
  }

  Future<void> _hydrate() async {
    final db = AppDatabase.instance;

    // 仅从本地库查询入库状态与观看进度，绝不复用过期缓存片源，所有片源实时获取
    VideoItem? stored;
    WatchHistoryEntry? hist;
    final hintId = _storedVideoId;
    if (hintId != null) {
      final localResults = await Future.wait([
        db.getVideoById(hintId),
        db.getWatchHistoryForVideo(hintId),
      ]);
      stored = localResults[0] as VideoItem?;
      hist = localResults[1] as WatchHistoryEntry?;
    } else {
      if (_title.isNotEmpty) {
        stored = await db.findVideoByTitleOrDouban(
          title: _title,
          doubanId: _video?.doubanId.isNotEmpty == true
              ? _video!.doubanId
              : widget.chartEntry?.doubanId,
        );
      }
      if (stored != null) {
        final vid = _video?.id ?? stored.id ?? _storedVideoId;
        if (vid != null) hist = await db.getWatchHistoryForVideo(vid);
      }
    }

    if (stored != null && widget.chartEntry != null) {
      final score = MultiSourceSearchEngine.scoreChartCandidateMatch(
        widget.chartEntry!,
        stored,
      );
      if (score < 0) {
        stored = null;
        hist = null;
      }
    }

    if (stored != null) {
      _storedVideoId = stored.id;
      _isInLibrary = stored.inLibrary;
      if (_video != null && _video!.id == null) {
        _video = _video!.copyWith(id: stored.id, inLibrary: stored.inLibrary);
      }
      if (hist == null) {
        final vid = _video?.id ?? _storedVideoId;
        if (vid != null) hist = await db.getWatchHistoryForVideo(vid);
      }
    }

    if (!mounted) return;
    setState(() {
      _history = hist;
      if (_sources.isNotEmpty) _hydrating = false;
    });

    if (widget.fetchFreshSources || _sources.isEmpty) {
      unawaited(_matchRemoteSources());
    } else if (mounted && _hydrating) {
      setState(() => _hydrating = false);
    }
  }

  void _loadSynopsisIfMissing() {
    if (_synopsisLoading ||
        HtmlCleaner.cleanSynopsis(_video?.summary).isNotEmpty ||
        HtmlCleaner.cleanSynopsis(_remoteSynopsis).isNotEmpty ||
        _title.isEmpty) {
      return;
    }
    _synopsisLoading = true;
    _synopsisToken?.cancel();
    final token = CancelToken();
    _synopsisToken = token;
    context
        .read<CommunityCommentService>()
        .fetchVideoSynopsis(
          title: _title,
          doubanId: _video?.doubanId.isNotEmpty == true
              ? _video!.doubanId
              : (widget.chartEntry?.doubanId ?? ''),
          cancelToken: token,
        )
        .then((intro) {
          if (!mounted || token.isCancelled || intro.isEmpty) return;
          setState(() => _remoteSynopsis = intro);
        })
        .whenComplete(() {
          if (identical(_synopsisToken, token)) {
            _synopsisLoading = false;
          }
        });
  }

  void _loadEpisodeTitlesIfMulti() {
    if (_epMetaLoading || _episodeNames.isNotEmpty || _title.isEmpty) return;
    final maxEps = _sources.fold<int>(
      0,
      (best, s) => s.episodes.length > best ? s.episodes.length : best,
    );
    if (maxEps <= 1) return;
    _epMetaLoading = true;
    _epMetaToken?.cancel();
    final token = CancelToken();
    _epMetaToken = token;
    context
        .read<CommunityCommentService>()
        .fetchEpisodeTitles(title: _title, cancelToken: token)
        .then((names) {
          if (!mounted || token.isCancelled || names.isEmpty) return;
          setState(() => _episodeNames = names);
        })
        .whenComplete(() {
          if (identical(_epMetaToken, token)) {
            _epMetaLoading = false;
          }
        });
  }

  Future<void> _matchRemoteSources({bool fullScan = false}) async {
    if (_resolvingSources) return;
    _cancelToken?.cancel();
    final token = CancelToken();
    _cancelToken = token;

    setState(() {
      _resolvingSources = true;
      _resolveDone = 0;
      _resolveTotal = 0;
      if (fullScan) {
        _refreshSeq++;
        _remoteSynopsis = '';
        if (_video != null) {
          _video = _video!.copyWith(sources: const [], summary: '');
        }
      }
    });
    final engine = context.read<MultiSourceSearchEngine>();

    final entry = widget.chartEntry ??
        ChartEntry(
          chartKey: '',
          rank: 0,
          doubanId: _video?.doubanId ?? '',
          title: _title,
          coverUrl: _coverUrl,
          score: _score,
          year: _video?.year ?? '',
          releaseDate: _video?.releaseDate ?? '',
          region: _region,
          genres: _genres,
          director: _director,
          actors: _actors,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );

    void applyMatched(VideoItem incoming) {
      if (!mounted || token.isCancelled) return;
      final merged = incoming.copyWith(
        id: _video?.id ?? _storedVideoId ?? incoming.id,
        inLibrary: _isInLibrary,
        summary: HtmlCleaner.pickBetterSynopsis(
          incoming.summary,
          _video?.summary ?? '',
        ),
      );
      // 尊重用户已手动选中的线路；未手动选择时默认跟随最快/首个达标线路
      final keptIdx = _userSelectedSourceKey != null
          ? merged.sources
              .indexWhere((s) => _sourceIdentity(s) == _userSelectedSourceKey)
          : -1;
      setState(() {
        _video = merged;
        if (merged.sources.isNotEmpty) {
          _hydrating = false;
        }
        if (keptIdx >= 0) {
          _selectedSourceIdx = keptIdx;
        } else {
          _selectedSourceIdx = 0;
        }
      });
      _loadEpisodeTitlesIfMulti();
    }

    final matched = await engine.resolvePlayableForChartEntry(
      entry,
      cancelToken: token,
      autoSave: false,
      autoSpeedTest: false,
      probeInlineForFastSource: true,
      stopOnExpectedSpeed: !fullScan,
      minSourcesBeforeEarlyStop: 3,
      earlyStopGrace: const Duration(milliseconds: 700),
      onProgress: (done, total) {
        if (!mounted || token.isCancelled) return;
        setState(() {
          _resolveDone = done;
          _resolveTotal = total;
        });
      },
      onPartial: applyMatched,
    );

    if (!mounted || token.isCancelled) return;
    if (matched != null) {
      applyMatched(matched);
    }
    setState(() {
      _resolvingSources = false;
      _hydrating = false;
      _resolveDone = 0;
      _resolveTotal = 0;
    });
    _loadSynopsisIfMissing();
    if (_castCredits.isEmpty && !_loadingCast) {
      _loadCastCredits();
    }
  }

  Future<void> _runSpeedTest() async {
    if (_sources.isEmpty || _speedTesting) return;
    _speedToken?.cancel();
    final token = CancelToken();
    _speedToken = token;

    setState(() {
      _speedTesting = true;
      _speedDone = 0;
      _speedTotal = _sources.length;
    });
    final tester = context.read<MultiSourceSearchEngine>().speedTester;
    final sorted = await tester.testAndSortLines(
      _sources,
      cancelToken: token,
      onStep: (done, total) {
        if (!mounted || token.isCancelled) return;
        setState(() {
          _speedDone = done;
          _speedTotal = total;
        });
      },
      onProgress: (partial) {
        if (!mounted || token.isCancelled) return;
        final activeKey = _userSelectedSourceKey ??
            (_activeSource != null ? _sourceIdentity(_activeSource!) : null);
        final keptIdx = activeKey != null
            ? partial.indexWhere((s) => _sourceIdentity(s) == activeKey)
            : -1;
        setState(() {
          _video = _video?.copyWith(sources: partial);
          if (keptIdx >= 0) {
            _selectedSourceIdx = keptIdx;
          } else if (_selectedSourceIdx >= partial.length) {
            _selectedSourceIdx = 0;
          }
        });
      },
    );

    if (!mounted || token.isCancelled) return;
    final activeKey = _userSelectedSourceKey ??
        (_activeSource != null ? _sourceIdentity(_activeSource!) : null);
    final keptIdx = activeKey != null
        ? sorted.indexWhere((s) => _sourceIdentity(s) == activeKey)
        : -1;
    setState(() {
      _video = _video?.copyWith(sources: sorted);
      if (keptIdx >= 0) {
        _selectedSourceIdx = keptIdx;
      } else if (_selectedSourceIdx >= sorted.length) {
        _selectedSourceIdx = 0;
      }
      _speedTesting = false;
    });
  }

  Future<bool> _confirmDestructive({
    required String title,
    required String content,
    String confirmLabel = '删除',
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _toggleLibrary() async {
    final db = AppDatabase.instance;
    final libId = _video?.id ?? _storedVideoId;
    if (_isInLibrary && libId != null) {
      final ok = await _confirmDestructive(
        title: '移出片库',
        content: '将「$_title」移出片库，离线下载与观看记录不会删除。',
        confirmLabel: '移出',
      );
      if (!ok || !mounted) return;
      await db.setVideoInLibrary(libId, false);
      if (!mounted) return;
      setState(() {
        _isInLibrary = false;
        _video = _video?.copyWith(inLibrary: false);
      });
      AppSnackBar.show(context, '已移出片库');
      return;
    }

    final base = (_video ??
            VideoItem(
              normalizedKey: TextNormalizer.canonicalTitleKey(_title),
              title: _title,
              coverUrl: _coverUrl,
              typeName: _genres,
              year: widget.chartEntry?.year ?? '',
              releaseDate: widget.chartEntry?.releaseDate ?? '',
              area: _region,
              director: _director,
              actors: _actors,
              score: _score,
              doubanId: widget.chartEntry?.doubanId ?? '',
              summary: _summary,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ))
        .copyWith(summary: _summary);

    final saved = await context
        .read<MultiSourceSearchEngine>()
        .saveVideoToLibrary(base);
    if (!mounted) return;
    setState(() {
      _video = saved;
      _storedVideoId = saved.id;
      _isInLibrary = true;
    });
    AppSnackBar.show(
      context,
      '已加入片库 ${saved.title}',
      actionLabel: '去查看',
      onAction: () => HomeShell.jumpToLibrary(LibrarySection.saved),
    );
  }

  Future<void> _refreshHistoryAfterPlayer() async {
    if (!mounted) return;
    final db = AppDatabase.instance;
    var vid = _video?.id ?? _storedVideoId;
    if (vid == null && _title.isNotEmpty) {
      try {
        final stored = await db.findVideoByTitleOrDouban(
          title: _title,
          doubanId: _video?.doubanId.isNotEmpty == true
              ? _video!.doubanId
              : widget.chartEntry?.doubanId,
        );
        if (stored != null) {
          vid = stored.id;
          if (mounted) {
            final storedId = stored.id;
            setState(() {
              _storedVideoId = storedId;
              if (_video != null && _video!.id == null) {
                _video = _video!.copyWith(id: storedId);
              }
            });
          }
        }
      } catch (_) {}
    }
    if (vid == null) return;
    WatchHistoryEntry? hist;
    try {
      hist = await db.getWatchHistoryForVideo(vid);
    } catch (_) {}
    if (!mounted) return;
    setState(() => _history = hist);
  }

  void _openPlayer({
    int? sourceIdx,
    int? episodeIdx,
    int initialPosMs = 0,
  }) {
    final sIdx = sourceIdx ?? _selectedSourceIdx;
    if (sIdx < 0 || sIdx >= _sources.length) return;
    final eps = _sources[sIdx].episodes;
    if (eps.isEmpty) return;
    final eIdx = (episodeIdx ?? 0).clamp(0, eps.length - 1);

    Navigator.of(context)
        .push(
      SmoothPageRoute<void>(
        builder: (_) => PlayerPage(
          title: _title,
          mediaUrl: eps[eIdx].url,
          video: _video,
          sourceIndex: sIdx,
          episodeIndex: eIdx,
          episodeSortDescending: _episodeSortDescending,
          initialPositionMs: initialPosMs,
        ),
      ),
    )
        .then((_) => _refreshHistoryAfterPlayer());
  }

  void _playDefaultOrResume() {
    if (_sources.isEmpty) return;
    if (_history != null) {
      if (_userSelectedSourceKey != null && _activeSource != null) {
        // 用户手动点选了线路时，优先尊重用户当前选择
        final eps = _activeSource!.episodes;
        if (eps.isNotEmpty) {
          final byTitle = eps.indexWhere(
            (e) => e.title.trim() == _history!.episodeTitle.trim(),
          );
          final epIdx = byTitle >= 0
              ? byTitle
              : _history!.episodeIndex.clamp(0, eps.length - 1);
          _openPlayer(
            sourceIdx: _selectedSourceIdx,
            episodeIdx: epIdx,
            initialPosMs: _history!.positionMs,
          );
        }
        return;
      }
      final selection = StreamSpeedTester.pickBestResumeLine(
        sources: _sources,
        history: _history!,
        fallbackSourceIndex: _selectedSourceIdx,
      );
      if (selection != null) {
        if (_selectedSourceIdx != selection.sourceIndex) {
          setState(() => _selectedSourceIdx = selection.sourceIndex);
        }
        _openPlayer(
          sourceIdx: selection.sourceIndex,
          episodeIdx: selection.episodeIndex,
          initialPosMs: _history!.positionMs,
        );
        return;
      }
    }
    _openPlayer(sourceIdx: _selectedSourceIdx, episodeIdx: 0);
  }

  Future<void> _downloadEpisode(EpisodeItem ep) async {
    await _downloadEpisodesBatch([ep]);
  }

  Future<void> _downloadEpisodesBatch(List<EpisodeItem> eps) async {
    if (eps.isEmpty) return;
    final dm = context.read<DownloadManager>();
    final srcName = _activeSource?.sourceName ?? '网络源';

    // 下载前静默落盘影片元数据（保持 inLibrary 原值），确保离线播放可显示简介与记录进度
    var videoId = _video?.id;
    if (_video != null && (videoId == null || _summary.isNotEmpty)) {
      try {
        final saved = await AppDatabase.instance.upsertVideoWithSources(
          _video!.copyWith(
            summary: _summary,
            doubanId: _video!.doubanId.isNotEmpty
                ? _video!.doubanId
                : (widget.chartEntry?.doubanId ?? ''),
          ),
          _video!.sources,
          inLibrary: _isInLibrary,
        );
        videoId = saved.id;
        if (mounted) _video = saved;
      } catch (_) {}
    }

    var added = 0;
    String? blockedBy;

    for (var i = 0; i < eps.length; i++) {
      final ep = eps[i];
      final res = await dm.enqueue(
        videoId: videoId,
        videoTitle: _title,
        coverUrl: _coverUrl,
        episodeTitle: ep.title,
        sourceName: srcName,
        sourceUrl: ep.url,
        startImmediately: i == 0,
      );
      if (res.isBlocked) {
        blockedBy = res.blockedBySource;
        break;
      }
      if (!res.alreadyExists) added++;
    }
    if (!mounted) return;
    if (blockedBy != null) {
      AppSnackBar.show(
        context,
        '已使用「$blockedBy」下载，请先删除旧下载后再切换片源',
      );
      return;
    }
    AppSnackBar.show(
      context,
      DownloadManager.formatEnqueuedMessage(
        videoTitle: _title,
        episodeTitle: eps.first.title,
        addedCount: added,
        alreadyExists: added == 0,
      ),
      actionLabel: '去查看',
      onAction: () => HomeShell.jumpToLibrary(LibrarySection.downloads),
    );
  }

  void _openCastDefault() {
    final eps = _activeSource?.episodes ?? const [];
    if (eps.isEmpty) return;
    final ep = eps.first;
    CastSheet.show(
      context,
      title: '$_title ${ep.title}',
      mediaUrl: ep.url,
    );
  }

  Future<bool> _toggleAutoDownloadLatest(bool enable) async {
    final svc = context.read<SeriesAutoDownloadService?>();
    if (svc == null) return false;
    final groupKey = DownloadManager.buildVideoGroupKey(
      videoTitle: _title,
      videoId: _video?.id,
    );

    if (!enable) {
      final ok = await _confirmDestructive(
        title: '关闭追片下载',
        content: '将移除「$_title」的追片规则，之后不再自动检查更新。',
        confirmLabel: '移除',
      );
      if (!ok || !mounted) return false;
      await svc.unsubscribe(groupKey);
      if (mounted) {
        AppSnackBar.show(context, '已关闭追片下载');
      }
      return true;
    }

    final activeLine = _activeSource;

    var baseVideo = _video ??
        VideoItem(
          normalizedKey: TextNormalizer.canonicalTitleKey(_title),
          title: _title,
          coverUrl: _coverUrl,
          typeName: _genres,
          year: widget.chartEntry?.year ?? '',
          releaseDate: widget.chartEntry?.releaseDate ?? '',
          area: _region,
          director: _director,
          actors: _actors,
          score: _score,
          doubanId: widget.chartEntry?.doubanId ?? '',
          summary: _summary,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
          sources: _sources,
        );
    // 落盘影片完整元数据（年份/导演/主演/豆瓣ID，保持 inLibrary 原值），便于无片源追片后台精准核验
    try {
      baseVideo = await AppDatabase.instance.upsertVideoWithSources(
        baseVideo.copyWith(
          summary: _summary,
          year: baseVideo.year.isNotEmpty
              ? baseVideo.year
              : (widget.chartEntry?.year ?? ''),
          releaseDate: baseVideo.releaseDate.isNotEmpty
              ? baseVideo.releaseDate
              : (widget.chartEntry?.releaseDate ?? ''),
          director: baseVideo.director.isNotEmpty
              ? baseVideo.director
              : _director,
          actors: baseVideo.actors.isNotEmpty ? baseVideo.actors : _actors,
          doubanId: baseVideo.doubanId.isNotEmpty
              ? baseVideo.doubanId
              : (widget.chartEntry?.doubanId ?? ''),
        ),
        baseVideo.sources,
        inLibrary: _isInLibrary,
      );
      if (mounted) _video = baseVideo;
    } catch (_) {}

    final res = await svc.subscribe(video: baseVideo, sourceLine: activeLine);
    if (!mounted) return false;
    if (res.blockedBySource != null) {
      AppSnackBar.show(
        context,
        '已使用「${res.blockedBySource}」下载，请先切回该片源或删除旧下载',
      );
      return false;
    }
    AppSnackBar.show(
      context,
      '已开启追片下载 $_title',
      actionLabel: '去查看',
      onAction: () => HomeShell.jumpToLibrary(LibrarySection.following),
    );
    return true;
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _speedToken?.cancel();
    _epMetaToken?.cancel();
    _synopsisToken?.cancel();
    _castToken?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final episodes = _activeSource?.episodes ?? const [];
    final seriesSvc = context.watch<SeriesAutoDownloadService?>();
    final groupKey = DownloadManager.buildVideoGroupKey(
      videoTitle: _title,
      videoId: _video?.id,
    );
    final activeSub = seriesSvc?.ruleForGroup(groupKey);
    final isAutoDownloadOn = activeSub != null &&
        activeSub.enabled &&
        !activeSub.isEffectivelyCompleted;
    final isTrailerOnly = SeriesAutoDownloadRule.isTrailerOnlyEpisodes(
      episodes,
      remarks: _video?.remarks ?? '',
    );
    final showAutoDownloadWhenEmpty =
        !_hydrating && !_resolvingSources && _sources.isEmpty;
    // 所有影片均提供追片下载开关，避免漏掉后续补档、新集或新资源
    final showAutoDownloadBar = _sources.isNotEmpty;
    final fallbackCast = CelebrityCredit.fallbackFromMetadata(
      director: _director,
      actors: _actors,
    );
    final displayCast =
        _castCredits.isNotEmpty ? _castCredits : fallbackCast;

    return SwipeBackWrapper(
      child: Scaffold(
        appBar: AppBar(
        title: Text(_title),
        actions: [
          IconButton(
            tooltip: _isInLibrary ? '移出片库' : '加入片库',
            onPressed: _toggleLibrary,
            icon: Icon(
              _isInLibrary
                  ? Icons.library_add_check_rounded
                  : Icons.library_add_outlined,
              color: _isInLibrary ? cs.primary : null,
            ),
          ),
          IconButton(
            tooltip: '重新搜源',
            onPressed: _resolvingSources
                ? null
                : () => _matchRemoteSources(fullScan: true),
            icon: const Icon(Icons.sync_rounded),
          ),
        ],
      ),
      body: ResponsiveCenter(
        maxWidth: 1040,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PosterImage(
                url: _coverUrl,
                width: 112,
                height: 160,
                borderRadius: 10,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _title,
                      style: tt.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if ((_video?.subtitle ?? '').isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        _video!.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (_score.isNotEmpty && _score != '0.0')
                          _MetaPill(text: '评分 $_score', highlighted: true),
                        if (_displayDate.isNotEmpty)
                          _MetaPill(text: _displayDate),
                        if (_region.isNotEmpty) _MetaPill(text: _region),
                        if ((_video?.remarks ?? '').isNotEmpty)
                          _MetaPill(text: _video!.remarks),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (_genres.isNotEmpty)
                      _MetaLine(label: '类型', value: _genres),
                    if (_director.isNotEmpty)
                      _MetaLine(label: '导演', value: _director),
                    if (_actors.isNotEmpty)
                      _MetaLine(label: '主演', value: _actors, maxLines: 2),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _sources.isEmpty ? null : _playDefaultOrResume,
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: Text(
                    _history != null
                        ? '继续 ${_history!.episodeTitle}'
                        : '播放',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                onPressed: _toggleLibrary,
                child: Text(_isInLibrary ? '已入库' : '加入片库'),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: '投屏',
                onPressed: episodes.isEmpty ? null : _openCastDefault,
                icon: const Icon(Icons.cast_rounded, size: 20),
              ),
              const SizedBox(width: 6),
              IconButton.filledTonal(
                tooltip: '下载',
                onPressed: episodes.isEmpty
                    ? null
                    : () => _downloadEpisode(episodes.first),
                icon: const Icon(Icons.download_rounded, size: 20),
              ),
            ],
          ),
          if (displayCast.isNotEmpty || _loadingCast) ...[
            const SizedBox(height: 16),
            CreditsSection(
              credits: displayCast,
              loading: _loadingCast,
              subjectDoubanId: _video?.doubanId.isNotEmpty == true
                  ? _video!.doubanId
                  : (widget.chartEntry?.doubanId ?? ''),
            ),
          ],
          if ((_hydrating || _resolvingSources) && _sources.isEmpty) ...[
            const SizedBox(height: 12),
            LoadingProgressBar(
              label: '匹配片源',
              progress:
                  _resolveTotal > 0 ? _resolveDone / _resolveTotal : null,
              detail:
                  _resolveTotal > 0 ? '$_resolveDone/$_resolveTotal' : null,
              padding: EdgeInsets.zero,
            ),
            const SkeletonSourcesAndEpisodes(),
          ],
          if (_resolvingSources && _sources.isNotEmpty) ...[
            const SizedBox(height: 12),
            LoadingProgressBar(
              label: '匹配片源',
              progress:
                  _resolveTotal > 0 ? _resolveDone / _resolveTotal : null,
              detail:
                  _resolveTotal > 0 ? '$_resolveDone/$_resolveTotal' : null,
              padding: EdgeInsets.zero,
            ),
          ],
          if (showAutoDownloadWhenEmpty) ...[
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '暂未找到可播片源',
                        style: tt.bodyMedium?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _matchRemoteSources,
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            _buildAutoDownloadToggleCard(
              cs: cs,
              tt: tt,
              isOn: isAutoDownloadOn,
              statusLabel: isTrailerOnly
                  ? '待上映'
                  : (isAutoDownloadOn ? '待上线' : ''),
            ),
          ],
          if (_sources.isNotEmpty) ...[
            const SizedBox(height: 18),
            Row(
              children: [
                Text(
                  '来源 (${_sources.length})',
                  style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: _speedTesting ? null : _runSpeedTest,
                  icon: const Icon(Icons.speed_rounded, size: 16),
                  label: Text(_speedTesting ? '测速中' : '测速排序'),
                ),
              ],
            ),
            if (_speedTesting)
              LoadingProgressBar(
                label: '线路测速',
                progress: _speedTotal > 0 ? _speedDone / _speedTotal : null,
                detail: _speedTotal > 0 ? '$_speedDone/$_speedTotal' : null,
                padding: const EdgeInsets.only(bottom: 6),
              ),
            const SizedBox(height: 6),
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              alignment: Alignment.centerLeft,
              child: HorizontalSwipeExclusion(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  physics: const ClampingScrollPhysics(),
                  child: Builder(
                    builder: (_) {
                      final distinctNames = _distinctSourceNames(_sources);
                      return Row(
                        children: [
                          for (var i = 0; i < _sources.length; i++)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                showCheckmark: false,
                                visualDensity: VisualDensity.compact,
                                label: Text(
                                  _sources[i].hasSpeedResult
                                      ? '${distinctNames[i]} ${_sources[i].speedBadgeText}'
                                      : distinctNames[i],
                                ),
                                selected: i == _selectedSourceIdx,
                                onSelected: (_) {
                                  if (i == _selectedSourceIdx) return;
                                  setState(() {
                                    _selectedSourceIdx = i;
                                    _userSelectedSourceKey =
                                        _sourceIdentity(_sources[i]);
                                  });
                                  _playDefaultOrResume();
                                },
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            EpisodePickerSection(
              episodes: episodes,
              activeIndex: _history?.episodeIndex,
              activeTitle: _history?.episodeTitle,
              episodeNames: _episodeNames,
              initialDescending: _episodeSortDescending,
              onDescendingChanged: (v) => _episodeSortDescending = v,
              onSelectEpisode: (epIdx) => _openPlayer(
                sourceIdx: _selectedSourceIdx,
                episodeIdx: epIdx,
              ),
              trailing: episodes.isNotEmpty
                  ? TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => _showBatchDownloadSheet(episodes),
                      icon: const Icon(
                        Icons.download_for_offline_outlined,
                        size: 17,
                      ),
                      label: const Text('批量下载'),
                    )
                  : null,
            ),
            if (showAutoDownloadBar) ...[
              const SizedBox(height: 10),
              _buildAutoDownloadToggleCard(
                cs: cs,
                tt: tt,
                isOn: isAutoDownloadOn,
                statusLabel: isTrailerOnly
                    ? '待上映'
                    : (isAutoDownloadOn ? activeSub.sourceName : ''),
              ),
            ],
          ],
          if (_summary.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text(
              '简介',
              style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              _summary,
              style: tt.bodyMedium?.copyWith(
                color: cs.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          ],
          if (_title.isNotEmpty) ...[
            const SizedBox(height: 20),
            CommunityReviewsSection(
              key: ValueKey('reviews_$_refreshSeq'),
              title: _title,
              doubanId: _video?.doubanId.isNotEmpty == true
                  ? _video!.doubanId
                  : (widget.chartEntry?.doubanId ?? ''),
            ),
          ],
        ],
      ),
      ),
    ),
    );
  }

  Widget _buildAutoDownloadToggleCard({
    required ColorScheme cs,
    required TextTheme tt,
    required bool isOn,
    required String statusLabel,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isOn
              ? cs.primary.withValues(alpha: 0.45)
              : cs.outlineVariant.withValues(alpha: 0.55),
          width: 0.8,
        ),
      ),
      child: Row(
        children: [
          Icon(
            isOn ? Icons.notifications_active_rounded : Icons.autorenew_rounded,
            size: 18,
            color: isOn ? cs.primary : cs.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '追片下载',
              style: tt.labelLarge?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          if (statusLabel.isNotEmpty) ...[
            Text(
              statusLabel,
              style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
            ),
            const SizedBox(width: 6),
          ],
          Switch(
            value: isOn,
            onChanged: (v) => unawaited(_toggleAutoDownloadLatest(v)),
          ),
        ],
      ),
    );
  }

  int _episodeGridColumns(List<EpisodeItem> episodes) {
    final maxLen = episodes.fold<int>(
      0,
      (prev, e) => e.title.length > prev ? e.title.length : prev,
    );
    return maxLen > 6 ? 3 : 4;
  }

  void _showBatchDownloadSheet(List<EpisodeItem> episodes) {
    final dm = context.read<DownloadManager>();
    final activeSourceName = (_activeSource?.sourceName ?? '').trim();
    final lockedSource = dm.lockedSourceForVideo(
      videoId: _video?.id,
      videoTitle: _title,
    );

    if (lockedSource != null &&
        activeSourceName.isNotEmpty &&
        lockedSource != activeSourceName) {
      final lockedIdx =
          _sources.indexWhere((s) => s.sourceName.trim() == lockedSource);
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('已有其他片源下载'),
          content: Text(
            '当前已使用「$lockedSource」下载本片，请先删除原有下载再切换其他片源。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('知道了'),
            ),
            if (lockedIdx >= 0)
              FilledButton(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  setState(() => _selectedSourceIdx = lockedIdx);
                  final lockedEps = _sources[lockedIdx].episodes;
                  if (lockedEps.isNotEmpty) {
                    _showBatchDownloadSheet(lockedEps);
                  }
                },
                child: Text('切回 $lockedSource'),
              ),
          ],
        ),
      );
      return;
    }

    final existingUrls = dm.tasks.map((t) => t.sourceUrl).toSet();
    final existingTitles = dm.existingEpisodeTitlesForVideo(
      videoId: _video?.id,
      videoTitle: _title,
    );
    bool isAlreadyQueued(EpisodeItem ep) =>
        existingUrls.contains(ep.url) ||
        existingTitles.contains(ep.title.trim());

    final selectableIndices = <int>[
      for (var i = 0; i < episodes.length; i++)
        if (!isAlreadyQueued(episodes[i])) i,
    ];
    final selected = <int>{};
    final cols = _episodeGridColumns(episodes);
    final groupKey = DownloadManager.buildVideoGroupKey(
      videoTitle: _title,
      videoId: _video?.id,
    );
    final seriesSvc = context.read<SeriesAutoDownloadService?>();
    var autoDownloadOn = seriesSvc?.isActiveForGroup(groupKey) ?? false;
    final showAutoToggle = seriesSvc != null;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final tt = Theme.of(ctx).textTheme;

        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final allSelected = selectableIndices.isNotEmpty &&
                selected.length == selectableIndices.length;

            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(
                        '批量下载',
                        style: tt.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (activeSourceName.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          activeSourceName,
                          style: tt.labelMedium?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (selected.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          '已选 ${selected.length}',
                          style: tt.labelMedium?.copyWith(
                            color: cs.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      const Spacer(),
                      if (selectableIndices.isNotEmpty)
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () {
                            setSheetState(() {
                              if (allSelected) {
                                selected.clear();
                              } else {
                                selected
                                  ..clear()
                                  ..addAll(selectableIndices);
                              }
                            });
                          },
                          child: Text(allSelected ? '取消全选' : '全选'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 340),
                    child: GridView.builder(
                      shrinkWrap: true,
                      itemCount: episodes.length,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        mainAxisSpacing: 8,
                        crossAxisSpacing: 8,
                        mainAxisExtent: 40,
                      ),
                      itemBuilder: (_, i) {
                        final ep = episodes[i];
                        final isQueued = isAlreadyQueued(ep);
                        final isSelected = selected.contains(i);

                        return Material(
                          color: isQueued
                              ? cs.surfaceContainerHigh
                              : (isSelected
                                  ? cs.primary
                                  : cs.surfaceContainerLowest),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                            side: BorderSide(
                              color: isQueued
                                  ? Colors.transparent
                                  : (isSelected
                                      ? cs.primary
                                      : cs.outlineVariant),
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: isQueued
                                ? null
                                : () {
                                    setSheetState(() {
                                      if (isSelected) {
                                        selected.remove(i);
                                      } else {
                                        selected.add(i);
                                      }
                                    });
                                  },
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  child: Text(
                                    ep.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: tt.labelMedium?.copyWith(
                                      color: isQueued
                                          ? cs.onSurfaceVariant
                                              .withValues(alpha: 0.65)
                                          : (isSelected
                                              ? cs.onPrimary
                                              : cs.onSurface),
                                      fontWeight: isSelected
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                                if (isQueued)
                                  Positioned(
                                    right: 4,
                                    top: 4,
                                    child: Icon(
                                      Icons.check_rounded,
                                      size: 12,
                                      color: cs.onSurfaceVariant
                                          .withValues(alpha: 0.7),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  if (showAutoToggle) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.autorenew_rounded,
                            size: 17,
                            color: autoDownloadOn
                                ? cs.primary
                                : cs.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '追片下载',
                              style: tt.labelLarge?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Switch(
                            value: autoDownloadOn,
                            onChanged: (v) async {
                              final ok = await _toggleAutoDownloadLatest(v);
                              if (ok && ctx.mounted) {
                                setSheetState(() => autoDownloadOn = v);
                              }
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  FilledButton(
                    onPressed: selected.isEmpty
                        ? null
                        : () {
                            final ordered = selected.toList()..sort();
                            final chosen = [
                              for (final idx in ordered) episodes[idx],
                            ];
                            Navigator.of(ctx).pop();
                            _downloadEpisodesBatch(chosen);
                          },
                    child: Text(
                      selected.isEmpty
                          ? (selectableIndices.isEmpty ? '全部集数已下载' : '选择下载集数')
                          : '下载所选 (${selected.length})',
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({required this.text, this.highlighted = false});

  final String text;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: highlighted ? cs.primaryContainer : cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: highlighted ? FontWeight.w700 : FontWeight.w500,
          color: highlighted ? cs.onPrimaryContainer : cs.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _MetaLine extends StatelessWidget {
  const _MetaLine({
    required this.label,
    required this.value,
    this.maxLines = 1,
  });

  final String label;
  final String value;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Text(
        '$label：$value',
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
      ),
    );
  }
}
