import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../../core/platform/native_bridge.dart';
import '../../data/db/app_database.dart';
import '../../data/models/media_models.dart';
import '../../data/models/video_models.dart';
import '../../services/background_chart_collector.dart';
import '../../services/download_manager.dart';
import '../widgets/cast_sheet.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.title,
    required this.mediaUrl,
    this.video,
    this.sourceIndex = 0,
    this.episodeIndex = 0,
    this.isLocalFile = false,
    this.initialPositionMs = 0,
  });

  final String title;
  final String mediaUrl;
  final VideoItem? video;
  final int sourceIndex;
  final int episodeIndex;
  final bool isLocalFile;
  final int initialPositionMs;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  VideoPlayerController? _controller;
  bool _loading = true;
  String? _error;
  bool _showControls = true;
  bool _isFullscreen = false;
  double _speed = 1.0;

  late int _sourceIdx;
  late int _episodeIdx;
  late String _currentUrl;
  late String _currentEpisodeTitle;

  Timer? _hideTimer;
  Timer? _historyTimer;
  bool _autoNextTriggered = false;
  BackgroundChartCollector? _bgCollector;

  static const _speeds = [0.75, 1.0, 1.25, 1.5, 2.0];

  List<VideoSourceLine> get _sources => widget.video?.sources ?? const [];

  VideoSourceLine? get _activeSource =>
      (_sourceIdx >= 0 && _sourceIdx < _sources.length)
          ? _sources[_sourceIdx]
          : null;

  List<EpisodeItem> get _episodes => _activeSource?.episodes ?? const [];

  @override
  void initState() {
    super.initState();
    _sourceIdx = widget.sourceIndex;
    _episodeIdx = widget.episodeIndex;
    _currentUrl = widget.mediaUrl;
    _currentEpisodeTitle = _episodes.length > _episodeIdx
        ? _episodes[_episodeIdx].title
        : '正片';
    NativeBridge.setKeepScreenOn(true);
    _bgCollector = context.read<BackgroundChartCollector?>();
    _bgCollector?.setUserBusy(true);
    _initPlayer(_currentUrl, seekMs: widget.initialPositionMs);
  }

  Future<void> _initPlayer(String url, {int seekMs = 0}) async {
    setState(() {
      _loading = true;
      _error = null;
      _autoNextTriggered = false;
    });

    final prev = _controller;
    _controller = null;
    await prev?.dispose();

    try {
      final ctrl = widget.isLocalFile
          ? VideoPlayerController.file(File(url))
          : VideoPlayerController.networkUrl(
              Uri.parse(url),
              httpHeaders: const {
                'User-Agent':
                    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
              },
            );

      await ctrl.initialize();
      await ctrl.setPlaybackSpeed(_speed);
      if (seekMs > 2000) {
        final dur = ctrl.value.duration.inMilliseconds;
        if (dur > 0 && seekMs < dur - 3000) {
          await ctrl.seekTo(Duration(milliseconds: seekMs));
        }
      }
      await ctrl.play();
      ctrl.addListener(_onVideoTick);

      if (!mounted) {
        await ctrl.dispose();
        return;
      }
      setState(() {
        _controller = ctrl;
        _loading = false;
      });
      _scheduleControlsHide();
      _startHistoryTicker();
    } catch (_) {
      if (!mounted) return;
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
      setState(() => _error = '播放中断，请切换线路或重试');
      return;
    }
    if (v.isInitialized &&
        !_autoNextTriggered &&
        v.duration.inSeconds > 10 &&
        v.position >= v.duration - const Duration(milliseconds: 500) &&
        !v.isPlaying) {
      if (_episodeIdx + 1 < _episodes.length) {
        _autoNextTriggered = true;
        _switchEpisode(_episodeIdx + 1);
      }
    }
    setState(() {});
  }

  void _startHistoryTicker() {
    _historyTimer?.cancel();
    _historyTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _saveWatchHistory();
    });
  }

  Future<void> _saveWatchHistory() async {
    final vid = widget.video?.id;
    final c = _controller;
    if (vid == null || c == null || !c.value.isInitialized) return;
    await AppDatabase.instance.upsertWatchHistory(
      WatchHistoryEntry(
        videoId: vid,
        videoTitle: widget.video!.title,
        coverUrl: widget.video!.coverUrl,
        sourceName: _activeSource?.sourceName ?? '',
        episodeIndex: _episodeIdx,
        episodeTitle: _currentEpisodeTitle,
        playUrl: _currentUrl,
        positionMs: c.value.position.inMilliseconds,
        durationMs: c.value.duration.inMilliseconds,
        watchedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  void _scheduleControlsHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && (_controller?.value.isPlaying ?? false)) {
        setState(() => _showControls = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls) _scheduleControlsHide();
  }

  Future<void> _toggleFullscreen() async {
    _isFullscreen = !_isFullscreen;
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
    }
    if (mounted) setState(() {});
  }

  void _switchEpisode(int index) {
    if (index < 0 || index >= _episodes.length) return;
    final ep = _episodes[index];
    setState(() {
      _episodeIdx = index;
      _currentUrl = ep.url;
      _currentEpisodeTitle = ep.title;
    });
    _initPlayer(ep.url);
  }

  void _switchSource(int index) {
    if (index < 0 || index >= _sources.length) return;
    final nextEps = _sources[index].episodes;
    if (nextEps.isEmpty) return;
    final currentPosMs = _controller?.value.position.inMilliseconds ?? 0;
    final targetEpIdx = _episodeIdx.clamp(0, nextEps.length - 1);
    setState(() {
      _sourceIdx = index;
      _episodeIdx = targetEpIdx;
      _currentUrl = nextEps[targetEpIdx].url;
      _currentEpisodeTitle = nextEps[targetEpIdx].title;
    });
    _initPlayer(_currentUrl, seekMs: currentPosMs);
  }

  Future<void> _enqueueDownload() async {
    if (widget.isLocalFile) return;
    final dm = context.read<DownloadManager>();
    await dm.enqueue(
      videoId: widget.video?.id,
      videoTitle: widget.title,
      coverUrl: widget.video?.coverUrl ?? '',
      episodeTitle: _currentEpisodeTitle,
      sourceName: _activeSource?.sourceName ?? '网络流',
      sourceUrl: _currentUrl,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已加入下载 · $_currentEpisodeTitle')),
    );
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

  @override
  void dispose() {
    _bgCollector?.setUserBusy(false);
    _hideTimer?.cancel();
    _historyTimer?.cancel();
    unawaited(_saveWatchHistory());
    _controller?.removeListener(_onVideoTick);
    _controller?.dispose();
    NativeBridge.setKeepScreenOn(false);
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
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _toggleControls,
                onDoubleTap: () {
                  final c = _controller;
                  if (c == null) return;
                  c.value.isPlaying ? c.pause() : c.play();
                  setState(() {});
                },
              ),
            ),
            if (_loading)
              const CircularProgressIndicator(color: Colors.white),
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
            if (_showControls) _buildOverlayControls(),
          ],
        ),
      ),
    );

    if (_isFullscreen) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: playerArea,
      );
    }

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            playerArea,
            Expanded(
              child: ListView(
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
                                  ? '离线文件 · $_currentEpisodeTitle'
                                  : '${_activeSource?.sourceName ?? '网络源'} · $_currentEpisodeTitle',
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
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (var i = 0; i < _sources.length; i++)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(_sources[i].displayLabel),
                                selected: i == _sourceIdx,
                                onSelected: (_) => _switchSource(i),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (_episodes.length > 1) ...[
                    const SizedBox(height: 16),
                    Text(
                      '选集 (${_episodes.length})',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (var i = 0; i < _episodes.length; i++)
                          ChoiceChip(
                            label: Text(_episodes[i].title),
                            selected: i == _episodeIdx,
                            onSelected: (_) => _switchEpisode(i),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOverlayControls() {
    final c = _controller;
    final pos = c?.value.position ?? Duration.zero;
    final dur = c?.value.duration ?? Duration.zero;
    final maxMs = dur.inMilliseconds > 0 ? dur.inMilliseconds.toDouble() : 1.0;
    final curMs = pos.inMilliseconds.toDouble().clamp(0.0, maxMs);

    return Positioned.fill(
      child: Container(
        color: Colors.black.withValues(alpha: 0.35),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                IconButton(
                  color: Colors.white,
                  onPressed: () {
                    if (_isFullscreen) {
                      _toggleFullscreen();
                    } else {
                      Navigator.of(context).pop();
                    }
                  },
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
                Expanded(
                  child: Text(
                    '${widget.title} · $_currentEpisodeTitle',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                PopupMenuButton<double>(
                  initialValue: _speed,
                  onSelected: (v) {
                    setState(() => _speed = v);
                    _controller?.setPlaybackSpeed(v);
                  },
                  itemBuilder: (_) => _speeds
                      .map(
                        (s) => PopupMenuItem(
                          value: s,
                          child: Text('${s}x'),
                        ),
                      )
                      .toList(),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      '${_speed}x',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  color: Colors.white,
                  onPressed: () => CastSheet.show(
                    context,
                    title: '${widget.title} $_currentEpisodeTitle',
                    mediaUrl: _currentUrl,
                    isLocalFile: widget.isLocalFile,
                  ),
                  icon: const Icon(Icons.cast_rounded),
                ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  color: Colors.white,
                  iconSize: 32,
                  onPressed: () {
                    if (c == null) return;
                    c.seekTo(pos - const Duration(seconds: 10));
                    _scheduleControlsHide();
                  },
                  icon: const Icon(Icons.replay_10_rounded),
                ),
                const SizedBox(width: 20),
                IconButton(
                  color: Colors.white,
                  iconSize: 44,
                  onPressed: () {
                    if (c == null) return;
                    c.value.isPlaying ? c.pause() : c.play();
                    setState(() {});
                    _scheduleControlsHide();
                  },
                  icon: Icon(
                    (c?.value.isPlaying ?? false)
                        ? Icons.pause_circle_filled_rounded
                        : Icons.play_circle_filled_rounded,
                  ),
                ),
                const SizedBox(width: 20),
                IconButton(
                  color: Colors.white,
                  iconSize: 32,
                  onPressed: () {
                    if (c == null) return;
                    c.seekTo(pos + const Duration(seconds: 10));
                    _scheduleControlsHide();
                  },
                  icon: const Icon(Icons.forward_10_rounded),
                ),
              ],
            ),
            Row(
              children: [
                const SizedBox(width: 8),
                Text(
                  _formatTime(pos),
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 2.5,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 6,
                      ),
                      activeTrackColor: Colors.white,
                      inactiveTrackColor: Colors.white38,
                      thumbColor: Colors.white,
                    ),
                    child: Slider(
                      value: curMs,
                      max: maxMs,
                      onChanged: (v) {
                        _controller?.seekTo(Duration(milliseconds: v.round()));
                        _scheduleControlsHide();
                      },
                    ),
                  ),
                ),
                Text(
                  _formatTime(dur),
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
                IconButton(
                  color: Colors.white,
                  onPressed: _toggleFullscreen,
                  icon: Icon(
                    _isFullscreen
                        ? Icons.fullscreen_exit_rounded
                        : Icons.fullscreen_rounded,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
