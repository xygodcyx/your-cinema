import 'package:material_ui/material_ui.dart';

/// 克制的物理按压 + 桌面端悬浮微缩放反馈（仅用于可点击海报/卡片等明确交互）
class TactilePress extends StatefulWidget {
  const TactilePress({
    super.key,
    required this.child,
    this.onTap,
    this.borderRadius = 8,
    this.pressScale = 0.97,
    this.hoverScale = 1.02,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double borderRadius;
  final double pressScale;
  final double hoverScale;

  @override
  State<TactilePress> createState() => _TactilePressState();
}

class _TactilePressState extends State<TactilePress> {
  bool _pressed = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scale = _pressed
        ? widget.pressScale
        : (_hovered ? widget.hoverScale : 1.0);
    final duration = _pressed
        ? const Duration(milliseconds: 95)
        : const Duration(milliseconds: 160);

    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.onTap != null ? (_) => setState(() => _pressed = true) : null,
        onTapUp: widget.onTap != null ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: widget.onTap != null ? () => setState(() => _pressed = false) : null,
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: scale,
          duration: duration,
          curve: Curves.easeOutCubic,
          child: widget.child,
        ),
      ),
    );
  }
}

/// 平滑展开/收起容器（高度与透明度同步过渡，消除列表显隐突兀跳变）
class SmoothCollapse extends StatelessWidget {
  const SmoothCollapse({
    super.key,
    required this.expanded,
    required this.child,
    this.duration = const Duration(milliseconds: 210),
  });

  final bool expanded;
  final Widget child;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: AnimatedSize(
        duration: duration,
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: expanded
            ? AnimatedOpacity(
                opacity: 1,
                duration: duration,
                curve: Curves.easeOut,
                child: child,
              )
            : const SizedBox(width: double.infinity, height: 0),
      ),
    );
  }
}
