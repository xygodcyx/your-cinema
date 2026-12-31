import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// 全局路由观察者：用于页面返回后同步主页 Tab 状态
final RouteObserver<ModalRoute<void>> appRouteObserver =
    RouteObserver<ModalRoute<void>>();

/// 轻量 GPU 平移页面转场：
/// - 规避 Android Material 3 默认 `ZoomPageTransitionsBuilder` 在图片密集页触发的双层
///   全屏 `saveLayer` 缩放透明合成导致的掉帧卡顿；
/// - 仅使用纯 GPU 矩阵位移 (`SlideTransition`) + 12px 左侧边缘轻阴影，配合 `RepaintBoundary`
///   保证 60/120fps 顺滑过渡，并在交互式右滑返回时线性 1:1 跟手。
class SmoothPageTransitionsBuilder extends PageTransitionsBuilder {
  const SmoothPageTransitionsBuilder();

  static final Animatable<Offset> _inLinearTween = Tween<Offset>(
    begin: const Offset(1.0, 0.0),
    end: Offset.zero,
  );

  static final Animatable<Offset> _inForwardTween = Tween<Offset>(
    begin: const Offset(1.0, 0.0),
    end: Offset.zero,
  ).chain(CurveTween(curve: Curves.fastEaseInToSlowEaseOut));

  static final Animatable<Offset> _inReverseTween = Tween<Offset>(
    begin: const Offset(1.0, 0.0),
    end: Offset.zero,
  ).chain(CurveTween(curve: Curves.fastEaseInToSlowEaseOut.flipped));

  static final Animatable<Offset> _outLinearTween = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(-0.22, 0.0),
  );

  static final Animatable<Offset> _outForwardTween = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(-0.22, 0.0),
  ).chain(CurveTween(curve: Curves.fastEaseInToSlowEaseOut));

  static final Animatable<Offset> _outReverseTween = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(-0.22, 0.0),
  ).chain(CurveTween(curve: Curves.fastEaseInToSlowEaseOut.flipped));

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final userGesture = route.navigator?.userGestureInProgress ?? false;
    final secondaryAnim = userGesture
        ? _outLinearTween
        : (secondaryAnimation.status == AnimationStatus.reverse
            ? _outReverseTween
            : _outForwardTween);
    final secondaryPosition = secondaryAnimation.drive(secondaryAnim);

    if (route.isFirst) {
      return SlideTransition(
        position: secondaryPosition,
        child: child,
      );
    }

    final primaryAnim = userGesture
        ? _inLinearTween
        : (animation.status == AnimationStatus.reverse
            ? _inReverseTween
            : _inForwardTween);
    final primaryPosition = animation.drive(primaryAnim);

    return SlideTransition(
      position: secondaryPosition,
      child: SlideTransition(
        position: primaryPosition,
        child: DecoratedBox(
          decoration: const _EdgeShadowDecoration(),
          child: RepaintBoundary(child: child),
        ),
      ),
    );
  }
}

class _EdgeShadowDecoration extends Decoration {
  const _EdgeShadowDecoration();

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      const _EdgeShadowPainter();
}

class _EdgeShadowPainter extends BoxPainter {
  const _EdgeShadowPainter();

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null || size.isEmpty) return;
    final rect = Rect.fromLTWH(offset.dx - 12, offset.dy, 12, size.height);
    final paint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.centerRight,
        end: Alignment.centerLeft,
        colors: [Color(0x18000000), Color(0x00000000)],
      ).createShader(rect);
    canvas.drawRect(rect, paint);
  }
}

/// 交互式跟手返回句柄（1:1 驱动路由过渡进度并在松手时按位移/速度回弹或弹出）
class InteractivePopHandle {
  InteractivePopHandle._({
    required this._navigator,
    required this._controller,
    required this._getIsActive,
    required this._getIsCurrent,
  }) {
    if (_controller != null) {
      _navigator.didStartUserGesture();
    }
  }

  final NavigatorState _navigator;
  final AnimationController? _controller;
  final bool Function() _getIsActive;
  final bool Function() _getIsCurrent;
  double _fallbackDistance = 0;
  bool _ended = false;

  bool get isInteractive => _controller != null;

  void update(double primaryDelta, double viewportWidth) {
    if (_ended || viewportWidth <= 0) return;
    final ctrl = _controller;
    if (ctrl != null) {
      final fraction = primaryDelta / viewportWidth;
      ctrl.value = (ctrl.value - fraction).clamp(0.0, 1.0);
    } else {
      _fallbackDistance = math.max(0.0, _fallbackDistance + primaryDelta);
    }
  }

  void end(double primaryVelocity, double viewportWidth) {
    if (_ended) return;
    _ended = true;
    final width = viewportWidth > 0 ? viewportWidth : 360.0;
    final ctrl = _controller;
    if (ctrl == null) {
      if (_fallbackDistance >= width * 0.28 || primaryVelocity >= 320.0) {
        if (_navigator.mounted && _navigator.canPop()) {
          _navigator.maybePop();
        }
      }
      return;
    }

    final velocityFraction = primaryVelocity / width;
    final isCurrent = _getIsCurrent();
    final bool animateForward;
    if (!isCurrent) {
      animateForward = _getIsActive();
    } else if (velocityFraction.abs() >= 1.0) {
      animateForward = velocityFraction <= 0;
    } else {
      animateForward = ctrl.value > 0.62;
    }

    const curve = Curves.fastEaseInToSlowEaseOut;
    if (animateForward) {
      final remain = (1.0 - ctrl.value).clamp(0.0, 1.0);
      final ms = (remain * 220).round().clamp(90, 220);
      ctrl.animateTo(1.0, duration: Duration(milliseconds: ms), curve: curve);
    } else {
      if (isCurrent) {
        _navigator.pop();
      }
      if (ctrl.isAnimating) {
        final remain = ctrl.value.clamp(0.0, 1.0);
        final ms = (remain * 220).round().clamp(90, 220);
        ctrl.animateBack(
          0.0,
          duration: Duration(milliseconds: ms),
          curve: curve,
        );
      }
    }

    if (ctrl.isAnimating) {
      late AnimationStatusListener listener;
      listener = (AnimationStatus status) {
        if (status == AnimationStatus.completed ||
            status == AnimationStatus.dismissed) {
          _navigator.didStopUserGesture();
          ctrl.removeStatusListener(listener);
        }
      };
      ctrl.addStatusListener(listener);
    } else {
      _navigator.didStopUserGesture();
    }
  }

  void cancel() {
    end(-500.0, 360.0);
  }

  /// 在宿主 Widget 销毁时安全释放未结束的手势状态，不触发已销毁的动画控制器
  void disposeSafely() {
    if (_ended) return;
    _ended = true;
    if (_controller != null && _navigator.mounted) {
      _navigator.didStopUserGesture();
    }
  }
}

/// 统一平滑路由：
/// - 240ms/210ms 纯 GPU 位移过渡，无掉帧缩放透明叠层；
/// - 内置左侧边缘 24px 跟手返回，同时开放 [startInteractivePop] 供子页面在到达最左侧
///   标签页或整页右滑时无缝衔接 1:1 跟手返回。
class SmoothPageRoute<T> extends MaterialPageRoute<T> {
  SmoothPageRoute({
    required super.builder,
    super.settings,
    super.maintainState = true,
    super.fullscreenDialog = false,
  });

  static const double edgeBackWidth = 24.0;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 240);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 210);

  bool get _canInteractivePop {
    return !isFirst &&
        !fullscreenDialog &&
        isCurrent &&
        popDisposition != RoutePopDisposition.doNotPop &&
        navigator != null &&
        controller != null &&
        !navigator!.userGestureInProgress;
  }

  InteractivePopHandle? _beginInteractivePop() {
    if (!_canInteractivePop) return null;
    return InteractivePopHandle._(
      navigator: navigator!,
      controller: controller,
      getIsActive: () => isActive,
      getIsCurrent: () => isCurrent,
    );
  }

  /// 启动交互式返回（若当前路由为 [SmoothPageRoute] 则 1:1 跟手驱动路由动画；
  /// 否则退化为按位移/速度触发 `maybePop`）。
  static InteractivePopHandle? startInteractivePop(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route is SmoothPageRoute) {
      return route._beginInteractivePop();
    }
    final nav = Navigator.maybeOf(context);
    if (nav == null || !nav.canPop()) return null;
    return InteractivePopHandle._(
      navigator: nav,
      controller: null,
      getIsActive: () => route?.isActive ?? false,
      getIsCurrent: () => route?.isCurrent ?? false,
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final transitioned = const SmoothPageTransitionsBuilder().buildTransitions(
      this,
      context,
      animation,
      secondaryAnimation,
      child,
    );
    if (isFirst || fullscreenDialog) return transitioned;
    return _LeftEdgeBackDetector(
      onStartPop: _beginInteractivePop,
      child: transitioned,
    );
  }
}

class _LeftEdgeBackDetector extends StatefulWidget {
  const _LeftEdgeBackDetector({
    required this.onStartPop,
    required this.child,
  });

  final InteractivePopHandle? Function() onStartPop;
  final Widget child;

  @override
  State<_LeftEdgeBackDetector> createState() => _LeftEdgeBackDetectorState();
}

class _LeftEdgeBackDetectorState extends State<_LeftEdgeBackDetector> {
  InteractivePopHandle? _handle;

  @override
  void dispose() {
    _handle?.disposeSafely();
    _handle = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: SmoothPageRoute.edgeBackWidth,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: (_) {
              _handle = widget.onStartPop();
            },
            onHorizontalDragUpdate: (d) {
              _handle?.update(d.primaryDelta ?? 0.0, width);
            },
            onHorizontalDragEnd: (d) {
              _handle?.end(d.primaryVelocity ?? 0.0, width);
              _handle = null;
            },
            onHorizontalDragCancel: () {
              _handle?.cancel();
              _handle = null;
            },
          ),
        ),
      ],
    );
  }
}

// ============================================================================
// 统一嵌套 Tab 横滑协调器（HomeShell 外层页 + 页内 Tab PageView 无缝顺势切换）
// ============================================================================

/// 页内子标签 `PageView` 向外层协调器注册的描述
class InnerTabRegistration {
  InnerTabRegistration({
    required this.controller,
    required this.tabCount,
    required this.onJumpToTab,
  });

  final PageController controller;
  final int tabCount;
  final void Function(int index) onJumpToTab;
}

enum _DragLayer { none, inner, outer }

/// 统一管理「当前页内 Tab -> 到达左右边界顺势切换相邻主页面」的横向滑动状态机：
/// - 顺序：优先滑动当前页内 Tab；到最右侧继续向右翻（手指左滑 `delta < 0`）则顺势切到右侧主页面
///   的最左侧 Tab；到最左侧继续向左翻（手指右滑 `delta > 0`）则顺势切到左侧主页的最右侧 Tab；
/// - 非循环：在全局最左端或最右端停止，绝不循环跳转；
/// - 零闪烁：提前将即将滑入的相邻主页面对齐到入口边界 Tab（已挂载直接跳转，未挂载记录待消费标记）；
/// - 抗连滑吞事件：前一次惯性回弹距离目标页 <= 18% 时自动吸附到位，连续快滑绝不丢手势。
class TabSwipeCoordinator {
  TabSwipeCoordinator({
    required this.outerController,
    required this.outerPageCount,
  });

  final PageController outerController;
  final int outerPageCount;

  final Map<int, InnerTabRegistration> _innerPages = {};
  final Map<int, bool> _pendingEdgeEntry = {};

  _DragLayer _layer = _DragLayer.none;
  Drag? _activeDrag;
  InnerTabRegistration? _activeInner;
  DragStartDetails? _pendingStart;
  int _dragOriginOuterIndex = 0;
  double _dragOriginOuterPixels = 0;
  int _outerDirectionSign = 0; // -1 = 向右翻(outerIdx+1), +1 = 向左翻(outerIdx-1)

  void registerInnerPage(int outerPageIndex, InnerTabRegistration reg) {
    _innerPages[outerPageIndex] = reg;
  }

  void unregisterInnerPage(int outerPageIndex, PageController controller) {
    if (_innerPages[outerPageIndex]?.controller == controller) {
      _innerPages.remove(outerPageIndex);
    }
  }

  /// 子页面首次挂载时消费入口边界预设：`true` = 从右侧进入（落在最右 Tab），
  /// `false` = 从左侧进入（落在最左 Tab），`null` = 无预设。
  bool? consumePendingEdgeEntry(int outerPageIndex) {
    return _pendingEdgeEntry.remove(outerPageIndex);
  }

  /// 点击底部导航栏或显式跳转时清除待消费边界预设，保留目标页原有 Tab。
  void clearPendingEdgeEntry(int outerPageIndex) {
    _pendingEdgeEntry.remove(outerPageIndex);
  }

  int get currentOuterIndex {
    if (!outerController.hasClients) {
      return outerController.initialPage.clamp(0, outerPageCount - 1);
    }
    final pos = outerController.position;
    if (!pos.hasPixels || !pos.hasViewportDimension || pos.viewportDimension <= 0) {
      return outerController.initialPage.clamp(0, outerPageCount - 1);
    }
    return (pos.pixels / pos.viewportDimension)
        .round()
        .clamp(0, outerPageCount - 1);
  }

  bool canDragInDirection(double primaryDelta) {
    if (primaryDelta == 0 || !outerController.hasClients) return false;
    final outerPos = outerController.position;
    if (!outerPos.hasPixels || !outerPos.hasViewportDimension) return false;

    final outerIdx = currentOuterIndex;
    final inner = _innerPages[outerIdx];
    final innerPos =
        (inner != null && inner.controller.hasClients)
            ? inner.controller.position
            : null;

    if (primaryDelta < 0) {
      final innerCan =
          innerPos != null &&
          innerPos.hasPixels &&
          innerPos.pixels < innerPos.maxScrollExtent - 0.5;
      final outerCan = outerPos.pixels < outerPos.maxScrollExtent - 0.5;
      return innerCan || outerCan;
    } else {
      final innerCan =
          innerPos != null &&
          innerPos.hasPixels &&
          innerPos.pixels > innerPos.minScrollExtent + 0.5;
      final outerCan = outerPos.pixels > outerPos.minScrollExtent + 0.5;
      return innerCan || outerCan;
    }
  }

  void _prepareEdgeEntry(int targetOuterIndex, {required bool fromRight}) {
    if (targetOuterIndex < 0 || targetOuterIndex >= outerPageCount) return;
    final reg = _innerPages[targetOuterIndex];
    if (reg != null) {
      final targetTab = fromRight ? (reg.tabCount - 1) : 0;
      _pendingEdgeEntry.remove(targetOuterIndex);
      reg.onJumpToTab(targetTab);
    } else {
      _pendingEdgeEntry[targetOuterIndex] = fromRight;
    }
  }

  void _snapIfNearlySettled(PageController ctrl, int pageCount) {
    if (!ctrl.hasClients) return;
    final pos = ctrl.position;
    if (!pos.hasPixels || !pos.hasViewportDimension || pos.viewportDimension <= 0) {
      return;
    }
    final viewport = pos.viewportDimension;
    final nearest = (pos.pixels / viewport).round().clamp(0, pageCount - 1);
    final targetPixels = nearest * viewport;
    final diff = (pos.pixels - targetPixels).abs();
    if (diff > 0.5 && diff <= viewport * 0.18) {
      ctrl.jumpTo(targetPixels);
    }
  }

  bool _isMidTransition(PageController ctrl) {
    if (!ctrl.hasClients) return false;
    final pos = ctrl.position;
    if (!pos.hasPixels || !pos.hasViewportDimension || pos.viewportDimension <= 0) {
      return false;
    }
    final viewport = pos.viewportDimension;
    final nearest = (pos.pixels / viewport).round() * viewport;
    return (pos.pixels - nearest).abs() > 1.0;
  }

  DragStartDetails _startDetailsFromUpdate(DragUpdateDetails update) {
    return _pendingStart ??
        DragStartDetails(
          globalPosition: update.globalPosition,
          localPosition: update.localPosition,
          sourceTimeStamp: update.sourceTimeStamp,
        );
  }

  void _onDragCanceled() {
    _activeDrag = null;
    _activeInner = null;
    _layer = _DragLayer.none;
    _outerDirectionSign = 0;
  }

  void handleDragStart(DragStartDetails details) {
    if (_activeDrag != null) {
      _activeDrag!.end(DragEndDetails(primaryVelocity: 0));
      _activeDrag = null;
    }
    _layer = _DragLayer.none;
    _activeInner = null;
    _outerDirectionSign = 0;
    _pendingStart = details;

    if (!outerController.hasClients) return;
    final outerPos = outerController.position;
    if (!outerPos.hasPixels || !outerPos.hasViewportDimension) return;

    _snapIfNearlySettled(outerController, outerPageCount);
    if (_isMidTransition(outerController)) {
      _layer = _DragLayer.outer;
      _dragOriginOuterIndex = currentOuterIndex;
      _dragOriginOuterPixels = outerPos.pixels;
      _outerDirectionSign = 0;
      _activeDrag = outerPos.drag(details, _onDragCanceled);
      return;
    }

    _dragOriginOuterIndex = currentOuterIndex;
    _dragOriginOuterPixels = outerPos.pixels;

    final inner = _innerPages[_dragOriginOuterIndex];
    if (inner != null && inner.controller.hasClients) {
      _snapIfNearlySettled(inner.controller, inner.tabCount);
      if (_isMidTransition(inner.controller)) {
        _layer = _DragLayer.inner;
        _activeInner = inner;
        _activeDrag = inner.controller.position.drag(details, _onDragCanceled);
        return;
      }
    }
  }

  void handleDragUpdate(DragUpdateDetails details) {
    final delta = details.primaryDelta ?? 0.0;
    if (delta == 0.0 || !outerController.hasClients) return;
    final outerPos = outerController.position;
    if (!outerPos.hasPixels || !outerPos.hasViewportDimension) return;

    if (_layer == _DragLayer.none) {
      final outerIdx = currentOuterIndex;
      final inner = _innerPages[outerIdx];
      final innerPos =
          (inner != null && inner.controller.hasClients)
              ? inner.controller.position
              : null;

      final canInnerRight =
          innerPos != null &&
          innerPos.hasPixels &&
          innerPos.pixels < innerPos.maxScrollExtent - 0.5;
      final canInnerLeft =
          innerPos != null &&
          innerPos.hasPixels &&
          innerPos.pixels > innerPos.minScrollExtent + 0.5;
      final canOuterRight = outerPos.pixels < outerPos.maxScrollExtent - 0.5;
      final canOuterLeft = outerPos.pixels > outerPos.minScrollExtent + 0.5;

      if ((delta < 0 && canInnerRight) || (delta > 0 && canInnerLeft)) {
        _layer = _DragLayer.inner;
        _activeInner = inner;
        _activeDrag = innerPos.drag(
          _startDetailsFromUpdate(details),
          _onDragCanceled,
        );
      } else if (delta < 0 && canOuterRight) {
        _prepareEdgeEntry(outerIdx + 1, fromRight: false);
        _dragOriginOuterIndex = outerIdx;
        _dragOriginOuterPixels = outerPos.pixels;
        _outerDirectionSign = -1;
        _layer = _DragLayer.outer;
        _activeDrag = outerPos.drag(
          _startDetailsFromUpdate(details),
          _onDragCanceled,
        );
      } else if (delta > 0 && canOuterLeft) {
        _prepareEdgeEntry(outerIdx - 1, fromRight: true);
        _dragOriginOuterIndex = outerIdx;
        _dragOriginOuterPixels = outerPos.pixels;
        _outerDirectionSign = 1;
        _layer = _DragLayer.outer;
        _activeDrag = outerPos.drag(
          _startDetailsFromUpdate(details),
          _onDragCanceled,
        );
      } else {
        // 已在最左端或最右端：不循环，直接忽略
        return;
      }
    }

    // 单次超长拖动中内层恰好推到边界时，顺势无缝交接给外层 PageView
    if (_layer == _DragLayer.inner &&
        _activeInner != null &&
        _activeInner!.controller.hasClients) {
      final innerPos = _activeInner!.controller.position;
      final outerIdx = currentOuterIndex;
      final pushRightEdge =
          delta < 0 && innerPos.pixels >= innerPos.maxScrollExtent - 0.5;
      final pushLeftEdge =
          delta > 0 && innerPos.pixels <= innerPos.minScrollExtent + 0.5;

      if (pushRightEdge && outerPos.pixels < outerPos.maxScrollExtent - 0.5) {
        _activeDrag?.end(DragEndDetails(primaryVelocity: 0));
        _activeDrag = null;
        _activeInner = null;
        _prepareEdgeEntry(outerIdx + 1, fromRight: false);
        _dragOriginOuterIndex = outerIdx;
        _dragOriginOuterPixels = outerPos.pixels;
        _outerDirectionSign = -1;
        _layer = _DragLayer.outer;
        _activeDrag = outerPos.drag(
          _startDetailsFromUpdate(details),
          _onDragCanceled,
        );
      } else if (pushLeftEdge &&
          outerPos.pixels > outerPos.minScrollExtent + 0.5) {
        _activeDrag?.end(DragEndDetails(primaryVelocity: 0));
        _activeDrag = null;
        _activeInner = null;
        _prepareEdgeEntry(outerIdx - 1, fromRight: true);
        _dragOriginOuterIndex = outerIdx;
        _dragOriginOuterPixels = outerPos.pixels;
        _outerDirectionSign = 1;
        _layer = _DragLayer.outer;
        _activeDrag = outerPos.drag(
          _startDetailsFromUpdate(details),
          _onDragCanceled,
        );
      }
    }

    // 防止外层切页中途反向取消时越过起始页误切到反方向相邻页
    var effectiveDetails = details;
    if (_layer == _DragLayer.outer && _outerDirectionSign != 0) {
      final nextPixels = outerPos.pixels - delta;
      if (_outerDirectionSign < 0 && nextPixels < _dragOriginOuterPixels) {
        final clampedDelta = outerPos.pixels - _dragOriginOuterPixels;
        if (clampedDelta.abs() < 0.01) return;
        effectiveDetails = DragUpdateDetails(
          sourceTimeStamp: details.sourceTimeStamp,
          delta: Offset(clampedDelta, 0),
          primaryDelta: clampedDelta,
          globalPosition: details.globalPosition,
          localPosition: details.localPosition,
        );
      } else if (_outerDirectionSign > 0 &&
          nextPixels > _dragOriginOuterPixels) {
        final clampedDelta = outerPos.pixels - _dragOriginOuterPixels;
        if (clampedDelta.abs() < 0.01) return;
        effectiveDetails = DragUpdateDetails(
          sourceTimeStamp: details.sourceTimeStamp,
          delta: Offset(clampedDelta, 0),
          primaryDelta: clampedDelta,
          globalPosition: details.globalPosition,
          localPosition: details.localPosition,
        );
      }
    }

    _activeDrag?.update(effectiveDetails);
  }

  void handleDragEnd(DragEndDetails details) {
    final drag = _activeDrag;
    final layer = _layer;
    final dirSign = _outerDirectionSign;
    final originPixels = _dragOriginOuterPixels;

    _activeDrag = null;
    _activeInner = null;
    _layer = _DragLayer.none;
    _pendingStart = null;
    _outerDirectionSign = 0;

    if (drag == null) return;

    var effectiveDetails = details;
    if (layer == _DragLayer.outer &&
        dirSign != 0 &&
        outerController.hasClients) {
      final pixels = outerController.position.pixels;
      final vel = details.primaryVelocity ?? 0.0;
      final atOrigin = (pixels - originPixels).abs() <= 1.0;
      if (atOrigin &&
          ((dirSign < 0 && vel > 0) || (dirSign > 0 && vel < 0))) {
        effectiveDetails = DragEndDetails(primaryVelocity: 0);
      }
    }
    drag.end(effectiveDetails);
  }

  void handleDragCancel() {
    final drag = _activeDrag;
    _activeDrag = null;
    _activeInner = null;
    _layer = _DragLayer.none;
    _pendingStart = null;
    _outerDirectionSign = 0;
    drag?.cancel();
  }

  /// 编程式切页（点击导航栏/分段按钮/切页返回）时清理残留拖拽态，避免下次滑动误触发外层切页
  void resetActiveDrag() {
    handleDragCancel();
  }

  void dispose() {
    handleDragCancel();
    _innerPages.clear();
    _pendingEdgeEntry.clear();
  }
}

/// 将 [TabSwipeCoordinator] 向下注入给各主页与内部横滑容器
class TabSwipeScope extends InheritedWidget {
  const TabSwipeScope({
    super.key,
    required this.coordinator,
    required super.child,
  });

  final TabSwipeCoordinator coordinator;

  static TabSwipeCoordinator? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<TabSwipeScope>()
        ?.coordinator;
  }

  @override
  bool updateShouldNotify(TabSwipeScope oldWidget) =>
      oldWidget.coordinator != coordinator;
}

/// 引用计数记录落在横向列表禁区内的触控/触控板指针 ID，供外层横滑切 Tab / 右滑返回识别器
/// 在 `addAllowedPointer` 与 `addAllowedPointerPanZoom` 阶段直接忽略，彻底杜绝与横向列表的手势冲突。
class _SwipeExclusionRegistry {
  static final Map<int, int> _blockedRefCounts = <int, int>{};

  static void block(int pointer) {
    if (_blockedRefCounts.length > 64) {
      _blockedRefCounts.clear();
    }
    _blockedRefCounts[pointer] = (_blockedRefCounts[pointer] ?? 0) + 1;
  }

  static void unblock(int pointer) {
    final count = _blockedRefCounts[pointer];
    if (count == null) return;
    if (count <= 1) {
      _blockedRefCounts.remove(pointer);
    } else {
      _blockedRefCounts[pointer] = count - 1;
    }
  }

  static bool isBlocked(int pointer) =>
      (_blockedRefCounts[pointer] ?? 0) > 0;
}

/// 带横向列表禁区守卫的水平拖拽识别器：
/// 当手指落点或触控板双指手势位于任意 [HorizontalSwipeExclusion] 内部时，
/// 在 `PointerDownEvent` / `PointerPanZoomStartEvent` 阶段即主动放弃竞争，
/// 不参与手势竞技场（即使切页返回导致列表失去焦点或列表处于边界/骨架态，也绝不抢占列表滑动）。
class GuardedHorizontalDragGestureRecognizer
    extends HorizontalDragGestureRecognizer {
  GuardedHorizontalDragGestureRecognizer({
    super.debugOwner,
    super.supportedDevices,
  });

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_SwipeExclusionRegistry.isBlocked(event.pointer)) {
      return;
    }
    super.addAllowedPointer(event);
  }

  @override
  void addAllowedPointerPanZoom(PointerPanZoomStartEvent event) {
    if (_SwipeExclusionRegistry.isBlocked(event.pointer)) {
      return;
    }
    super.addAllowedPointerPanZoom(event);
  }
}

/// 横向列表滑动守卫：
/// 1. 拦截落在该区域内的触控（`PointerDownEvent`）与桌面触控板（`PointerPanZoomStartEvent`），
///    让外层 [TabSwipeHost] / [ChartDetailPage] / [SwipeBackWrapper] 放弃竞争，彻底解决切页返回后
///    滑动横向列表误触发整页滑动的问题；
/// 2. 当 [allowEdgePageSwitch] 为 `true` 时，若列表在本次手势开始前**已经停在最左侧或最右侧**
///    （且本手势未发生列表内部滚动，避免惯性或中段滚动顺带撞边误切），继续向外侧拖拽超过阈值后
///    自动无缝衔接 [TabSwipeScope] 切换相邻 Tab/页面。
class HorizontalSwipeExclusion extends StatefulWidget {
  const HorizontalSwipeExclusion({
    super.key,
    required this.child,
    this.allowEdgePageSwitch = false,
  });

  final Widget child;
  final bool allowEdgePageSwitch;

  @override
  State<HorizontalSwipeExclusion> createState() =>
      _HorizontalSwipeExclusionState();
}

class _HorizontalSwipeExclusionState extends State<HorizontalSwipeExclusion> {
  static const double _edgeTriggerOverscroll = 14.0;

  final Set<int> _activePointers = <int>{};
  bool _scrolledInnerThisGesture = false;
  bool _handedOffToTab = false;
  double _edgeOverscrollAccum = 0.0;
  double _edgeOverscrollSign = 0.0;

  void _blockPointer(int pointer) {
    if (_activePointers.add(pointer)) {
      _SwipeExclusionRegistry.block(pointer);
    }
  }

  void _releasePointer(int pointer) {
    if (_activePointers.remove(pointer)) {
      _SwipeExclusionRegistry.unblock(pointer);
    }
    if (_activePointers.isEmpty && _handedOffToTab) {
      // 等待同帧内的 ScrollEndNotification 先携带真实 primaryVelocity 结束外层拖拽；
      // 仅在异常中断未触发 ScrollEndNotification 时兜底释放，避免卡死。
      Future<void>.microtask(() {
        if (mounted && _activePointers.isEmpty && _handedOffToTab) {
          _finishEdgeHandoff(DragEndDetails(primaryVelocity: 0));
        }
      });
    }
  }

  void _resetEdgeTracking() {
    _scrolledInnerThisGesture = false;
    _edgeOverscrollAccum = 0.0;
    _edgeOverscrollSign = 0.0;
  }

  void _finishEdgeHandoff(DragEndDetails? endDetails) {
    if (!_handedOffToTab) return;
    _handedOffToTab = false;
    _edgeOverscrollAccum = 0.0;
    _edgeOverscrollSign = 0.0;
    TabSwipeScope.maybeOf(context)?.handleDragEnd(
      endDetails ?? DragEndDetails(primaryVelocity: 0),
    );
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (!widget.allowEdgePageSwitch) return false;
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }

    if (notification is ScrollStartNotification) {
      _finishEdgeHandoff(DragEndDetails(primaryVelocity: 0));
      _resetEdgeTracking();
      return false;
    }

    if (notification is ScrollUpdateNotification) {
      final scrollDelta = notification.scrollDelta ?? 0.0;
      if (scrollDelta.abs() > 0.5) {
        if (_handedOffToTab &&
            _edgeOverscrollSign != 0 &&
            scrollDelta.sign != _edgeOverscrollSign) {
          // 交接途中反向拖回列表内部：立刻释放外层切页，防止双层同时滚动
          _finishEdgeHandoff(DragEndDetails(primaryVelocity: 0));
        }
        _scrolledInnerThisGesture = true;
        _edgeOverscrollAccum = 0.0;
      }
      return false;
    }

    if (notification is OverscrollNotification) {
      final drag = notification.dragDetails;
      if (drag == null) return false; // 忽略松手后的惯性撞边
      if (_scrolledInnerThisGesture) return false; // 本次手势已在滚动列表，撞边只停在边界不误切页
      final metrics = notification.metrics;
      if (metrics.maxScrollExtent <= 0.5) return false; // 不可滚动短列表不抢手势

      final overscroll = notification.overscroll;
      if (overscroll == 0.0) return false;
      final atLeftEdge =
          overscroll < 0 && metrics.pixels <= metrics.minScrollExtent + 0.5;
      final atRightEdge =
          overscroll > 0 && metrics.pixels >= metrics.maxScrollExtent - 0.5;
      if (!atLeftEdge && !atRightEdge) return false;

      final delta = drag.primaryDelta ?? -overscroll;
      final tabCoord = TabSwipeScope.maybeOf(context);
      if (tabCoord == null) return false;

      if (!_handedOffToTab) {
        if (!tabCoord.canDragInDirection(delta)) return false;
        if (_edgeOverscrollSign != 0 && _edgeOverscrollSign != overscroll.sign) {
          _edgeOverscrollAccum = 0.0;
        }
        _edgeOverscrollSign = overscroll.sign;
        _edgeOverscrollAccum += overscroll.abs();
        if (_edgeOverscrollAccum < _edgeTriggerOverscroll) {
          return false;
        }
        tabCoord.handleDragStart(
          DragStartDetails(
            globalPosition: drag.globalPosition,
            localPosition: drag.localPosition,
            sourceTimeStamp: drag.sourceTimeStamp,
          ),
        );
        _handedOffToTab = true;
      }
      tabCoord.handleDragUpdate(drag);
      return false;
    }

    if (notification is ScrollEndNotification) {
      _finishEdgeHandoff(notification.dragDetails);
      _resetEdgeTracking();
      return false;
    }

    return false;
  }

  @override
  void dispose() {
    if (_handedOffToTab) {
      _handedOffToTab = false;
      TabSwipeScope.maybeOf(context)?.handleDragCancel();
    }
    for (final p in _activePointers) {
      _SwipeExclusionRegistry.unblock(p);
    }
    _activePointers.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget content = widget.child;
    if (widget.allowEdgePageSwitch) {
      content = NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: content,
      );
    }
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) => _blockPointer(e.pointer),
      onPointerUp: (e) => _releasePointer(e.pointer),
      onPointerCancel: (e) => _releasePointer(e.pointer),
      onPointerPanZoomStart: (e) => _blockPointer(e.pointer),
      onPointerPanZoomEnd: (e) => _releasePointer(e.pointer),
      child: content,
    );
  }
}

/// 包裹 `HomeShell` 外层 `PageView` 的统一手势宿主
class TabSwipeHost extends StatelessWidget {
  const TabSwipeHost({
    super.key,
    required this.coordinator,
    required this.child,
  });

  final TabSwipeCoordinator coordinator;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dragDevices = ScrollConfiguration.of(context).dragDevices;
    return TabSwipeScope(
      coordinator: coordinator,
      child: RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: <Type, GestureRecognizerFactory>{
          GuardedHorizontalDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                  GuardedHorizontalDragGestureRecognizer>(
            () => GuardedHorizontalDragGestureRecognizer(
              supportedDevices: dragDevices,
            ),
            (GuardedHorizontalDragGestureRecognizer instance) {
              instance
                ..supportedDevices = dragDevices
                ..onStart = coordinator.handleDragStart
                ..onUpdate = coordinator.handleDragUpdate
                ..onEnd = coordinator.handleDragEnd
                ..onCancel = coordinator.handleDragCancel;
            },
          ),
        },
        child: child,
      ),
    );
  }
}

// ============================================================================
// 通用子页右滑返回容器（VideoDetailPage / SearchPage 等）
// ============================================================================

/// 包裹二级页面（详情页、搜索页），支持在非横向列表区域向右滑（向左翻返回上一页）跟手返回。
/// 内部横向滚动芯片/轨道使用 [HorizontalSwipeExclusion] 包裹以避免手势冲突。
class SwipeBackWrapper extends StatefulWidget {
  const SwipeBackWrapper({
    super.key,
    required this.child,
    this.enabled = true,
  });

  final Widget child;
  final bool enabled;

  @override
  State<SwipeBackWrapper> createState() => _SwipeBackWrapperState();
}

class _SwipeBackWrapperState extends State<SwipeBackWrapper> {
  InteractivePopHandle? _handle;

  void _onStart(DragStartDetails details) {
    if (!widget.enabled) return;
    _handle = null;
  }

  void _onUpdate(DragUpdateDetails details) {
    if (!widget.enabled) return;
    final delta = details.primaryDelta ?? 0.0;
    if (delta == 0.0) return;
    if (_handle == null) {
      if (delta <= 0) return;
      _handle = SmoothPageRoute.startInteractivePop(context);
    }
    final width = MediaQuery.sizeOf(context).width;
    _handle?.update(delta, width);
  }

  void _onEnd(DragEndDetails details) {
    final handle = _handle;
    _handle = null;
    if (handle == null) return;
    final width = MediaQuery.sizeOf(context).width;
    handle.end(details.primaryVelocity ?? 0.0, width);
  }

  void _onCancel() {
    final handle = _handle;
    _handle = null;
    handle?.cancel();
  }

  @override
  void dispose() {
    _handle?.disposeSafely();
    _handle = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    final dragDevices = ScrollConfiguration.of(context).dragDevices;
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: <Type, GestureRecognizerFactory>{
        GuardedHorizontalDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<
                GuardedHorizontalDragGestureRecognizer>(
          () => GuardedHorizontalDragGestureRecognizer(
            supportedDevices: dragDevices,
          ),
          (GuardedHorizontalDragGestureRecognizer instance) {
            instance
              ..supportedDevices = dragDevices
              ..onStart = _onStart
              ..onUpdate = _onUpdate
              ..onEnd = _onEnd
              ..onCancel = _onCancel;
          },
        ),
      },
      child: widget.child,
    );
  }
}

// ============================================================================
// 通用 PageView 子页保活 + 独立光栅化边界
// ============================================================================

/// 轻量保活与 `RepaintBoundary` 包装，确保 `PageView` 切换时相邻页作为独立 GPU 纹理平移，
/// 既保留列表滚动位置又消除横滑动画重绘卡顿。
class KeepAlivePage extends StatefulWidget {
  const KeepAlivePage({super.key, required this.child});

  final Widget child;

  @override
  State<KeepAlivePage> createState() => _KeepAlivePageState();
}

class _KeepAlivePageState extends State<KeepAlivePage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return RepaintBoundary(child: widget.child);
  }
}
