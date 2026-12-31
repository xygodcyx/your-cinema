enum PlayerDoubleTapZone { rewind, togglePlay, forward }

enum PlayerVerticalDragZone { brightness, volume }

/// 播放器手势计算纯函数（供 PlayerPage 与单元测试共用）
class PlayerGestureMath {
  static const List<double> supportedSpeeds = [
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    2.0,
    3.0,
  ];

  /// 双击分区：左侧 30% 快退，中间 40% 播放/暂停，右侧 30% 快进
  static PlayerDoubleTapZone classifyDoubleTapZone(
    double localDx,
    double width,
  ) {
    if (width <= 0) return PlayerDoubleTapZone.togglePlay;
    final ratio = localDx / width;
    if (ratio < 0.30) return PlayerDoubleTapZone.rewind;
    if (ratio > 0.70) return PlayerDoubleTapZone.forward;
    return PlayerDoubleTapZone.togglePlay;
  }

  /// 上下滑动分区：左半屏调亮度，右半屏调系统音量
  static PlayerVerticalDragZone classifyVerticalDragZone(
    double localDx,
    double width,
  ) {
    if (width <= 0) return PlayerVerticalDragZone.volume;
    return localDx < width * 0.5
        ? PlayerVerticalDragZone.brightness
        : PlayerVerticalDragZone.volume;
  }

  /// 根据累计垂直位移（向上为负、向下为正）计算 0.0..1.0 目标值
  static double adjustNormalizedValue({
    required double baseValue,
    required double totalDeltaY,
    required double areaHeight,
    double minValue = 0.0,
    double maxValue = 1.0,
  }) {
    final effectiveH = (areaHeight * 0.65).clamp(120.0, 480.0);
    final delta = -totalDeltaY / effectiveH;
    return (baseValue + delta).clamp(minValue, maxValue);
  }

  /// 根据水平滑动距离计算目标播放进度
  static Duration computeSeekTarget({
    required Duration startPosition,
    required double totalDeltaX,
    required double areaWidth,
    required Duration duration,
  }) {
    if (duration <= Duration.zero || areaWidth <= 0) {
      return startPosition;
    }
    // 满屏水平滑动对应 30..120 秒，兼顾短片精准度与长片快速拖拽
    final durSec = duration.inSeconds.toDouble();
    final spanSec = durSec.clamp(30.0, 120.0);
    final deltaMs = ((totalDeltaX / areaWidth) * spanSec * 1000).round();
    final targetMs = (startPosition.inMilliseconds + deltaMs)
        .clamp(0, duration.inMilliseconds);
    return Duration(milliseconds: targetMs);
  }

  /// 长按临时倍速：平时 2.0x，当前已 >= 2.0x 时提速至 3.0x
  static double longPressBoostSpeed(double currentSpeed) {
    return currentSpeed >= 2.0 ? 3.0 : 2.0;
  }

  static String formatSpeedLabel(double speed) {
    if (speed == speed.roundToDouble()) {
      return '${speed.toStringAsFixed(1)}x';
    }
    return '${speed}x';
  }
}
