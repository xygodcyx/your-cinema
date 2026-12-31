import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/models/community_models.dart';

class DanmakuSettings {
  const DanmakuSettings({
    this.enabled = true,
    this.opacity = 0.85,
    this.fontScale = 1.0,
    this.areaFraction = 0.5,
  });

  final bool enabled;
  final double opacity; // 0.3..1.0
  final double fontScale; // 0.8..1.35
  final double areaFraction; // 0.25 | 0.5 | 0.75 | 1.0

  DanmakuSettings copyWith({
    bool? enabled,
    double? opacity,
    double? fontScale,
    double? areaFraction,
  }) {
    return DanmakuSettings(
      enabled: enabled ?? this.enabled,
      opacity: opacity ?? this.opacity,
      fontScale: fontScale ?? this.fontScale,
      areaFraction: areaFraction ?? this.areaFraction,
    );
  }
}

class _ActiveDanmaku {
  _ActiveDanmaku({
    required this.item,
    required this.lane,
    required this.x,
    required this.width,
    required this.speedPxPerSec,
    required this.remainingSec,
    required this.strokePainter,
    required this.fillPainter,
  });

  final DanmakuItem item;
  final int lane;
  double x;
  final double width;
  final double speedPxPerSec;
  double remainingSec;
  final TextPainter strokePainter;
  final TextPainter fillPainter;
}

/// 60fps CustomPainter 弹幕渲染层：
/// - 预排版 TextPainter 避免逐帧重建 Widget 树；
/// - 智能轨道碰撞检测避免多平台万级弹幕重叠；
/// - 自动同步暂停、倍速、快进/快退与全屏尺寸切换。
class DanmakuOverlay extends StatefulWidget {
  const DanmakuOverlay({
    super.key,
    required this.items,
    required this.positionMs,
    required this.isPlaying,
    required this.playbackSpeed,
    required this.settings,
    this.isFullscreen = false,
    this.allowSpawn = true,
    this.seekSerial = 0,
  });

  final List<DanmakuItem> items;
  final int positionMs;
  final bool isPlaying;
  final double playbackSpeed;
  final DanmakuSettings settings;
  final bool isFullscreen;
  final bool allowSpawn;
  final int seekSerial;

  @override
  State<DanmakuOverlay> createState() => _DanmakuOverlayState();
}

class _DanmakuOverlayState extends State<DanmakuOverlay>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final List<_ActiveDanmaku> _active = [];

  Duration _lastTick = Duration.zero;
  int _lastPositionMs = -1;
  double _estimatedPositionMs = 0;
  int _cursor = 0;
  Size _viewport = Size.zero;

  double get _effectiveFontSize =>
      (widget.isFullscreen ? 16.5 : 12.5) * widget.settings.fontScale;

  double get _lineHeight => _effectiveFontSize * 1.38;

  @override
  void initState() {
    super.initState();
    _estimatedPositionMs = widget.positionMs.toDouble();
    _ticker = createTicker(_onTick);
    _syncTickerState();
  }

  @override
  void didUpdateWidget(covariant DanmakuOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);

    final itemsChanged = !identical(oldWidget.items, widget.items);
    final seekReset = oldWidget.seekSerial != widget.seekSerial;
    if (itemsChanged || seekReset) {
      _clearActive();
      _cursor = _lowerBound(widget.items, widget.positionMs);
      _lastPositionMs = widget.positionMs;
      _estimatedPositionMs = widget.positionMs.toDouble();
    }

    if (oldWidget.settings.fontScale != widget.settings.fontScale ||
        oldWidget.isFullscreen != widget.isFullscreen ||
        oldWidget.settings.opacity != widget.settings.opacity) {
      _clearActive();
    }

    if (!widget.settings.enabled) {
      _clearActive();
    }

    if (widget.settings.enabled && widget.items.isNotEmpty) {
      final pos = widget.positionMs;
      if (!itemsChanged && !seekReset) {
        if (!widget.allowSpawn) {
          _cursor = _lowerBound(widget.items, pos);
          _lastPositionMs = pos;
          _estimatedPositionMs = pos.toDouble();
        } else if (_lastPositionMs < 0) {
          _cursor = _lowerBound(widget.items, pos);
          _lastPositionMs = pos;
          _estimatedPositionMs = pos.toDouble();
        } else {
          final jump = pos - _lastPositionMs;
          if (jump < -800) {
            // 仅明显的回退才视为重新定位并清空轨道；向前推进（如缓冲恢复）保持当前弹幕连续
            _clearActive();
            _cursor = _lowerBound(widget.items, pos);
            _lastPositionMs = pos;
            _estimatedPositionMs = pos.toDouble();
          } else if (jump > 0) {
            _lastPositionMs = pos;
            _estimatedPositionMs = pos.toDouble();
            if (widget.isPlaying && widget.allowSpawn && _viewport.width > 0) {
              _spawnUpTo(pos);
            } else {
              _cursor = _lowerBound(widget.items, pos);
            }
          } else if (!widget.isPlaying) {
            _estimatedPositionMs = pos.toDouble();
          }
        }
      }
    }

    _syncTickerState();
  }

  void _syncTickerState() {
    final shouldRun = widget.settings.enabled &&
        widget.isPlaying &&
        (widget.items.isNotEmpty || _active.isNotEmpty);
    if (shouldRun && !_ticker.isActive) {
      _lastTick = Duration.zero;
      _ticker.start();
    } else if (!shouldRun && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _clearActive() {
    for (final a in _active) {
      a.strokePainter.dispose();
      a.fillPainter.dispose();
    }
    _active.clear();
  }

  void _onTick(Duration elapsed) {
    if (_lastTick == Duration.zero) {
      _lastTick = elapsed;
      return;
    }
    final dtSec =
        ((elapsed - _lastTick).inMicroseconds / 1000000.0).clamp(0.0, 0.12);
    _lastTick = elapsed;

    if (!widget.isPlaying || !widget.settings.enabled) return;

    final speedFactor = widget.playbackSpeed.clamp(0.5, 3.0);
    var changed = false;
    final beforeActive = _active.length;

    if (widget.allowSpawn &&
        widget.items.isNotEmpty &&
        _viewport.width > 0 &&
        _viewport.height > 0) {
      // 用帧间插值推进时间轴，逐帧生成新弹幕，避免仅在视频 100ms 更新回调时成批冒出新弹幕
      _estimatedPositionMs += dtSec * 1000 * speedFactor;
      _spawnUpTo(_estimatedPositionMs.round());
    }

    for (var i = _active.length - 1; i >= 0; i--) {
      final a = _active[i];
      if (a.item.mode == DanmakuMode.scroll) {
        a.x -= a.speedPxPerSec * speedFactor * dtSec;
        if (a.x + a.width < -16) {
          a.strokePainter.dispose();
          a.fillPainter.dispose();
          _active.removeAt(i);
        }
      } else {
        a.remainingSec -= dtSec * speedFactor;
        if (a.remainingSec <= 0) {
          a.strokePainter.dispose();
          a.fillPainter.dispose();
          _active.removeAt(i);
        }
      }
      changed = true;
    }

    if ((changed || _active.length != beforeActive) && mounted) {
      setState(() {});
    }
  }

  void _spawnUpTo(int currentMs) {
    if (_viewport.width <= 0 || _viewport.height <= 0) return;
    final items = widget.items;
    final maxActive = widget.isFullscreen ? 72 : 34;

    // 单帧最多生成 6 条，达到上限时保留游标留待下一帧继续，避免密集弹幕被整批丢弃造成空窗
    var spawnedThisFrame = 0;
    while (_cursor < items.length && items[_cursor].timeMs <= currentMs) {
      if (_active.length >= maxActive || spawnedThisFrame >= 6) break;
      final d = items[_cursor];
      _cursor++;
      if (currentMs - d.timeMs > 1800) continue;
      if (_trySpawn(d)) {
        spawnedThisFrame++;
      }
    }
  }

  bool _trySpawn(DanmakuItem d) {
    final w = _viewport.width;
    final usableH =
        (_viewport.height * widget.settings.areaFraction).clamp(_lineHeight, _viewport.height);
    final totalLanes = math.max(1, (usableH / _lineHeight).floor());

    final fontSize = _effectiveFontSize;
    final alpha = widget.settings.opacity.clamp(0.25, 1.0);
    final fillColor = Color(d.colorValue).withValues(alpha: alpha);
    final strokeColor = Colors.black.withValues(alpha: alpha * 0.85);

    final strokePainter = TextPainter(
      text: TextSpan(
        text: d.text,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w600,
          foreground: Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = widget.isFullscreen ? 2.4 : 1.8
            ..color = strokeColor,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();

    final fillPainter = TextPainter(
      text: TextSpan(
        text: d.text,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w600,
          color: fillColor,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();

    final textW = fillPainter.width;

    if (d.mode == DanmakuMode.scroll) {
      // 横屏约 8.5 秒、竖屏约 6.5 秒滚过全屏，略长文本稍快保持自然节奏
      final baseSec = widget.isFullscreen ? 8.2 : 6.2;
      final speed = (w + textW) / baseSec;
      final lane = _pickScrollLane(totalLanes, w, textW, speed);
      if (lane < 0) {
        strokePainter.dispose();
        fillPainter.dispose();
        return false;
      }
      _active.add(
        _ActiveDanmaku(
          item: d,
          lane: lane,
          x: w + 8,
          width: textW,
          speedPxPerSec: speed,
          remainingSec: baseSec,
          strokePainter: strokePainter,
          fillPainter: fillPainter,
        ),
      );
      return true;
    } else {
      final isBottom = d.mode == DanmakuMode.bottom;
      final maxFixedLanes = math.min(totalLanes, 4);
      final lane = _pickFixedLane(maxFixedLanes, d.mode);
      if (lane < 0) {
        strokePainter.dispose();
        fillPainter.dispose();
        return false;
      }
      final mappedLane = isBottom
          ? math.max(0, (_viewport.height / _lineHeight).floor() - 1 - lane)
          : lane;
      _active.add(
        _ActiveDanmaku(
          item: d,
          lane: mappedLane,
          x: ((w - textW) / 2).clamp(8.0, math.max(8.0, w - textW)),
          width: textW,
          speedPxPerSec: 0,
          remainingSec: 3.8,
          strokePainter: strokePainter,
          fillPainter: fillPainter,
        ),
      );
      return true;
    }
  }

  int _pickScrollLane(
    int totalLanes,
    double viewportW,
    double newW,
    double newSpeed,
  ) {
    const gap = 22.0;
    for (var lane = 0; lane < totalLanes; lane++) {
      _ActiveDanmaku? rightmost;
      for (final a in _active) {
        if (a.item.mode == DanmakuMode.scroll && a.lane == lane) {
          if (rightmost == null || (a.x + a.width) > (rightmost.x + rightmost.width)) {
            rightmost = a;
          }
        }
      }
      if (rightmost == null) return lane;
      final prevTail = rightmost.x + rightmost.width;
      if (prevTail + gap > viewportW) continue;
      // 追及碰撞检测：确保新弹幕在旧弹幕离场前不会追尾重叠
      if (newSpeed > rightmost.speedPxPerSec) {
        final timeToExit = (prevTail) / rightmost.speedPxPerSec;
        final catchUpDist = (newSpeed - rightmost.speedPxPerSec) * timeToExit;
        if (viewportW - prevTail - gap < catchUpDist) continue;
      }
      return lane;
    }
    return -1;
  }

  int _pickFixedLane(int maxLanes, DanmakuMode mode) {
    final occupied = <int>{};
    for (final a in _active) {
      if (a.item.mode == mode) occupied.add(a.lane);
    }
    for (var i = 0; i < maxLanes; i++) {
      if (!occupied.contains(i)) return i;
    }
    return -1;
  }

  static int _lowerBound(List<DanmakuItem> list, int targetMs) {
    var lo = 0;
    var hi = list.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (list[mid].timeMs < targetMs) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _clearActive();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.settings.enabled) return const SizedBox.shrink();
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (_, constraints) {
          _viewport = Size(constraints.maxWidth, constraints.maxHeight);
          return CustomPaint(
            size: _viewport,
            painter: _DanmakuCanvasPainter(
              active: _active,
              lineHeight: _lineHeight,
            ),
          );
        },
      ),
    );
  }
}

class _DanmakuCanvasPainter extends CustomPainter {
  _DanmakuCanvasPainter({
    required this.active,
    required this.lineHeight,
  });

  final List<_ActiveDanmaku> active;
  final double lineHeight;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    for (final d in active) {
      final y = 6.0 + d.lane * lineHeight;
      if (y + lineHeight > size.height) continue;
      final offset = Offset(d.x, y);
      d.strokePainter.paint(canvas, offset);
      d.fillPainter.paint(canvas, offset);
    }
  }

  @override
  bool shouldRepaint(covariant _DanmakuCanvasPainter oldDelegate) => true;
}
