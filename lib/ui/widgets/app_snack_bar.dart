import 'package:material_ui/material_ui.dart';

/// 全局统一底部提示：
/// - 每次弹出前立即清除旧提示，绝不排队堆积；
/// - 点击提示条之外的任意空白区域时立即关闭当前提示，不影响提示条内按钮（如「去查看」）。
class AppSnackBar {
  static ScaffoldMessengerState? _activeMessenger;
  static GlobalKey? _activeContentKey;
  static String _activeSignature = '';
  static int _shownAtMs = 0;

  /// 时钟回调（默认读取系统毫秒时间戳，测试可注入确定性时钟）
  static int Function() clockMs = () => DateTime.now().millisecondsSinceEpoch;

  /// 重置全局静态引用（供测试或根路由重建时清理）
  static void reset() {
    _activeContentKey = null;
    _activeMessenger = null;
    _activeSignature = '';
    _shownAtMs = 0;
  }

  static void show(
    BuildContext context,
    String message, {
    String? actionLabel,
    VoidCallback? onAction,
    Duration duration = const Duration(seconds: 3),
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    showWithMessenger(
      messenger,
      message,
      actionLabel: actionLabel,
      onAction: onAction,
      duration: duration,
    );
  }

  static void showWithMessenger(
    ScaffoldMessengerState? messenger,
    String message, {
    String? actionLabel,
    VoidCallback? onAction,
    Duration duration = const Duration(seconds: 3),
  }) {
    if (messenger == null || !messenger.mounted) return;
    final now = clockMs();
    final sig = '${message.trim()}|${actionLabel ?? ''}';
    // 同一提示正在展示且未过短窗口时直接去重，不重复闪烁重弹
    if (_activeContentKey != null &&
        _activeMessenger != null &&
        _activeMessenger!.mounted &&
        _activeSignature == sig &&
        now - _shownAtMs < 1500) {
      return;
    }

    final contentKey = GlobalKey();
    _activeMessenger = messenger;
    _activeContentKey = contentKey;
    _activeSignature = sig;
    _shownAtMs = now;

    messenger.clearSnackBars();
    final controller = messenger.showSnackBar(
      SnackBar(
        content: KeyedSubtree(key: contentKey, child: Text(message)),
        duration: duration,
        action: (actionLabel != null && onAction != null)
            ? SnackBarAction(label: actionLabel, onPressed: onAction)
            : null,
      ),
    );
    controller.closed.then((_) {
      if (identical(_activeContentKey, contentKey)) {
        _activeContentKey = null;
        _activeMessenger = null;
        _activeSignature = '';
      }
    });
  }

  static void dismiss() {
    final messenger = _activeMessenger;
    _activeContentKey = null;
    _activeMessenger = null;
    _activeSignature = '';
    if (messenger != null && messenger.mounted) {
      // 使用正常退场动画收起，与弹出动画保持一致
      messenger.hideCurrentSnackBar();
    }
  }

  /// 供应用根部 `Listener` 调用：点击提示条区域之外立即移除提示
  static void handleGlobalPointerDown(PointerDownEvent event) {
    final messenger = _activeMessenger;
    final contentKey = _activeContentKey;
    if (messenger == null || contentKey == null) return;
    if (!messenger.mounted) {
      reset();
      return;
    }
    final now = clockMs();
    if (now - _shownAtMs < 120) return;

    final ctx = contentKey.currentContext;
    if (ctx == null) {
      dismiss();
      return;
    }
    final renderObj = ctx.findRenderObject();
    if (renderObj is RenderBox && renderObj.hasSize) {
      final topLeft = renderObj.localToGlobal(Offset.zero);
      final top = topLeft.dy - 18;
      final bottom = topLeft.dy + renderObj.size.height + 18;
      // 点击落在提示条纵向范围内（含右侧操作按钮）时不拦截，交由提示条自身处理
      if (event.position.dy >= top && event.position.dy <= bottom) {
        return;
      }
    }
    dismiss();
  }
}
