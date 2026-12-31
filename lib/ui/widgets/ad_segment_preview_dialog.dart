import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../../services/hls_ad_cleaner.dart';
import '../../services/local_media_server.dart';

typedef AdPreviewControllerBuilder = Future<VideoPlayerController> Function(
  HlsDetectedAd segment,
);

/// 独立广告片段预览与手动标注卡片弹窗：
/// - 通过 `LocalMediaServer` 加载单段 `previewM3u8` 独立播放；
/// - 允许用户手动标识该片段为「过滤广告」或「恢复正片」，回调立即持久化到本地。
class AdSegmentPreviewDialog extends StatefulWidget {
  const AdSegmentPreviewDialog({
    super.key,
    required this.segment,
    required this.onMarkChanged,
    this.controllerBuilder,
  });

  final HlsDetectedAd segment;
  final Future<void> Function(bool isAd) onMarkChanged;
  final AdPreviewControllerBuilder? controllerBuilder;

  static String formatTimestamp(int ms) {
    final totalSec = math.max(0, ms ~/ 1000);
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  static String formatTimeRange(int startMs, int endMs) =>
      '${formatTimestamp(startMs)} - ${formatTimestamp(endMs)}';

  static Future<bool?> show(
    BuildContext context, {
    required HlsDetectedAd segment,
    required Future<void> Function(bool isAd) onMarkChanged,
    AdPreviewControllerBuilder? controllerBuilder,
  }) {
    return showGeneralDialog<bool>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭片段预览',
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (_, _, _) => AdSegmentPreviewDialog(
        segment: segment,
        onMarkChanged: onMarkChanged,
        controllerBuilder: controllerBuilder,
      ),
      transitionBuilder: (_, anim, _, child) {
        final curved = CurvedAnimation(
          parent: anim,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  @override
  State<AdSegmentPreviewDialog> createState() => _AdSegmentPreviewDialogState();
}

class _AdSegmentPreviewDialogState extends State<AdSegmentPreviewDialog> {
  static const _httpHeaders = <String, String>{
    'User-Agent':
        'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
  };

  VideoPlayerController? _controller;
  bool _loading = true;
  bool _failed = false;
  bool _muted = false;
  double? _dragMs;
  bool _saving = false;
  late bool _isAd;
  late bool _isManual;
  int _loadEpoch = 0;

  @override
  void initState() {
    super.initState();
    _isAd = widget.segment.isAd;
    _isManual = widget.segment.isManualOverride;
    _loadPreview();
  }

  Future<void> _loadPreview() async {
    final epoch = ++_loadEpoch;
    final prev = _controller;
    _controller = null;
    if (prev != null) {
      prev.removeListener(_onTick);
      unawaited(prev.dispose());
    }

    if (mounted) {
      setState(() {
        _loading = true;
        _failed = false;
        _dragMs = null;
      });
    }

    VideoPlayerController? ctrl;
    try {
      if (widget.controllerBuilder != null) {
        ctrl = await widget.controllerBuilder!(widget.segment);
      } else {
        final localUrl = await LocalMediaServer.instance
            .registerVirtualPlaylist(widget.segment.previewM3u8);
        ctrl = VideoPlayerController.networkUrl(
          Uri.parse(localUrl),
          httpHeaders: _httpHeaders,
        );
        await ctrl.initialize();
      }
      if (!mounted || epoch != _loadEpoch) {
        await ctrl.dispose();
        return;
      }
      await ctrl.setVolume(_muted ? 0.0 : 1.0);
      await ctrl.play();
      if (!mounted || epoch != _loadEpoch) {
        await ctrl.dispose();
        return;
      }
      ctrl.addListener(_onTick);
      setState(() {
        _controller = ctrl;
        _loading = false;
      });
    } catch (_) {
      if (ctrl != null) {
        unawaited(ctrl.dispose());
      }
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  void _onTick() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _togglePlayPause() async {
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    final v = ctrl.value;
    final isEnded = v.duration.inMilliseconds > 0 &&
        v.position.inMilliseconds >= v.duration.inMilliseconds - 200;
    if (v.isPlaying) {
      await ctrl.pause();
    } else {
      if (isEnded) {
        await ctrl.seekTo(Duration.zero);
      }
      await ctrl.play();
    }
  }

  Future<void> _toggleMute() async {
    setState(() => _muted = !_muted);
    await _controller?.setVolume(_muted ? 0.0 : 1.0);
  }

  Future<void> _selectMark(bool nextIsAd) async {
    if (_saving) return;
    if (_isAd == nextIsAd && _isManual) return;
    setState(() {
      _saving = true;
      _isAd = nextIsAd;
      _isManual = true;
    });
    try {
      await widget.onMarkChanged(nextIsAd);
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  void dispose() {
    _loadEpoch++;
    final ctrl = _controller;
    _controller = null;
    if (ctrl != null) {
      ctrl.removeListener(_onTick);
      unawaited(ctrl.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final screen = MediaQuery.sizeOf(context);
    final maxCardWidth = math.min(screen.width - 32, 460.0);
    final maxVideoHeight = math.min(screen.height * 0.44, 250.0).clamp(130.0, 250.0);

    final ctrl = _controller;
    final val = ctrl?.value;
    final initialized = val != null && val.isInitialized;
    final totalMs = initialized && val.duration.inMilliseconds > 0
        ? val.duration.inMilliseconds
        : math.max(1000, widget.segment.durationMs);
    final currentMs = (_dragMs ?? (val?.position.inMilliseconds.toDouble() ?? 0))
        .clamp(0.0, totalMs.toDouble());
    final isPlaying = initialized && val.isPlaying;
    final isEnded = initialized &&
        totalMs > 0 &&
        val.position.inMilliseconds >= totalMs - 200 &&
        !isPlaying;

    final rawAspect = (initialized && val.aspectRatio > 0.2)
        ? val.aspectRatio
        : (16 / 9);
    final safeAspect = rawAspect.clamp(0.6, 2.6);

    final timeMeta =
        '${AdSegmentPreviewDialog.formatTimeRange(widget.segment.startMs, widget.segment.endMs)} · ${widget.segment.durationSeconds}s';

    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxCardWidth,
            maxHeight: screen.height - 32,
          ),
          child: Material(
            color: cs.surfaceContainerHigh,
            elevation: 6,
            shadowColor: Colors.black38,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                color: cs.outlineVariant.withValues(alpha: 0.55),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '片段 ${widget.segment.index + 1}',
                                style: tt.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: cs.onSurface,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                timeMeta,
                                style: tt.labelSmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: () => Navigator.of(context).pop(_isAd),
                          icon: Icon(
                            Icons.close_rounded,
                            size: 20,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        color: Colors.black,
                        constraints: BoxConstraints(
                          minHeight: 130,
                          maxHeight: maxVideoHeight,
                        ),
                        width: double.infinity,
                        child: _buildVideoStage(
                          initialized: initialized,
                          aspectRatio: safeAspect,
                          isPlaying: isPlaying,
                          isEnded: isEnded,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                          onPressed: initialized ? _togglePlayPause : null,
                          icon: Icon(
                            isPlaying
                                ? Icons.pause_rounded
                                : (isEnded
                                    ? Icons.refresh_rounded
                                    : Icons.play_arrow_rounded),
                            size: 20,
                            color: cs.onSurface,
                          ),
                        ),
                        Text(
                          '${AdSegmentPreviewDialog.formatTimestamp(currentMs.round())} / ${AdSegmentPreviewDialog.formatTimestamp(totalMs)}',
                          style: tt.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        Expanded(
                          child: SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              trackHeight: 2.5,
                              thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 6,
                              ),
                              overlayShape: const RoundSliderOverlayShape(
                                overlayRadius: 12,
                              ),
                              activeTrackColor: cs.primary,
                              inactiveTrackColor:
                                  cs.outlineVariant.withValues(alpha: 0.5),
                              thumbColor: cs.primary,
                            ),
                            child: Slider(
                              value: currentMs,
                              min: 0,
                              max: totalMs.toDouble(),
                              onChanged: initialized
                                  ? (v) => setState(() => _dragMs = v)
                                  : null,
                              onChangeEnd: initialized
                                  ? (v) async {
                                      await ctrl?.seekTo(
                                        Duration(milliseconds: v.round()),
                                      );
                                      if (mounted) {
                                        setState(() => _dragMs = null);
                                      }
                                    }
                                  : null,
                            ),
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                          onPressed: initialized ? _toggleMute : null,
                          icon: Icon(
                            _muted
                                ? Icons.volume_off_rounded
                                : Icons.volume_up_rounded,
                            size: 18,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: _MarkOptionButton(
                            label: '过滤广告',
                            icon: Icons.close_rounded,
                            selected: _isAd,
                            busy: _saving,
                            onTap: () => unawaited(_selectMark(true)),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _MarkOptionButton(
                            label: '恢复正片',
                            icon: Icons.refresh_rounded,
                            selected: !_isAd,
                            busy: _saving,
                            onTap: () => unawaited(_selectMark(false)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVideoStage({
    required bool initialized,
    required double aspectRatio,
    required bool isPlaying,
    required bool isEnded,
  }) {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(
            strokeWidth: 2.2,
            color: Colors.white70,
          ),
        ),
      );
    }

    if (_failed || !initialized || _controller == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '片段加载失败',
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
            const SizedBox(height: 6),
            TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: _loadPreview,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _togglePlayPause,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Center(
            child: AspectRatio(
              aspectRatio: aspectRatio,
              child: VideoPlayer(_controller!),
            ),
          ),
          if (!isPlaying)
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.56),
                shape: BoxShape.circle,
              ),
              child: Icon(
                isEnded ? Icons.refresh_rounded : Icons.play_arrow_rounded,
                color: Colors.white,
                size: 26,
              ),
            ),
        ],
      ),
    );
  }
}

class _MarkOptionButton extends StatelessWidget {
  const _MarkOptionButton({
    required this.label,
    required this.icon,
    required this.selected,
    required this.busy,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bg = selected ? cs.primary : cs.surfaceContainerLowest;
    final fg = selected ? cs.onPrimary : cs.onSurface;
    final borderColor =
        selected ? cs.primary : cs.outlineVariant.withValues(alpha: 0.7);

    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: borderColor),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: busy ? null : onTap,
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(selected ? Icons.check_rounded : icon, size: 16, color: fg),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
