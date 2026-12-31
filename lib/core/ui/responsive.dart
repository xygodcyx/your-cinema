import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// 响应式断点与桌面端（macOS / Windows / 平板）布局参数
class AppBreakpoints {
  static const double desktopWidth = 840;
  static const double wideDesktopWidth = 1120;
  static const double playerSplitWidth = 920;

  static bool isDesktop(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= desktopWidth;

  static bool isWideDesktop(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= wideDesktopWidth;

  static int posterGridColumns(double width) {
    if (width < 520) return 3;
    return (width / 146).floor().clamp(4, 8);
  }
}

/// 桌面端支持鼠标拖拽横向滚动（海报轨、分类条、PageView）
class DesktopScrollBehavior extends MaterialScrollBehavior {
  const DesktopScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
        PointerDeviceKind.unknown,
      };
}

/// 在桌面宽屏下约束内容最大宽度并居中，移动端保持全宽
class ResponsiveCenter extends StatelessWidget {
  const ResponsiveCenter({
    super.key,
    required this.child,
    this.maxWidth = 1080,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}
