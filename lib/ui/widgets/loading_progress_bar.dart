import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// 统一的克制进度提示条：
/// - 传入 `progress`（0.0..1.0）时，平滑过渡展示真实进度百分比与计数；
/// - 未传入 `progress`（单次不透明网络请求）时，以渐近曲线平滑推进（8% -> 92%），
///   避免死板转圈或无限滚动条带来的加载焦虑。
class LoadingProgressBar extends StatefulWidget {
  const LoadingProgressBar({
    super.key,
    required this.label,
    this.progress,
    this.detail,
    this.darkOverlay = false,
    this.showPercent = true,
    this.padding = const EdgeInsets.fromLTRB(12, 6, 12, 6),
  });

  final String label;
  final double? progress;
  final String? detail;
  final bool darkOverlay;
  final bool showPercent;
  final EdgeInsetsGeometry padding;

  /// 单次请求渐近估算曲线（单位秒）：快速起步后平滑趋近上限，永不卡死在 0%
  static double asymptoticProgress(
    double elapsedSec, {
    double start = 0.08,
    double cap = 0.92,
    double tau = 2.6,
  }) {
    if (elapsedSec <= 0) return start;
    final eased = start + (cap - start) * (1.0 - math.exp(-elapsedSec / tau));
    return eased.clamp(start, cap);
  }

  @override
  State<LoadingProgressBar> createState() => _LoadingProgressBarState();
}

class _LoadingProgressBarState extends State<LoadingProgressBar> {
  Timer? _timer;
  double _elapsedSec = 0.0;

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant LoadingProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.progress == null) != (widget.progress == null)) {
      _elapsedSec = 0.0;
      _syncTimer();
    }
  }

  void _syncTimer() {
    if (widget.progress != null) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(const Duration(milliseconds: 120), (_) {
      if (!mounted) return;
      setState(() => _elapsedSec += 0.12);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final target = widget.progress != null
        ? widget.progress!.clamp(0.0, 1.0)
        : LoadingProgressBar.asymptoticProgress(_elapsedSec);

    final fg = widget.darkOverlay ? Colors.white : cs.onSurface;
    final muted = widget.darkOverlay ? Colors.white70 : cs.onSurfaceVariant;
    final trackColor = widget.darkOverlay
        ? Colors.white.withValues(alpha: 0.22)
        : cs.surfaceContainerHighest;
    final fillColor = widget.darkOverlay ? Colors.white : cs.primary;

    return RepaintBoundary(
      child: Padding(
        padding: widget.padding,
        child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: target),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        builder: (_, value, _) {
          final pct = (value * 100).clamp(0, 100).round();
          final rightParts = <String>[
            if ((widget.detail ?? '').isNotEmpty) widget.detail!,
            if (widget.showPercent) '$pct%',
          ];
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.labelSmall?.copyWith(
                        color: fg,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (rightParts.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Text(
                      rightParts.join('  '),
                      style: tt.labelSmall?.copyWith(
                        color: muted,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 5),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: SizedBox(
                  height: 3.5,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(color: trackColor),
                      FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: value.clamp(0.02, 1.0),
                        child: ColoredBox(color: fillColor),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
    );
  }
}
