import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import '../../core/platform/native_bridge.dart';
import '../../core/ui/responsive.dart';
import '../../data/db/app_database.dart';
import '../../data/models/ad_filter_models.dart';
import '../../data/models/community_models.dart';
import '../../data/models/media_models.dart';
import '../../data/models/video_models.dart';
import '../../services/community_comment_service.dart';
import '../../services/danmaku_service.dart';
import '../../services/download_manager.dart';
import '../../services/hls_ad_cleaner.dart';
import '../../services/local_media_server.dart';
import '../widgets/ad_segment_preview_dialog.dart';
import '../widgets/app_snack_bar.dart';
import '../widgets/cast_sheet.dart';
import '../widgets/community_reviews_section.dart';
import '../widgets/danmaku_overlay.dart';
import '../widgets/danmaku_settings_panel.dart';
import '../widgets/episode_picker_section.dart';
import '../widgets/loading_progress_bar.dart';
import '../widgets/player_gesture_math.dart';
import '../widgets/swipe_navigation.dart';
import 'home_shell.dart';
import 'library_page.dart';

enum _PlayerHudMode { none, brightness, volume, seek, toast }

enum _QuickPanelMode { none, speed }

class _WatchHistorySnapshot {
  const _WatchHistorySnapshot({
    required this.title,
    required this.coverUrl,
    required this.doubanId,
    required this.sourceName,
    required this.episodeTitle,
    required this.playUrl,
    required this.episodeIndex,
    required this.positionMs,
    required this.durationMs,
    required this.watchedAt,
    required this.video,
    required this.knownVideoId,
  });

  final String title;
  final String coverUrl;
  final String doubanId;
  final String sourceName;
  final String episodeTitle;
  final String playUrl;
  final int episodeIndex;
  final int positionMs;
  final int durationMs;
  final int watchedAt;
  final VideoItem? video;
  final int? knownVideoId;
}

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.title,
    required this.mediaUrl,
    this.video,
    this.episodeTitle,
    this.sourceIndex = 0,
    this.episodeIndex = 0,
    this.episodeSortDescending = false,
    this.isLocalFile = false,
    this.initialPositionMs = 0,
  });

  final String title;
  final String mediaUrl;
  final VideoItem? video;
  final String? episodeTitle;
  final int sourceIndex;
  final int episodeIndex;
  final bool episodeSortDescending;
  final bool isLocalFile;
  final int initialPositionMs;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  VideoPlayerController? _controller;
  final FocusNode _keyboardFocus = FocusNode();

  bool _loading = true;
  String _loadStageLabel = '加载中';
  double? _loadStageProgress;
  bool _isBuffering = false;
  String? _error;
  bool _showControls = true;
  bool _isFullscreen = false;
  bool _isLocked = false;
  bool _showLockHint = false;
  double _speed = 1.0;

  // 倍速长按临时加速
  bool _isLongPressBoosting = false;
  double _speedBeforeBoost = 1.0;
  double _activeBoostSpeed = 2.0;

  // 亮度与系统音量状态（0.0..1.0）
  double _brightness = 0.5;
  double _systemVolume = 0.6;
  double _lastAudibleVolume = 0.6;
  bool _useFallbackDim = false;
  bool _nativeVolumeSupported = true;

  // 手势状态
  double _lastDoubleTapDx = 0;
  PlayerVerticalDragZone? _verticalZone;
  double _verticalBaseValue = 0.5;
  double _verticalAccumDy = 0;
  double _verticalAreaHeight = 240;
  int _verticalDragSeq = 0;
  bool _verticalBaseSyncing = false;

  Duration _seekDragStart = Duration.zero;
  double _seekAccumDx = 0;
  Duration? _seekPreviewPos;
  double? _sliderDragMs;

  // HUD 与快捷面板状态
  _PlayerHudMode _hudMode = _PlayerHudMode.none;
  String _hudToastText = '';
  IconData _hudToastIcon = Icons.info_outline_rounded;
  _QuickPanelMode _quickPanel = _QuickPanelMode.none;

  VideoItem? _video;
  late int _sourceIdx;
  late int _episodeIdx;
  late bool _episodeSortDescending;
  late String _currentUrl;
  late String _currentEpisodeTitle;

  Timer? _hideTimer;
  Timer? _lockHideTimer;
  Timer? _hudHideTimer;
  Timer? _bufferDebounceTimer;
  Timer? _historyTimer;
  Future<void> _historyWriteChain = Future<void>.value();
  int? _historyVideoId;
  bool _autoNextTriggered = false;

  // 多平台合并弹幕 + 广告过滤与时间轴校准 + 分集标题状态
  DanmakuBundle? _danmakuBundle;
  bool _loadingDanmaku = false;
  DanmakuSettings _danmakuSettings = const DanmakuSettings();
  bool _autoSkipAds = true;
  int _danmakuOffsetSec = 0;
  int _danmakuEpisodeOffset = 0;
  int _danmakuSeekSerial = 0;
  HlsCleanResult? _hlsCleanResult;
  final HlsAdCleaner _hlsAdCleaner = HlsAdCleaner();
  CancelToken? _hlsCleanToken;
  bool _showFullscreenDanmakuDrawer = false;
  CancelToken? _danmakuToken;
  Map<int, String> _episodeNames = const {};
  CancelToken? _epMetaToken;
  String _summary = '';
  String _doubanId = '';
  bool _summaryExpanded = false;
  CancelToken? _synopsisToken;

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

  List<VideoSourceLine> get _sources => _video?.sources ?? const [];

  VideoSourceLine? get _activeSource =>
      (_sourceIdx >= 0 && _sourceIdx < _sources.length)
          ? _sources[_sourceIdx]
          : null;

  List<EpisodeItem> get _episodes => _activeSource?.episodes ?? const [];

  bool get _hasPreviousEpisode => _episodeIdx > 0 && _episodes.isNotEmpty;

  bool get _hasNextEpisode => _episodeIdx + 1 < _episodes.length;

  @override
  void initState() {
    super.initState();
    _video = widget.video;
    _sourceIdx = widget.sourceIndex;
    _episodeIdx = widget.episodeIndex;
    _episodeSortDescending = widget.episodeSortDescending;
    _currentUrl = widget.mediaUrl;
    _currentEpisodeTitle = (widget.episodeTitle?.trim().isNotEmpty ?? false)
        ? widget.episodeTitle!.trim()
        : (_episodes.length > _episodeIdx
            ? _episodes[_episodeIdx].title
            : '正片');
    _summary = HtmlCleaner.cleanSynopsis(_video?.summary);
    _doubanId = _video?.doubanId.trim() ?? '';
    NativeBridge.setKeepScreenOn(true);
    _preloadDeviceMediaLevels();
    _loadEpisodeTitlesIfMulti();
    _hydrateVideoSynopsis();
    _bootstrapPlayback();
  }

  Future<void> _hydrateVideoContextIfNeeded() async {
    if (_sources.isNotEmpty) return;
    if (_video != null && (widget.isLocalFile || _video!.sources.isNotEmpty)) {
      return;
    }
    VideoItem? stored;
    try {
      if (_video?.id != null) {
        stored = await AppDatabase.instance.getVideoById(_video!.id!);
      }
      stored ??= await AppDatabase.instance.findVideoByTitleOrDouban(
        title: widget.title,
        doubanId: _doubanId.isNotEmpty ? _doubanId : null,
      );
    } catch (_) {}
    if (!mounted || stored == null || stored.sources.isEmpty) return;
    final hydrated = stored;
    var sourceIdx = _sourceIdx.clamp(0, hydrated.sources.length - 1);
    var episodeIdx = _episodeIdx;
    final matchedSource = hydrated.sources.indexWhere(
      (s) => s.episodes.any((e) => e.url == _currentUrl),
    );
    if (matchedSource >= 0) {
      sourceIdx = matchedSource;
      final eps = hydrated.sources[matchedSource].episodes;
      final epTitle = widget.episodeTitle?.trim() ?? '';
      final matchedEp = eps.indexWhere(
        (e) =>
            e.url == _currentUrl ||
            (epTitle.isNotEmpty && e.title.trim() == epTitle),
      );
      if (matchedEp >= 0) episodeIdx = matchedEp;
    }
    final eps = hydrated.sources[sourceIdx].episodes;
    _historyVideoId ??= hydrated.id;
    setState(() {
      _video = hydrated;
      _sourceIdx = sourceIdx;
      _episodeIdx = eps.isEmpty ? 0 : episodeIdx.clamp(0, eps.length - 1);
      _summary = _summary.isNotEmpty
          ? _summary
          : HtmlCleaner.cleanSynopsis(hydrated.summary);
      _doubanId =
          _doubanId.isNotEmpty ? _doubanId : hydrated.doubanId.trim();
    });
    _loadEpisodeTitlesIfMulti();
  }

  Future<void> _hydrateVideoSynopsis() async {
    if (_summary.isNotEmpty && _doubanId.isNotEmpty) return;
    if (widget.isLocalFile) {
      try {
        VideoItem? stored;
        if (_video?.id != null) {
          stored = await AppDatabase.instance.getVideoById(_video!.id!);
        }
        stored ??= await AppDatabase.instance.findVideoByTitleOrDouban(
          title: widget.title,
          doubanId: _doubanId,
        );
        if (mounted && stored != null) {
          final nextSummary = _summary.isNotEmpty
              ? _summary
              : HtmlCleaner.cleanSynopsis(stored.summary);
          final nextDouban =
              _doubanId.isNotEmpty ? _doubanId : stored.doubanId.trim();
          if (nextSummary != _summary || nextDouban != _doubanId) {
            setState(() {
              _summary = nextSummary;
              _doubanId = nextDouban;
            });
          }
        }
      } catch (_) {}
    }

    if (!mounted || _summary.isNotEmpty) return;
    final svc = context.read<CommunityCommentService?>();
    if (svc == null) return;
    _synopsisToken?.cancel();
    final token = CancelToken();
    _synopsisToken = token;
    final fetched = await svc.fetchVideoSynopsis(
      title: widget.title,
      doubanId: _doubanId,
      useOfflineCache: widget.isLocalFile,
      cancelToken: token,
    );
    if (!mounted || token.isCancelled || fetched.isEmpty) return;
    setState(() => _summary = HtmlCleaner.cleanSynopsis(fetched));
  }

  Future<void> _bootstrapPlayback() async {
    // 视频上下文、偏好设置与播放器初始化并行启动；评论/简介/分集标题也已在 initState 并行加载
    final prefsFuture = _loadDanmakuPreferences();
    final contextFuture = _hydrateVideoContextIfNeeded();
    await prefsFuture;
    if (!mounted) return;
    await Future.wait([
      contextFuture,
      _initPlayer(_currentUrl, seekMs: widget.initialPositionMs),
    ]);
  }

  String get _danmakuEpisodeOffsetPrefKey =>
      'danmaku_ep_offset_${TextNormalizer.canonicalTitleKey(widget.title)}';

  HlsAdRuleTarget get _currentAdRuleTarget => HlsAdRuleTarget(
        videoTitle: widget.title,
        mediaUrl: _currentUrl,
        sourceName: _activeSource?.sourceName ?? '',
        playFrom: _activeSource?.playFrom ?? '',
        episodeTitle: _currentEpisodeTitle,
        episodeIndex: _episodeIdx,
      );

  int? get _cleanDurationSeconds {
    final clean = _hlsCleanResult;
    if (clean != null && clean.totalCleanedMs > 0) {
      return clean.totalCleanedMs ~/ 1000;
    }
    return _controller?.value.duration.inSeconds;
  }

  Future<void> _loadDanmakuPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _autoSkipAds = prefs.getBool('player_auto_skip_ads') ?? true;
        _danmakuEpisodeOffset = prefs.getInt(_danmakuEpisodeOffsetPrefKey) ?? 0;
        _danmakuSettings = DanmakuSettings(
          enabled: prefs.getBool('danmaku_enabled') ?? true,
          opacity: prefs.getDouble('danmaku_opacity') ?? 0.85,
          fontScale: prefs.getDouble('danmaku_font_scale') ?? 1.0,
          areaFraction: prefs.getDouble('danmaku_area') ?? 0.5,
        );
      });
    } catch (_) {}
  }

  Future<void> _updateDanmakuEpisodeOffset(int nextOffset) async {
    if (_danmakuEpisodeOffset == nextOffset) return;
    setState(() => _danmakuEpisodeOffset = nextOffset);
    try {
      final prefs = await SharedPreferences.getInstance();
      if (nextOffset == 0) {
        await prefs.remove(_danmakuEpisodeOffsetPrefKey);
      } else {
        await prefs.setInt(_danmakuEpisodeOffsetPrefKey, nextOffset);
      }
    } catch (_) {}
    await _loadDanmaku(
      durationSeconds: _cleanDurationSeconds,
      forceRefresh: true,
    );
  }

  Future<void> _setAutoSkipAds(bool enabled) async {
    if (_autoSkipAds == enabled) return;
    final curMs = _controller?.value.position.inMilliseconds ?? 0;
    var targetMs = curMs;
    final clean = _hlsCleanResult;
    if (clean != null && clean.hadAds) {
      targetMs = enabled
          ? HlsAdCleaner.mapRawPositionToCleanMs(
              curMs,
              clean.removedAdIntervals,
            ).cleanMs
          : HlsAdCleaner.mapCleanPositionToRawMs(
              curMs,
              clean.removedAdIntervals,
            );
    }

    setState(() => _autoSkipAds = enabled);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('player_auto_skip_ads', enabled);
    } catch (_) {}

    if (!widget.isLocalFile && clean != null && clean.hadAds) {
      unawaited(
        _initPlayer(
          _currentUrl,
          seekMs: targetMs,
          precomputedCleanResult: clean,
        ),
      );
    }
  }

  Future<void> _persistAndApplyAdOverride({
    required String segmentId,
    required bool isAd,
  }) async {
    final current = _hlsCleanResult;
    if (current == null) return;

    final nextOverrides = <String, bool>{
      ...current.appliedOverrides,
      segmentId: isAd,
    };
    final updated = current.reapplyOverrides(nextOverrides);
    if (mounted) {
      setState(() => _hlsCleanResult = updated);
    }
    try {
      await AppDatabase.instance.saveHlsAdFilterRule(
        target: _currentAdRuleTarget,
        overrides: nextOverrides,
        segments: [for (final ad in updated.detectedAds) ad.toSavedSegment()],
      );
    } catch (_) {}
  }

  Future<void> _inspectAdSegment(
    HlsDetectedAd segment, {
    VoidCallback? onPanelRefresh,
  }) async {
    final beforeClean = _hlsCleanResult;
    if (beforeClean == null) return;

    final ctrl = _controller;
    final wasPlaying =
        ctrl != null && ctrl.value.isInitialized && ctrl.value.isPlaying;
    final beforePosMs = (ctrl != null && ctrl.value.isInitialized)
        ? ctrl.value.position.inMilliseconds
        : 0;
    final beforeRawMs = (_autoSkipAds && beforeClean.hadAds)
        ? HlsAdCleaner.mapCleanPositionToRawMs(
            beforePosMs,
            beforeClean.removedAdIntervals,
          )
        : beforePosMs;

    // 弹出独立预览卡片前自动暂停正片
    if (wasPlaying) {
      _hideTimer?.cancel();
      await ctrl.pause();
      if (mounted) setState(() {});
    }

    final latestSegment = beforeClean.detectedAds.firstWhere(
      (e) => e.id == segment.id,
      orElse: () => segment,
    );
    final initialIsAd = latestSegment.isAd;
    var lastMarkedIsAd = initialIsAd;
    var hasSavedManualMark = false;

    if (!mounted) return;
    await AdSegmentPreviewDialog.show(
      context,
      segment: latestSegment,
      onMarkChanged: (nextIsAd) async {
        lastMarkedIsAd = nextIsAd;
        hasSavedManualMark = true;
        await _persistAndApplyAdOverride(
          segmentId: latestSegment.id,
          isAd: nextIsAd,
        );
        onPanelRefresh?.call();
      },
    );

    if (!mounted) return;
    final afterClean = _hlsCleanResult;
    final filterChanged = afterClean != null &&
        !identical(afterClean, beforeClean) &&
        lastMarkedIsAd != initialIsAd;

    if (filterChanged) {
      if (_autoSkipAds) {
        final nextTargetMs = afterClean.hadAds
            ? HlsAdCleaner.mapRawPositionToCleanMs(
                beforeRawMs,
                afterClean.removedAdIntervals,
              ).cleanMs
            : beforeRawMs;
        await _initPlayer(
          _currentUrl,
          seekMs: nextTargetMs,
          autoPlay: wasPlaying,
          precomputedCleanResult: afterClean,
        );
      } else if (wasPlaying &&
          _controller != null &&
          _controller!.value.isInitialized) {
        await _controller!.play();
      }
      onPanelRefresh?.call();
      if (mounted) {
        _showToastHud(
          lastMarkedIsAd ? Icons.close_rounded : Icons.refresh_rounded,
          lastMarkedIsAd ? '已标记为广告并保存' : '已恢复为正片并保存',
          ms: 1500,
        );
      }
    } else {
      if (hasSavedManualMark && mounted) {
        _showToastHud(
          Icons.check_rounded,
          lastMarkedIsAd ? '已确认为广告并保存' : '已保存标注',
          ms: 1400,
        );
      }
      if (wasPlaying &&
          _controller != null &&
          _controller!.value.isInitialized) {
        await _controller!.play();
      }
    }
  }

  Future<void> _updateDanmakuSettings(DanmakuSettings next) async {
    setState(() => _danmakuSettings = next);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('danmaku_enabled', next.enabled);
      await prefs.setDouble('danmaku_opacity', next.opacity);
      await prefs.setDouble('danmaku_font_scale', next.fontScale);
      await prefs.setDouble('danmaku_area', next.areaFraction);
    } catch (_) {}
  }

  void _loadEpisodeTitlesIfMulti() {
    if (_episodes.length <= 1 || _episodeNames.isNotEmpty) return;
    _epMetaToken?.cancel();
    final token = CancelToken();
    _epMetaToken = token;
    context
        .read<CommunityCommentService?>()
        ?.fetchEpisodeTitles(title: widget.title, cancelToken: token)
        .then((names) {
      if (!mounted || token.isCancelled || names.isEmpty) return;
      setState(() => _episodeNames = names);
    });
  }

  Future<void> _loadDanmaku({
    int? durationSeconds,
    bool forceRefresh = false,
  }) async {
    final svc = context.read<DanmakuService?>();
    if (svc == null) return;
    _danmakuToken?.cancel();
    final token = CancelToken();
    _danmakuToken = token;
    if (mounted) {
      setState(() {
        _loadingDanmaku = true;
        if (forceRefresh) _danmakuBundle = null;
      });
    }

    final bundle = await svc.loadMergedDanmaku(
      title: widget.title,
      episodeIndex: _episodeIdx,
      episodeTitle: _currentEpisodeTitle,
      doubanId: _doubanId,
      year: _video?.year ?? '',
      subtitle: _video?.subtitle ?? '',
      remarks: _video?.remarks ?? '',
      totalEpisodes: _episodes.isNotEmpty ? _episodes.length : null,
      episodeTitles: _episodes.isNotEmpty
          ? [for (final e in _episodes) e.title]
          : const [],
      durationSeconds: durationSeconds,
      manualEpisodeOffset: _danmakuEpisodeOffset,
      forceRefresh: forceRefresh,
      useOfflineCache: widget.isLocalFile,
      saveForOffline: widget.isLocalFile,
      cancelToken: token,
    );
    if (!mounted || token.isCancelled) return;
    setState(() {
      _danmakuBundle = bundle;
      _loadingDanmaku = false;
    });
  }

  Future<void> _preloadDeviceMediaLevels() async {
    final results = await Future.wait([
      NativeBridge.getScreenBrightness(),
      NativeBridge.getSystemVolume(),
    ]);
    if (!mounted) return;
    final b = results[0];
    final v = results[1];
    setState(() {
      if (b != null) _brightness = b;
      if (v != null) {
        _systemVolume = v;
        if (v > 0.01) _lastAudibleVolume = v;
        _nativeVolumeSupported = true;
      } else {
        _nativeVolumeSupported = false;
      }
    });
  }

  Future<void> _initPlayer(
    String url, {
    int seekMs = 0,
    bool autoPlay = true,
    HlsCleanResult? precomputedCleanResult,
  }) async {
    _bufferDebounceTimer?.cancel();
    _hlsCleanToken?.cancel();
    final cleanToken = CancelToken();
    _hlsCleanToken = cleanToken;

    setState(() {
      _loading = true;
      _loadStageLabel = widget.isLocalFile
          ? '加载视频'
          : (precomputedCleanResult != null ? '切换片源流' : '检测片源');
      _loadStageProgress = widget.isLocalFile ? 0.35 : 0.18;
      _isBuffering = false;
      _error = null;
      _autoNextTriggered = false;
      _sliderDragMs = null;
      _seekPreviewPos = null;
      _danmakuSeekSerial++;
      if (precomputedCleanResult == null) {
        _hlsCleanResult = null;
      }
    });

    // 弹幕与视频解析/初始化完全并行加载，不再等待视频首帧就绪后才开始请求
    if (precomputedCleanResult == null || _danmakuBundle == null) {
      final presetDurSec =
          (precomputedCleanResult != null &&
                  precomputedCleanResult.totalCleanedMs > 0)
              ? precomputedCleanResult.totalCleanedMs ~/ 1000
              : null;
      unawaited(_loadDanmaku(durationSeconds: presetDurSec));
    }

    final prev = _controller;
    _controller = null;
    await prev?.dispose();

    try {
      var effectiveUrl = url;
      HlsCleanResult? cleanResult = precomputedCleanResult;
      if (!widget.isLocalFile && HlsAdCleaner.looksLikeHlsUrl(url)) {
        if (cleanResult != null) {
          if (cleanResult.hadAds && _autoSkipAds) {
            effectiveUrl = await LocalMediaServer.instance
                .registerVirtualPlaylist(cleanResult.cleanedM3u8);
          }
        } else {
          Map<String, bool> savedOverrides = const {};
          try {
            savedOverrides = await AppDatabase.instance
                .getHlsAdOverrides(_currentAdRuleTarget);
          } catch (_) {}
          if (!mounted || cleanToken.isCancelled) return;
          final prepared = await _hlsAdCleaner.preparePlaybackUrl(
            url,
            stripAds: _autoSkipAds,
            adOverrides: savedOverrides,
            cancelToken: cleanToken,
          );
          if (!mounted || cleanToken.isCancelled) return;
          effectiveUrl = prepared.playbackUrl;
          cleanResult = prepared.cleanResult;
        }
      }

      if (mounted && !cleanToken.isCancelled) {
        setState(() {
          _loadStageLabel = '连接视频';
          _loadStageProgress = null;
        });
      }

      final ctrl = widget.isLocalFile
          ? VideoPlayerController.file(File(effectiveUrl))
          : VideoPlayerController.networkUrl(
              Uri.parse(effectiveUrl),
              httpHeaders: const {
                'User-Agent':
                    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
              },
            );

      await ctrl.initialize();
      if (mounted && !cleanToken.isCancelled) {
        setState(() {
          _loadStageLabel = '准备播放';
          _loadStageProgress = 0.94;
        });
      }
      await ctrl.setPlaybackSpeed(_speed);
      // 当系统音量受原生通道控制时，播放器内部始终保持 1.0，完全交由系统媒体音量调节
      if (_nativeVolumeSupported) {
        await ctrl.setVolume(1.0);
      } else {
        await ctrl.setVolume(_systemVolume);
      }
      if (seekMs > 2000) {
        final dur = ctrl.value.duration.inMilliseconds;
        if (dur > 0 && seekMs < dur - 3000) {
          await ctrl.seekTo(Duration(milliseconds: seekMs));
        }
      }
      if (autoPlay) {
        await ctrl.play();
      }
      ctrl.addListener(_onVideoTick);

      if (!mounted || cleanToken.isCancelled) {
        await ctrl.dispose();
        return;
      }
      setState(() {
        _controller = ctrl;
        _hlsCleanResult = cleanResult;
        _loading = false;
      });
      if (precomputedCleanResult == null &&
          cleanResult != null &&
          cleanResult.hadAds &&
          _autoSkipAds) {
        _showToastHud(
          Icons.bolt_rounded,
          '已过滤 ${cleanResult.removedAdCount} 段广告',
          ms: 1500,
        );
      }
      _scheduleControlsHide();
      _startHistoryTicker();
      unawaited(_saveWatchHistory());
    } catch (_) {
      if (!mounted || cleanToken.isCancelled) return;
      setState(() {
        _loading = false;
        _error = '当前线路无法播放，可切换其他来源';
      });
    }
  }

  void _onVideoTick() {
    final c = _controller;
    if (c == null || !mounted) return;
    final v = c.value;
    if (v.hasError && _error == null) {
      _bufferDebounceTimer?.cancel();
      setState(() {
        _isBuffering = false;
        _error = '播放中断，请切换线路或重试';
      });
      return;
    }

    // 播放中卡顿 / 缓冲检测（180ms 防抖，过滤瞬时 seek 抖动）
    final isAtEnd = v.duration.inSeconds > 10 &&
        (v.isCompleted ||
            v.position >= v.duration - const Duration(milliseconds: 500));
    final rawBuffering = v.isInitialized && v.isBuffering && !isAtEnd;
    if (rawBuffering) {
      if (!_isBuffering && !(_bufferDebounceTimer?.isActive ?? false)) {
        _bufferDebounceTimer = Timer(const Duration(milliseconds: 180), () {
          if (!mounted) return;
          final latest = _controller?.value;
          if (latest != null && latest.isInitialized && latest.isBuffering) {
            setState(() => _isBuffering = true);
          }
        });
      }
    } else {
      _bufferDebounceTimer?.cancel();
      if (_isBuffering) _isBuffering = false;
    }

    if (v.isInitialized &&
        !_autoNextTriggered &&
        isAtEnd &&
        (v.isCompleted || !v.isPlaying)) {
      if (_hasNextEpisode) {
        _autoNextTriggered = true;
        _switchEpisode(_episodeIdx + 1);
      }
    }
    setState(() {});
  }

  double _bufferedEndMs(VideoPlayerValue? v, double maxMs) {
    if (v == null || v.buffered.isEmpty) return 0.0;
    final posMs = v.position.inMilliseconds;
    var best = 0;
    for (final range in v.buffered) {
      final end = range.end.inMilliseconds;
      if (range.start.inMilliseconds <= posMs && end >= best) {
        best = end;
      } else if (end > best) {
        best = end;
      }
    }
    return best.toDouble().clamp(0.0, maxMs);
  }

  void _startHistoryTicker() {
    _historyTimer?.cancel();
    _historyTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _saveWatchHistory();
    });
  }

  String get _historyVideoTitle {
    final stored = _video?.title.trim() ?? '';
    return stored.isNotEmpty ? stored : widget.title.trim();
  }

  String get _historySourceName {
    final name = _activeSource?.sourceName.trim() ?? '';
    if (name.isNotEmpty) return name;
    final primary = _video?.primarySourceName.trim() ?? '';
    if (primary.isNotEmpty) return primary;
    return widget.isLocalFile ? '离线' : '';
  }

  Future<int?> _resolveHistoryVideoId(_WatchHistorySnapshot snapshot) async {
    final cached = _historyVideoId ?? snapshot.knownVideoId;
    if (cached != null) {
      _historyVideoId = cached;
      return cached;
    }
    final title = snapshot.title;
    if (title.isEmpty) return null;
    try {
      final db = AppDatabase.instance;
      var stored = await db.findVideoByTitleOrDouban(
        title: title,
        doubanId: snapshot.doubanId.isNotEmpty ? snapshot.doubanId : null,
      );
      if (stored == null) {
        final factor = snapshot.video ??
            VideoItem(
              normalizedKey: TextNormalizer.canonicalTitleKey(title),
              title: title,
              coverUrl: snapshot.coverUrl,
              doubanId: snapshot.doubanId,
              primarySourceName: snapshot.sourceName,
              updatedAt: snapshot.watchedAt,
            );
        final cover = factor.coverUrl.trim().isNotEmpty
            ? factor.coverUrl
            : snapshot.coverUrl;
        final douban =
            factor.doubanId.trim().isNotEmpty ? factor.doubanId : snapshot.doubanId;
        final primarySource = factor.primarySourceName.trim().isNotEmpty
            ? factor.primarySourceName
            : snapshot.sourceName;
        stored = await db.upsertVideoWithSources(
          factor.copyWith(
            normalizedKey: factor.normalizedKey.trim().isNotEmpty
                ? factor.normalizedKey
                : TextNormalizer.canonicalTitleKey(title),
            title: factor.title.trim().isNotEmpty ? factor.title : title,
            coverUrl: cover,
            doubanId: douban,
            primarySourceName: primarySource,
            updatedAt: snapshot.watchedAt,
          ),
          const [],
          inLibrary: factor.inLibrary,
        );
      }
      final id = stored.id;
      if (id != null) {
        _historyVideoId = id;
        final current = _video;
        if (current == null) {
          _video = VideoItem(
            id: id,
            normalizedKey: stored.normalizedKey.isNotEmpty
                ? stored.normalizedKey
                : TextNormalizer.canonicalTitleKey(title),
            title: stored.title.isNotEmpty ? stored.title : title,
            coverUrl: stored.coverUrl,
            updatedAt: stored.updatedAt,
          );
        } else if (current.id == null) {
          _video = current.copyWith(
            id: id,
            coverUrl: current.coverUrl.trim().isNotEmpty
                ? current.coverUrl
                : stored.coverUrl,
          );
        }
      }
      return id;
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveWatchHistory() {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return Future<void>.value();
    final title = _historyVideoTitle;
    if (title.isEmpty) return Future<void>.value();
    final value = c.value;
    final positionMs = value.position.inMilliseconds;
    final durationMs = value.duration.inMilliseconds;
    // 在第一个 await 之前同步快照播放状态，dispose 时控制器即将被释放也能可靠落库
    final snapshot = _WatchHistorySnapshot(
      title: title,
      coverUrl: _video?.coverUrl.trim() ?? '',
      doubanId: _doubanId.trim(),
      sourceName: _historySourceName,
      episodeTitle: _currentEpisodeTitle,
      playUrl: _currentUrl,
      episodeIndex: _episodeIdx,
      positionMs: positionMs < 0 ? 0 : positionMs,
      durationMs: durationMs < 0 ? 0 : durationMs,
      watchedAt: DateTime.now().millisecondsSinceEpoch,
      video: _video,
      knownVideoId: _video?.id ?? _historyVideoId,
    );
    // 串行写入，确保退出 / 切集时较早发起的写入不会覆盖最新进度
    final next = _historyWriteChain.then((_) async {
      try {
        final vid = await _resolveHistoryVideoId(snapshot);
        if (vid == null) return;
        await AppDatabase.instance.upsertWatchHistory(
          WatchHistoryEntry(
            videoId: vid,
            videoTitle: snapshot.title,
            coverUrl: snapshot.coverUrl,
            sourceName: snapshot.sourceName,
            episodeIndex: snapshot.episodeIndex,
            episodeTitle: snapshot.episodeTitle,
            playUrl: snapshot.playUrl,
            positionMs: snapshot.positionMs,
            durationMs: snapshot.durationMs,
            watchedAt: snapshot.watchedAt,
          ),
        );
      } catch (_) {}
    });
    _historyWriteChain = next;
    return next;
  }

  void _scheduleControlsHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted &&
          !_isLocked &&
          _quickPanel == _QuickPanelMode.none &&
          (_controller?.value.isPlaying ?? false)) {
        setState(() => _showControls = false);
      }
    });
  }

  void _scheduleLockHintHide() {
    _lockHideTimer?.cancel();
    _lockHideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _isLocked) {
        setState(() => _showLockHint = false);
      }
    });
  }

  void _scheduleHudHide({int ms = 750}) {
    _hudHideTimer?.cancel();
    _hudHideTimer = Timer(Duration(milliseconds: ms), () {
      if (!mounted) return;
      if (_verticalZone != null || _seekPreviewPos != null) return;
      setState(() => _hudMode = _PlayerHudMode.none);
    });
  }

  void _showToastHud(IconData icon, String text, {int ms = 900}) {
    setState(() {
      _hudMode = _PlayerHudMode.toast;
      _hudToastIcon = icon;
      _hudToastText = text;
    });
    _scheduleHudHide(ms: ms);
  }

  void _handleSingleTap() {
    if (_showFullscreenDanmakuDrawer) {
      setState(() => _showFullscreenDanmakuDrawer = false);
      _scheduleControlsHide();
      return;
    }
    if (_isLocked) {
      setState(() => _showLockHint = !_showLockHint);
      if (_showLockHint) _scheduleLockHintHide();
      return;
    }
    if (_quickPanel != _QuickPanelMode.none) {
      setState(() => _quickPanel = _QuickPanelMode.none);
      _scheduleControlsHide();
      return;
    }
    setState(() => _showControls = !_showControls);
    if (_showControls) _scheduleControlsHide();
  }

  void _toggleLock() {
    final nextLocked = !_isLocked;
    _hideTimer?.cancel();
    _lockHideTimer?.cancel();
    setState(() {
      _isLocked = nextLocked;
      _quickPanel = _QuickPanelMode.none;
      _showControls = !nextLocked;
      _showLockHint = nextLocked;
    });
    if (nextLocked) {
      _scheduleLockHintHide();
      _showToastHud(Icons.lock_rounded, '已锁定');
    } else {
      _scheduleControlsHide();
      _showToastHud(Icons.lock_open_rounded, '已解锁');
    }
  }

  void _setPlaybackSpeed(double speed) {
    setState(() {
      _speed = speed;
      _quickPanel = _QuickPanelMode.none;
    });
    _controller?.setPlaybackSpeed(speed);
    _showToastHud(
      Icons.speed_rounded,
      PlayerGestureMath.formatSpeedLabel(speed),
    );
    _scheduleControlsHide();
  }

  void _seekRelative(int seconds) {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    final dur = c.value.duration;
    final targetMs = (c.value.position.inMilliseconds + seconds * 1000)
        .clamp(0, dur.inMilliseconds > 0 ? dur.inMilliseconds : 0);
    _danmakuSeekSerial++;
    c.seekTo(Duration(milliseconds: targetMs));
    _showToastHud(
      seconds >= 0 ? Icons.forward_10_rounded : Icons.replay_10_rounded,
      seconds >= 0 ? '+${seconds}s' : '${seconds}s',
    );
    if (_showControls) _scheduleControlsHide();
  }

  void _togglePlayPause() {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    if (c.value.isPlaying) {
      c.pause();
      _showToastHud(Icons.pause_rounded, '已暂停');
    } else {
      c.play();
      _showToastHud(Icons.play_arrow_rounded, '继续播放');
      _scheduleControlsHide();
    }
    setState(() {});
  }

  void _handleDoubleTap(double areaWidth) {
    if (_isLocked) {
      setState(() => _showLockHint = true);
      _scheduleLockHintHide();
      return;
    }
    final zone =
        PlayerGestureMath.classifyDoubleTapZone(_lastDoubleTapDx, areaWidth);
    switch (zone) {
      case PlayerDoubleTapZone.rewind:
        _seekRelative(-10);
      case PlayerDoubleTapZone.forward:
        _seekRelative(10);
      case PlayerDoubleTapZone.togglePlay:
        _togglePlayPause();
    }
  }

  void _handleLongPressStart() {
    if (_isLocked) return;
    final c = _controller;
    if (c == null || !c.value.isInitialized || !c.value.isPlaying) return;
    final boost = PlayerGestureMath.longPressBoostSpeed(_speed);
    _speedBeforeBoost = _speed;
    _activeBoostSpeed = boost;
    c.setPlaybackSpeed(boost);
    setState(() => _isLongPressBoosting = true);
  }

  void _handleLongPressEnd() {
    if (!_isLongPressBoosting) return;
    _controller?.setPlaybackSpeed(_speedBeforeBoost);
    setState(() => _isLongPressBoosting = false);
  }

  void _handleHorizontalDragStart(DragStartDetails details) {
    if (_isLocked) return;
    final c = _controller;
    if (c == null || !c.value.isInitialized || c.value.duration <= Duration.zero) {
      return;
    }
    _hudHideTimer?.cancel();
    _seekDragStart = c.value.position;
    _seekAccumDx = 0;
    setState(() {
      _quickPanel = _QuickPanelMode.none;
      _seekPreviewPos = _seekDragStart;
      _hudMode = _PlayerHudMode.seek;
    });
  }

  void _handleHorizontalDragUpdate(
    DragUpdateDetails details,
    double areaWidth,
  ) {
    if (_isLocked || _seekPreviewPos == null) return;
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    _seekAccumDx += details.delta.dx;
    final next = PlayerGestureMath.computeSeekTarget(
      startPosition: _seekDragStart,
      totalDeltaX: _seekAccumDx,
      areaWidth: areaWidth,
      duration: c.value.duration,
    );
    setState(() {
      _seekPreviewPos = next;
      _hudMode = _PlayerHudMode.seek;
    });
  }

  void _handleHorizontalDragEnd() {
    final target = _seekPreviewPos;
    if (target == null) return;
    _danmakuSeekSerial++;
    _controller?.seekTo(target);
    setState(() => _seekPreviewPos = null);
    _scheduleHudHide(ms: 450);
  }

  Future<void> _applyBrightness(double value) async {
    final clamped = value.clamp(0.01, 1.0);
    setState(() => _brightness = clamped);
    final ok = await NativeBridge.setScreenBrightness(clamped);
    if (!ok && mounted && !_useFallbackDim) {
      setState(() => _useFallbackDim = true);
    }
  }

  Future<void> _applySystemVolume(double value) async {
    final clamped = value.clamp(0.0, 1.0);
    if (clamped > 0.01) _lastAudibleVolume = clamped;
    setState(() => _systemVolume = clamped);
    final ok = await NativeBridge.setSystemVolume(clamped);
    if (ok) {
      _nativeVolumeSupported = true;
      // 确保播放器内部音量为满格，全部由系统媒体音量控制
      if ((_controller?.value.volume ?? 1.0) < 0.99) {
        unawaited(_controller?.setVolume(1.0));
      }
    } else {
      _nativeVolumeSupported = false;
      unawaited(_controller?.setVolume(clamped));
    }
  }

  void _handleVerticalDragStart(
    DragStartDetails details,
    double areaWidth,
    double areaHeight,
  ) {
    if (_isLocked) return;
    _hudHideTimer?.cancel();
    final zone = PlayerGestureMath.classifyVerticalDragZone(
      details.localPosition.dx,
      areaWidth,
    );
    final seq = ++_verticalDragSeq;
    _verticalZone = zone;
    _verticalAccumDy = 0;
    _verticalAreaHeight = areaHeight;
    _verticalBaseValue =
        zone == PlayerVerticalDragZone.brightness ? _brightness : _systemVolume;
    _verticalBaseSyncing = true;

    setState(() {
      _quickPanel = _QuickPanelMode.none;
      _hudMode = zone == PlayerVerticalDragZone.brightness
          ? _PlayerHudMode.brightness
          : _PlayerHudMode.volume;
    });

    // 先同步真实系统音量/亮度基准，避免与手机实体音量键不同步
    final fetchFuture = zone == PlayerVerticalDragZone.volume
        ? NativeBridge.getSystemVolume()
        : NativeBridge.getScreenBrightness();
    fetchFuture.then((latest) {
      if (!mounted || _verticalDragSeq != seq) return;
      if (latest != null) _verticalBaseValue = latest;
      _verticalBaseSyncing = false;
      if (_verticalZone == zone && _verticalAccumDy != 0) {
        _commitVerticalDrag(zone);
      }
    });
  }

  void _commitVerticalDrag(PlayerVerticalDragZone zone) {
    final next = PlayerGestureMath.adjustNormalizedValue(
      baseValue: _verticalBaseValue,
      totalDeltaY: _verticalAccumDy,
      areaHeight: _verticalAreaHeight,
      minValue: zone == PlayerVerticalDragZone.brightness ? 0.01 : 0.0,
    );
    if (zone == PlayerVerticalDragZone.brightness) {
      setState(() => _hudMode = _PlayerHudMode.brightness);
      unawaited(_applyBrightness(next));
    } else {
      setState(() => _hudMode = _PlayerHudMode.volume);
      unawaited(_applySystemVolume(next));
    }
  }

  void _handleVerticalDragUpdate(
    DragUpdateDetails details,
    double areaHeight,
  ) {
    if (_isLocked || _verticalZone == null) return;
    _verticalAccumDy += details.delta.dy;
    _verticalAreaHeight = areaHeight;
    if (_verticalBaseSyncing) return;
    _commitVerticalDrag(_verticalZone!);
  }

  void _handleVerticalDragEnd() {
    if (_verticalZone == null) return;
    final zone = _verticalZone!;
    if (_verticalBaseSyncing && _verticalAccumDy != 0) {
      _verticalBaseSyncing = false;
      _commitVerticalDrag(zone);
    }
    _verticalZone = null;
    _verticalBaseSyncing = false;
    _scheduleHudHide(ms: 600);
  }

  Future<void> _openQuickPanel(_QuickPanelMode mode) async {
    if (_quickPanel == mode) {
      setState(() => _quickPanel = _QuickPanelMode.none);
      _scheduleControlsHide();
      return;
    }
    _hideTimer?.cancel();
    setState(() => _quickPanel = mode);
  }

  Future<void> _toggleMute() async {
    if (_quickPanel != _QuickPanelMode.none) {
      setState(() => _quickPanel = _QuickPanelMode.none);
    }
    final muted = _systemVolume <= 0.01;
    if (muted) {
      final restore =
          _lastAudibleVolume > 0.01 ? _lastAudibleVolume : 0.6;
      await _applySystemVolume(restore);
      if (!mounted) return;
      _showToastHud(_volumeIcon(restore), '已恢复声音');
    } else {
      _lastAudibleVolume = _systemVolume;
      await _applySystemVolume(0.0);
      if (!mounted) return;
      _showToastHud(Icons.volume_off_rounded, '已静音');
    }
    if (_showControls) _scheduleControlsHide();
  }

  void _openDanmakuSettings() {
    _hideTimer?.cancel();
    setState(() => _quickPanel = _QuickPanelMode.none);

    if (_isFullscreen) {
      setState(() {
        _showControls = false;
        _showFullscreenDanmakuDrawer = true;
      });
      return;
    }

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (_, setSheetState) => DanmakuSettingsPanel(
          settings: _danmakuSettings,
          bundle: _danmakuBundle,
          loading: _loadingDanmaku,
          offsetSeconds: _danmakuOffsetSec,
          onOffsetChanged: (sec) {
            setState(() => _danmakuOffsetSec = sec);
            setSheetState(() {});
          },
          episodeOffset: _danmakuEpisodeOffset,
          showEpisodeOffset: _episodes.length > 1 || _danmakuEpisodeOffset != 0,
          onEpisodeOffsetChanged: (epOff) async {
            final future = _updateDanmakuEpisodeOffset(epOff);
            setSheetState(() {});
            await future;
            if (ctx.mounted) setSheetState(() {});
          },
          autoSkipAds: _autoSkipAds,
          onAutoSkipAdsChanged: (v) {
            unawaited(_setAutoSkipAds(v));
            setSheetState(() {});
          },
          hlsCleanResult: _hlsCleanResult,
          onInspectAdSegment: (ad) {
            unawaited(
              _inspectAdSegment(
                ad,
                onPanelRefresh: () {
                  if (ctx.mounted) setSheetState(() {});
                },
              ),
            );
          },
          showAdSkipOption:
              !widget.isLocalFile && HlsAdCleaner.looksLikeHlsUrl(_currentUrl),
          onChanged: (next) {
            unawaited(_updateDanmakuSettings(next));
            setSheetState(() {});
          },
          onRefresh: () async {
            final future = _loadDanmaku(
              durationSeconds: _cleanDurationSeconds,
              forceRefresh: true,
            );
            setSheetState(() {});
            await future;
            if (ctx.mounted) setSheetState(() {});
          },
        ),
      ),
    ).whenComplete(() {
      if (mounted && _showControls) _scheduleControlsHide();
    });
  }

  Future<void> _toggleFullscreen() async {
    _isFullscreen = !_isFullscreen;
    _showFullscreenDanmakuDrawer = false;
    if (Platform.isAndroid || Platform.isIOS) {
      if (_isFullscreen) {
        await SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.immersiveSticky,
        );
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      } else {
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
        ]);
      }
    } else if (Platform.isMacOS) {
      await NativeBridge.setDesktopFullscreen(_isFullscreen);
    }
    if (mounted) setState(() {});
  }

  void _switchEpisode(int index) {
    if (index < 0 || index >= _episodes.length) return;
    final ep = _episodes[index];
    unawaited(_saveWatchHistory());
    _danmakuToken?.cancel();
    setState(() {
      _episodeIdx = index;
      _currentUrl = ep.url;
      _currentEpisodeTitle = ep.title;
      _danmakuOffsetSec = 0;
      _danmakuBundle = null;
      _loadingDanmaku = true;
    });
    _initPlayer(ep.url);
  }

  void _switchSource(int index) {
    if (index < 0 || index >= _sources.length) return;
    final nextEps = _sources[index].episodes;
    if (nextEps.isEmpty) return;
    final rawPosMs = _controller?.value.position.inMilliseconds ?? 0;
    final clean = _hlsCleanResult;
    final currentPosMs = (!_autoSkipAds && clean != null && clean.hadAds)
        ? HlsAdCleaner.mapRawPositionToCleanMs(
            rawPosMs,
            clean.removedAdIntervals,
          ).cleanMs
        : rawPosMs;
    final targetEpIdx = _episodeIdx.clamp(0, nextEps.length - 1);
    unawaited(_saveWatchHistory());
    _danmakuToken?.cancel();
    setState(() {
      _sourceIdx = index;
      _episodeIdx = targetEpIdx;
      _currentUrl = nextEps[targetEpIdx].url;
      _currentEpisodeTitle = nextEps[targetEpIdx].title;
      _danmakuOffsetSec = 0;
      _danmakuBundle = null;
    });
    unawaited(_initPlayer(_currentUrl, seekMs: currentPosMs, autoPlay: true));
  }

  Future<void> _enqueueDownload() async {
    if (widget.isLocalFile) return;
    final dm = context.read<DownloadManager>();
    final res = await dm.enqueue(
      videoId: _video?.id,
      videoTitle: widget.title,
      coverUrl: _video?.coverUrl ?? '',
      episodeTitle: _currentEpisodeTitle,
      sourceName: _activeSource?.sourceName ?? '网络源',
      sourceUrl: _currentUrl,
    );
    if (!mounted) return;
    if (res.isBlocked) {
      AppSnackBar.show(
        context,
        '已使用「${res.blockedBySource}」下载，请先删除旧下载后再切换片源',
      );
      return;
    }
    AppSnackBar.show(
      context,
      DownloadManager.formatEnqueuedMessage(
        videoTitle: widget.title,
        episodeTitle: _currentEpisodeTitle,
        addedCount: res.alreadyExists ? 0 : 1,
        alreadyExists: res.alreadyExists,
      ),
      actionLabel: '去查看',
      onAction: () => HomeShell.jumpToLibrary(LibrarySection.downloads),
    );
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.keyL) {
      _toggleLock();
      return KeyEventResult.handled;
    }
    if (_isLocked) return KeyEventResult.handled;
    if (key == LogicalKeyboardKey.space) {
      _togglePlayPause();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _seekRelative(10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _seekRelative(-10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      unawaited(_applySystemVolume(_systemVolume + 0.05));
      setState(() => _hudMode = _PlayerHudMode.volume);
      _scheduleHudHide();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      unawaited(_applySystemVolume(_systemVolume - 0.05));
      setState(() => _hudMode = _PlayerHudMode.volume);
      _scheduleHudHide();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF) {
      _toggleFullscreen();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && _isFullscreen) {
      _toggleFullscreen();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String _formatTime(Duration d) {
    final total = d.inSeconds.clamp(0, 359999);
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  IconData _volumeIcon(double v) {
    if (v <= 0.01) return Icons.volume_off_rounded;
    if (v < 0.5) return Icons.volume_down_rounded;
    return Icons.volume_up_rounded;
  }

  IconData _brightnessIcon(double b) {
    if (b < 0.35) return Icons.brightness_low_rounded;
    if (b < 0.7) return Icons.brightness_medium_rounded;
    return Icons.brightness_high_rounded;
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _lockHideTimer?.cancel();
    _hudHideTimer?.cancel();
    _bufferDebounceTimer?.cancel();
    _historyTimer?.cancel();
    _hlsCleanToken?.cancel();
    _danmakuToken?.cancel();
    _epMetaToken?.cancel();
    _synopsisToken?.cancel();
    unawaited(_saveWatchHistory());
    _controller?.removeListener(_onVideoTick);
    _controller?.dispose();
    _keyboardFocus.dispose();
    NativeBridge.setKeepScreenOn(false);
    NativeBridge.resetScreenBrightness();
    if (Platform.isAndroid || Platform.isIOS) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final playerArea = AspectRatio(
      aspectRatio: _isFullscreen
          ? MediaQuery.of(context).size.aspectRatio
          : 16 / 9,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final boxW = constraints.maxWidth;
          final boxH = constraints.maxHeight;

          return MouseRegion(
            onHover: (_) {
              if (_isLocked) return;
              if (!_showControls) {
                setState(() => _showControls = true);
              }
              _scheduleControlsHide();
            },
            child: Focus(
              focusNode: _keyboardFocus,
              autofocus: true,
              onKeyEvent: _handleKeyEvent,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _handleSingleTap,
              onDoubleTapDown: (d) => _lastDoubleTapDx = d.localPosition.dx,
              onDoubleTap: () => _handleDoubleTap(boxW),
              onLongPressStart: (_) => _handleLongPressStart(),
              onLongPressEnd: (_) => _handleLongPressEnd(),
              onLongPressCancel: _handleLongPressEnd,
              onHorizontalDragStart: _handleHorizontalDragStart,
              onHorizontalDragUpdate: (d) =>
                  _handleHorizontalDragUpdate(d, boxW),
              onHorizontalDragEnd: (_) => _handleHorizontalDragEnd(),
              onHorizontalDragCancel: _handleHorizontalDragEnd,
              onVerticalDragStart: (d) =>
                  _handleVerticalDragStart(d, boxW, boxH),
              onVerticalDragUpdate: (d) => _handleVerticalDragUpdate(d, boxH),
              onVerticalDragEnd: (_) => _handleVerticalDragEnd(),
              onVerticalDragCancel: _handleVerticalDragEnd,
              child: Container(
                color: Colors.black,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (_controller != null && _controller!.value.isInitialized)
                      Center(
                        child: AspectRatio(
                          aspectRatio: _controller!.value.aspectRatio > 0
                              ? _controller!.value.aspectRatio
                              : 16 / 9,
                          child: VideoPlayer(_controller!),
                        ),
                      ),
                    if (_danmakuBundle != null &&
                        _danmakuBundle!.items.isNotEmpty)
                      Positioned.fill(
                        child: Builder(
                          builder: (_) {
                            final rawPosMs =
                                _controller?.value.position.inMilliseconds ?? 0;
                            var basePosMs = rawPosMs;
                            var inAdWindow = false;
                            final clean = _hlsCleanResult;
                            if (!_autoSkipAds &&
                                clean != null &&
                                clean.hadAds) {
                              final mapped =
                                  HlsAdCleaner.mapRawPositionToCleanMs(
                                rawPosMs,
                                clean.removedAdIntervals,
                              );
                              basePosMs = mapped.cleanMs;
                              inAdWindow = mapped.inAdInterval;
                            }
                            final shiftedMs =
                                basePosMs - _danmakuOffsetSec * 1000;
                            return DanmakuOverlay(
                              items: _danmakuBundle!.items,
                              positionMs: shiftedMs < 0 ? 0 : shiftedMs,
                              allowSpawn: !inAdWindow && shiftedMs >= 0,
                              isPlaying:
                                  (_controller?.value.isPlaying ?? false) &&
                                      !_isBuffering,
                              playbackSpeed: _isLongPressBoosting
                                  ? _activeBoostSpeed
                                  : _speed,
                              settings: _danmakuSettings,
                              isFullscreen: _isFullscreen,
                              seekSerial: _danmakuSeekSerial,
                            );
                          },
                        ),
                      ),
                    if (_useFallbackDim)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: Container(
                            color: Colors.black.withValues(
                              alpha: (1.0 - _brightness).clamp(0.0, 0.78),
                            ),
                          ),
                        ),
                      ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _error!,
                              style: const TextStyle(color: Colors.white),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 10),
                            FilledButton.tonal(
                              onPressed: () => _initPlayer(_currentUrl),
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      ),
                    _buildOverlayControls(visible: !_isLocked && _showControls),
                    _buildAnimatedLoadingHud(
                      controlsVisible: !_isLocked && _showControls,
                    ),
                    Positioned(
                      right: _isFullscreen ? 20 : 10,
                      child: _buildAnimatedLockButton(
                        visible: (_isLocked && _showLockHint) ||
                            (!_isLocked && _showControls),
                      ),
                    ),
                    Positioned(
                      top: 12,
                      child: IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: _isLongPressBoosting ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 160),
                          curve: Curves.easeOut,
                          child: _HudPill(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.fast_forward_rounded,
                                  color: Colors.white,
                                  size: 16,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '${PlayerGestureMath.formatSpeedLabel(_activeBoostSpeed)} 快进中',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    IgnorePointer(
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 160),
                        switchInCurve: Curves.easeOut,
                        switchOutCurve: Curves.easeIn,
                        child: _hudMode == _PlayerHudMode.none
                            ? const SizedBox.shrink(key: ValueKey('hud_none'))
                            : KeyedSubtree(
                                key: ValueKey('hud_${_hudMode.name}'),
                                child: _buildGestureHud(),
                              ),
                      ),
                    ),
                    if (_isFullscreen)
                      Positioned(
                        top: 0,
                        bottom: 0,
                        right: 0,
                        width: 300,
                        child: IgnorePointer(
                          ignoring: !_showFullscreenDanmakuDrawer,
                          child: AnimatedSlide(
                            offset: _showFullscreenDanmakuDrawer
                                ? Offset.zero
                                : const Offset(1.0, 0),
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                            child: AnimatedOpacity(
                              opacity: _showFullscreenDanmakuDrawer ? 1.0 : 0.0,
                              duration: const Duration(milliseconds: 200),
                              child: Container(
                                color: Colors.black.withValues(alpha: 0.88),
                                child: SafeArea(
                                  left: false,
                                  child: DanmakuSettingsPanel(
                                    darkOverlay: true,
                                    settings: _danmakuSettings,
                                    bundle: _danmakuBundle,
                                    loading: _loadingDanmaku,
                                    offsetSeconds: _danmakuOffsetSec,
                                    onOffsetChanged: (sec) =>
                                        setState(() => _danmakuOffsetSec = sec),
                                    episodeOffset: _danmakuEpisodeOffset,
                                    showEpisodeOffset: _episodes.length > 1 ||
                                        _danmakuEpisodeOffset != 0,
                                    onEpisodeOffsetChanged: (epOff) =>
                                        unawaited(
                                      _updateDanmakuEpisodeOffset(epOff),
                                    ),
                                    autoSkipAds: _autoSkipAds,
                                    onAutoSkipAdsChanged: (v) =>
                                        unawaited(_setAutoSkipAds(v)),
                                    hlsCleanResult: _hlsCleanResult,
                                    onInspectAdSegment: (ad) =>
                                        unawaited(_inspectAdSegment(ad)),
                                    showAdSkipOption: !widget.isLocalFile &&
                                        HlsAdCleaner.looksLikeHlsUrl(
                                          _currentUrl,
                                        ),
                                    onChanged: (next) =>
                                        unawaited(_updateDanmakuSettings(next)),
                                    onRefresh: () => unawaited(
                                      _loadDanmaku(
                                        durationSeconds: _cleanDurationSeconds,
                                        forceRefresh: true,
                                      ),
                                    ),
                                    onClose: () => setState(
                                      () => _showFullscreenDanmakuDrawer = false,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          );
        },
      ),
    );

    final isDesktopSplit = !_isFullscreen &&
        MediaQuery.sizeOf(context).width >= AppBreakpoints.playerSplitWidth;

    final infoListView = ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.title,
                    style: Theme.of(context)
                        .textTheme
                        .titleLarge
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    widget.isLocalFile
                        ? '离线 $_currentEpisodeTitle'
                        : '${_activeSource?.sourceName ?? ''} $_currentEpisodeTitle'
                            .trim(),
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            IconButton.filledTonal(
              tooltip: '投屏',
              onPressed: () => CastSheet.show(
                context,
                title: '${widget.title} $_currentEpisodeTitle',
                mediaUrl: _currentUrl,
                isLocalFile: widget.isLocalFile,
              ),
              icon: const Icon(Icons.cast_rounded),
            ),
            if (!widget.isLocalFile) ...[
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: '下载',
                onPressed: _enqueueDownload,
                icon: const Icon(Icons.download_rounded),
              ),
            ],
          ],
        ),
        if (_sources.length > 1) ...[
          const SizedBox(height: 16),
          Text(
            '来源线路',
            style: Theme.of(context)
                .textTheme
                .titleSmall
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          HorizontalSwipeExclusion(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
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
                          selected: i == _sourceIdx,
                          onSelected: (_) => _switchSource(i),
                        ),
                      ),
                  ],
                );
              },
              ),
            ),
          ),
        ],
        if (_episodes.length > 1) ...[
          const SizedBox(height: 16),
          EpisodePickerSection(
            episodes: _episodes,
            activeIndex: _episodeIdx,
            activeTitle: _currentEpisodeTitle,
            episodeNames: _episodeNames,
            initialDescending: _episodeSortDescending,
            onDescendingChanged: (v) => _episodeSortDescending = v,
            onSelectEpisode: _switchEpisode,
          ),
        ],
        if (_summary.isNotEmpty) ...[
          const SizedBox(height: 16),
          Row(
            children: [
              Text(
                '简介',
                style: Theme.of(context)
                    .textTheme
                    .titleSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              if (_summary.length > 68 || _summary.contains('\n'))
                GestureDetector(
                  onTap: () =>
                      setState(() => _summaryExpanded = !_summaryExpanded),
                  child: Text(
                    _summaryExpanded ? '收起' : '展开',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: cs.primary,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topLeft,
            child: Text(
              _summary,
              maxLines: _summaryExpanded ? null : 3,
              overflow: _summaryExpanded
                  ? TextOverflow.visible
                  : TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                    height: 1.5,
                  ),
            ),
          ),
        ],
        const SizedBox(height: 18),
        CommunityReviewsSection(
          title: widget.title,
          doubanId: _doubanId,
          useOfflineCache: widget.isLocalFile,
        ),
      ],
    );

    final bodyContent = _isFullscreen
        ? Scaffold(
            backgroundColor: Colors.black,
            body: playerArea,
          )
        : isDesktopSplit
            ? Scaffold(
                body: Row(
                  children: [
                    Expanded(
                      child: Container(
                        color: Colors.black,
                        alignment: Alignment.center,
                        child: playerArea,
                      ),
                    ),
                    VerticalDivider(
                      width: 1,
                      thickness: 1,
                      color: cs.outlineVariant.withValues(alpha: 0.5),
                    ),
                    SizedBox(
                      width: 370,
                      child: SafeArea(left: false, child: infoListView),
                    ),
                  ],
                ),
              )
            : Scaffold(
                body: SafeArea(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      playerArea,
                      Expanded(child: infoListView),
                    ],
                  ),
                ),
              );

    return PopScope(
      canPop: !_isLocked && !_isFullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_isLocked) {
          setState(() => _showLockHint = true);
          _scheduleLockHintHide();
          _showToastHud(Icons.lock_rounded, '已锁定');
        } else if (_isFullscreen) {
          _toggleFullscreen();
        }
      },
      child: bodyContent,
    );
  }

  Widget _buildAnimatedLockButton({required bool visible}) {
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedSlide(
        offset: visible ? Offset.zero : const Offset(0.35, 0),
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        child: AnimatedOpacity(
          opacity: visible ? 1.0 : 0.0,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          child: _buildLockButton(),
        ),
      ),
    );
  }

  Widget _buildAnimatedLoadingHud({required bool controlsVisible}) {
    // 控件隐藏或初次加载时居中显示带进度的加载胶囊；控件显示且处于播放中缓冲时由中部播放键位置承接，避免重叠
    final showCenterPill = _error == null &&
        (_loading ||
            (_isBuffering &&
                !controlsVisible &&
                _hudMode == _PlayerHudMode.none));
    final label = _loading ? _loadStageLabel : '缓冲中';
    final progress = _loading ? _loadStageProgress : null;

    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: showCenterPill ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        child: showCenterPill
            ? _HudPill(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: SizedBox(
                  width: 158,
                  child: LoadingProgressBar(
                    label: label,
                    progress: progress,
                    darkOverlay: true,
                    padding: EdgeInsets.zero,
                  ),
                ),
              )
            : const SizedBox.shrink(),
      ),
    );
  }

  Widget _buildLockButton() {
    return Material(
      color: Colors.black.withValues(alpha: 0.55),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: _toggleLock,
        child: Tooltip(
          message: _isLocked ? '解锁' : '锁定',
          child: SizedBox(
            width: 38,
            height: 38,
            child: Icon(
              _isLocked ? Icons.lock_rounded : Icons.lock_open_rounded,
              color: Colors.white,
              size: 19,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGestureHud() {
    switch (_hudMode) {
      case _PlayerHudMode.none:
        return const SizedBox.shrink();
      case _PlayerHudMode.brightness:
        return _HudMeter(
          icon: _brightnessIcon(_brightness),
          value: _brightness,
          label: '${(_brightness * 100).round()}%',
        );
      case _PlayerHudMode.volume:
        return _HudMeter(
          icon: _volumeIcon(_systemVolume),
          value: _systemVolume,
          label: '${(_systemVolume * 100).round()}%',
        );
      case _PlayerHudMode.seek:
        final dur = _controller?.value.duration ?? Duration.zero;
        final preview = _seekPreviewPos ?? Duration.zero;
        final diffSec =
            (preview.inMilliseconds - _seekDragStart.inMilliseconds) ~/ 1000;
        final diffText = diffSec >= 0 ? '+${diffSec}s' : '${diffSec}s';
        final ratio = dur.inMilliseconds > 0
            ? (preview.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0)
            : 0.0;
        return _HudPill(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: SizedBox(
            width: 156,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      diffSec >= 0
                          ? Icons.fast_forward_rounded
                          : Icons.fast_rewind_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${_formatTime(preview)} / ${_formatTime(dur)}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  diffText,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 11,
                  ),
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: ratio,
                    minHeight: 3,
                    backgroundColor: Colors.white24,
                    valueColor: const AlwaysStoppedAnimation(Colors.white),
                  ),
                ),
              ],
            ),
          ),
        );
      case _PlayerHudMode.toast:
        return _HudPill(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(_hudToastIcon, color: Colors.white, size: 17),
              const SizedBox(width: 6),
              Text(
                _hudToastText,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        );
    }
  }

  Widget _buildQuickPanel() {
    switch (_quickPanel) {
      case _QuickPanelMode.none:
        return const SizedBox.shrink();
      case _QuickPanelMode.speed:
        return _HudPill(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: HorizontalSwipeExclusion(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
              mainAxisSize: MainAxisSize.min,
              children: PlayerGestureMath.supportedSpeeds.map((s) {
                final selected = (_speed - s).abs() < 0.01;
                return InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _setPlaybackSpeed(s),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: selected ? Colors.white : Colors.transparent,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      PlayerGestureMath.formatSpeedLabel(s),
                      style: TextStyle(
                        color: selected ? Colors.black : Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                );
              }).toList(),
              ),
            ),
          ),
        );
    }
  }

  SliderThemeData _miniSliderTheme(BuildContext context) {
    return SliderTheme.of(context).copyWith(
      trackHeight: 2.5,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 11),
      activeTrackColor: Colors.white,
      secondaryActiveTrackColor: Colors.white54,
      inactiveTrackColor: Colors.white24,
      thumbColor: Colors.white,
    );
  }

  Widget _buildOverlayControls({required bool visible}) {
    final c = _controller;
    final pos = c?.value.position ?? Duration.zero;
    final dur = c?.value.duration ?? Duration.zero;
    final maxMs = dur.inMilliseconds > 0 ? dur.inMilliseconds.toDouble() : 1.0;
    final displayMs =
        (_sliderDragMs ?? pos.inMilliseconds.toDouble()).clamp(0.0, maxMs);
    final bufferedMs = _bufferedEndMs(c?.value, maxMs);
    final displayPos = Duration(milliseconds: displayMs.round());

    const animDur = Duration(milliseconds: 220);
    const animCurve = Curves.easeOutCubic;

    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          opacity: visible ? 1.0 : 0.0,
          duration: animDur,
          curve: animCurve,
          child: ClipRect(
            child: Container(
              color: Colors.black.withValues(alpha: 0.36),
              padding: EdgeInsets.symmetric(
                horizontal: _isFullscreen ? 14 : 6,
                vertical: _isFullscreen ? 8 : 2,
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // 顶部栏：滑入滑出
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: AnimatedSlide(
                      offset: visible ? Offset.zero : const Offset(0, -0.35),
                      duration: animDur,
                      curve: animCurve,
                      child: SizedBox(
                        height: 38,
                        child: Row(
                        children: [
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            color: Colors.white,
                            onPressed: () {
                              if (_isFullscreen) {
                                _toggleFullscreen();
                              } else {
                                Navigator.of(context).pop();
                              }
                            },
                            icon: const Icon(
                              Icons.arrow_back_rounded,
                              size: 20,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              '${widget.title} $_currentEpisodeTitle',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: '投屏',
                            color: Colors.white,
                            onPressed: () => CastSheet.show(
                              context,
                              title: '${widget.title} $_currentEpisodeTitle',
                              mediaUrl: _currentUrl,
                              isLocalFile: widget.isLocalFile,
                            ),
                            icon: const Icon(Icons.cast_rounded, size: 19),
                          ),
                        ],
                      ),
                    ),
                    ),
                  ),

                  // 中部播放控制或快捷调节条：精确居中于视频区域
                  AnimatedScale(
                    scale: visible ? 1.0 : 0.94,
                    duration: const Duration(milliseconds: 200),
                    curve: animCurve,
                    child: _quickPanel != _QuickPanelMode.none
                        ? _buildQuickPanel()
                        : (_loading
                            ? const SizedBox.shrink()
                            : Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  // 上一集/下一集固定占位，保证中心播放按钮始终位于视频正中
                                  Visibility(
                                    visible: _hasPreviousEpisode,
                                    maintainSize: true,
                                    maintainAnimation: true,
                                    maintainState: true,
                                    child: IconButton(
                                      visualDensity: VisualDensity.compact,
                                      tooltip: '上一集',
                                      color: Colors.white,
                                      iconSize: 28,
                                      onPressed: () =>
                                          _switchEpisode(_episodeIdx - 1),
                                      icon: Transform.flip(
                                        flipX: true,
                                        child: const Icon(
                                          Icons.skip_next_rounded,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    tooltip: '快退 10 秒',
                                    color: Colors.white,
                                    iconSize: 28,
                                    onPressed: () => _seekRelative(-10),
                                    icon: const Icon(Icons.replay_10_rounded),
                                  ),
                                  const SizedBox(width: 14),
                                  SizedBox(
                                    width: 48,
                                    height: 48,
                                    child: Center(
                                      child: AnimatedSwitcher(
                                        duration: const Duration(
                                          milliseconds: 160,
                                        ),
                                        child: _isBuffering
                                            ? const SizedBox(
                                                key: ValueKey('center_buf'),
                                                width: 28,
                                                height: 28,
                                                child:
                                                    CircularProgressIndicator(
                                                  strokeWidth: 2.6,
                                                  color: Colors.white,
                                                ),
                                              )
                                            : IconButton(
                                                key: const ValueKey(
                                                  'center_play',
                                                ),
                                                visualDensity:
                                                    VisualDensity.compact,
                                                color: Colors.white,
                                                iconSize: 40,
                                                onPressed: _togglePlayPause,
                                                icon: Icon(
                                                  (c?.value.isPlaying ?? false)
                                                      ? Icons
                                                          .pause_circle_filled_rounded
                                                      : Icons
                                                          .play_circle_filled_rounded,
                                                ),
                                              ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    tooltip: '快进 10 秒',
                                    color: Colors.white,
                                    iconSize: 28,
                                    onPressed: () => _seekRelative(10),
                                    icon: const Icon(Icons.forward_10_rounded),
                                  ),
                                  const SizedBox(width: 6),
                                  Visibility(
                                    visible: _hasNextEpisode,
                                    maintainSize: true,
                                    maintainAnimation: true,
                                    maintainState: true,
                                    child: IconButton(
                                      visualDensity: VisualDensity.compact,
                                      tooltip: '下一集',
                                      color: Colors.white,
                                      iconSize: 26,
                                      onPressed: () =>
                                          _switchEpisode(_episodeIdx + 1),
                                      icon:
                                          const Icon(Icons.skip_next_rounded),
                                    ),
                                  ),
                                ],
                              )),
                  ),

                  // 底部进度条 + 快捷功能栏：滑入滑出
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: AnimatedSlide(
                      offset: visible ? Offset.zero : const Offset(0, 0.35),
                      duration: animDur,
                      curve: animCurve,
                      child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          height: 24,
                          child: Row(
                            children: [
                              const SizedBox(width: 6),
                              Text(
                                _formatTime(displayPos),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                ),
                              ),
                              Expanded(
                                child: SliderTheme(
                                  data: _miniSliderTheme(context),
                                  child: Slider(
                                    value: displayMs,
                                    secondaryTrackValue: bufferedMs,
                                    max: maxMs,
                                    onChangeStart: (v) {
                                      _hideTimer?.cancel();
                                      setState(() => _sliderDragMs = v);
                                    },
                                    onChanged: (v) =>
                                        setState(() => _sliderDragMs = v),
                                    onChangeEnd: (v) {
                                      _danmakuSeekSerial++;
                                      _controller?.seekTo(
                                        Duration(milliseconds: v.round()),
                                      );
                                      setState(() => _sliderDragMs = null);
                                      _scheduleControlsHide();
                                    },
                                  ),
                                ),
                              ),
                              Text(
                                _formatTime(dur),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                          ),
                        ),
                        SizedBox(
                          height: 32,
                          child: Row(
                            children: [
                              _OverlayActionChip(
                                icon: _danmakuSettings.enabled
                                    ? Icons.subtitles_outlined
                                    : Icons.subtitles_off_outlined,
                                label: '',
                                tooltip:
                                    _danmakuSettings.enabled ? '关闭弹幕' : '开启弹幕',
                                active: _danmakuSettings.enabled,
                                onTap: () {
                                  final next = !_danmakuSettings.enabled;
                                  unawaited(
                                    _updateDanmakuSettings(
                                      _danmakuSettings.copyWith(enabled: next),
                                    ),
                                  );
                                  _showToastHud(
                                    next
                                        ? Icons.subtitles_outlined
                                        : Icons.subtitles_off_outlined,
                                    next ? '弹幕已开' : '弹幕已关',
                                  );
                                  _scheduleControlsHide();
                                },
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 30,
                                  minHeight: 30,
                                ),
                                tooltip: '弹幕设置',
                                color: Colors.white,
                                onPressed: _openDanmakuSettings,
                                icon: const Icon(
                                  Icons.tune_rounded,
                                  size: 17,
                                ),
                              ),
                              const Spacer(),
                              _OverlayActionChip(
                                label: _speed == 1.0
                                    ? '倍速'
                                    : PlayerGestureMath.formatSpeedLabel(
                                        _speed,
                                      ),
                                active: _quickPanel == _QuickPanelMode.speed ||
                                    _speed != 1.0,
                                onTap: () =>
                                    _openQuickPanel(_QuickPanelMode.speed),
                              ),
                              const SizedBox(width: 6),
                              _OverlayActionChip(
                                icon: _volumeIcon(_systemVolume),
                                label: _systemVolume <= 0.01 ? '静音' : '声音',
                                tooltip: _systemVolume <= 0.01 ? '恢复声音' : '静音',
                                active: _systemVolume <= 0.01,
                                onTap: () => unawaited(_toggleMute()),
                              ),
                              const SizedBox(width: 4),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                                tooltip: _isFullscreen ? '退出全屏' : '全屏',
                                color: Colors.white,
                                onPressed: _toggleFullscreen,
                                icon: Icon(
                                  _isFullscreen
                                      ? Icons.fullscreen_exit_rounded
                                      : Icons.fullscreen_rounded,
                                  size: 20,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OverlayActionChip extends StatelessWidget {
  const _OverlayActionChip({
    this.icon,
    this.label = '',
    this.tooltip,
    required this.active,
    required this.onTap,
  });

  final IconData? icon;
  final String label;
  final String? tooltip;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hasLabel = label.isNotEmpty;
    final chip = InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: hasLabel ? 8 : 6,
          vertical: 4,
        ),
        decoration: BoxDecoration(
          color: active
              ? Colors.white.withValues(alpha: 0.22)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, color: Colors.white, size: hasLabel ? 14 : 18),
              if (hasLabel) const SizedBox(width: 3),
            ],
            if (hasLabel)
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
      ),
    );
    return tooltip == null ? chip : Tooltip(message: tooltip!, child: chip);
  }
}

class _HudPill extends StatelessWidget {
  const _HudPill({
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
  });

  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(10),
      ),
      child: child,
    );
  }
}

class _HudMeter extends StatelessWidget {
  const _HudMeter({
    required this.icon,
    required this.value,
    required this.label,
  });

  final IconData icon;
  final double value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return _HudPill(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white, size: 18),
          const SizedBox(width: 8),
          SizedBox(
            width: 88,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: value.clamp(0.0, 1.0),
                minHeight: 3.5,
                backgroundColor: Colors.white24,
                valueColor: const AlwaysStoppedAnimation(Colors.white),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 34,
            child: Text(
              label,
              textAlign: TextAlign.right,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
