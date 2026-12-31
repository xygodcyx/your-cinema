import 'package:material_ui/material_ui.dart';

/// 克制的 Material 3 骨架屏动画容器（柔和明暗呼吸，无刺眼反光扫光条）
class SkeletonScope extends StatefulWidget {
  const SkeletonScope({super.key, required this.child});

  final Widget child;

  @override
  State<SkeletonScope> createState() => _SkeletonScopeState();
}

class _SkeletonScopeState extends State<SkeletonScope>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _anim;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
    _anim = CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _anim,
      builder: (_, child) => _SkeletonPulseInherited(
        t: _anim.value,
        child: child!,
      ),
      child: widget.child,
    );
  }
}

class _SkeletonPulseInherited extends InheritedWidget {
  const _SkeletonPulseInherited({required this.t, required super.child});

  final double t;

  static double of(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<_SkeletonPulseInherited>()
            ?.t ??
        0.5;
  }

  @override
  bool updateShouldNotify(_SkeletonPulseInherited oldWidget) =>
      oldWidget.t != t;
}

class SkeletonBox extends StatelessWidget {
  const SkeletonBox({
    super.key,
    this.width,
    required this.height,
    this.borderRadius = 6,
    this.circle = false,
  });

  final double? width;
  final double height;
  final double borderRadius;
  final bool circle;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = _SkeletonPulseInherited.of(context);
    final color = Color.lerp(
      cs.surfaceContainerHigh,
      cs.surfaceContainerHighest,
      t,
    )!;

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color,
        shape: circle ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: circle ? null : BorderRadius.circular(borderRadius),
      ),
    );
  }
}

/// 胶囊标签骨架（用于「最近搜索」或筛选标签）
class SkeletonChipWrap extends StatelessWidget {
  const SkeletonChipWrap({
    super.key,
    this.widths = const [72, 54, 96, 64, 82],
    this.height = 28,
    this.borderRadius = 14,
  });

  final List<double> widths;
  final double height;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    return SkeletonScope(
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final w in widths)
            SkeletonBox(width: w, height: height, borderRadius: borderRadius),
        ],
      ),
    );
  }
}

/// 双列词条骨架（用于「猜你想看」）
class SkeletonTwoColumnList extends StatelessWidget {
  const SkeletonTwoColumnList({
    super.key,
    this.itemCount = 6,
    this.itemExtent = 34,
  });

  final int itemCount;
  final double itemExtent;

  @override
  Widget build(BuildContext context) {
    return SkeletonScope(
      child: GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          mainAxisExtent: itemExtent,
          crossAxisSpacing: 10,
        ),
        itemCount: itemCount,
        itemBuilder: (_, idx) {
          final w = 74.0 + ((idx * 23) % 44);
          return Row(
            children: [
              const SkeletonBox(width: 6, height: 6, circle: true),
              const SizedBox(width: 8),
              SkeletonBox(width: w, height: 13, borderRadius: 5),
            ],
          );
        },
      ),
    );
  }
}

/// 实时热搜双列排行卡片骨架
class SkeletonHotSearchCard extends StatelessWidget {
  const SkeletonHotSearchCard({super.key, this.itemCount = 12});

  final int itemCount;

  @override
  Widget build(BuildContext context) {
    return SkeletonScope(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisExtent: 36,
              crossAxisSpacing: 10,
            ),
            itemCount: itemCount,
            itemBuilder: (_, idx) {
              final w = 68.0 + ((idx * 19) % 52);
              return Row(
                children: [
                  const SkeletonBox(width: 16, height: 13, borderRadius: 4),
                  const SizedBox(width: 8),
                  SkeletonBox(width: w, height: 13, borderRadius: 5),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 横向影片信息卡片列表骨架（与 VideoMetaCard 尺寸一致）
class SkeletonVideoCardList extends StatelessWidget {
  const SkeletonVideoCardList({
    super.key,
    this.count = 5,
    this.padding = const EdgeInsets.fromLTRB(12, 6, 12, 20),
    this.shrinkWrap = false,
  });

  final int count;
  final EdgeInsetsGeometry padding;
  final bool shrinkWrap;

  @override
  Widget build(BuildContext context) {
    return SkeletonScope(
      child: ListView.separated(
        shrinkWrap: shrinkWrap,
        physics: shrinkWrap
            ? const NeverScrollableScrollPhysics()
            : const AlwaysScrollableScrollPhysics(),
        padding: padding,
        itemCount: count,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, idx) => Card(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SkeletonBox(width: 68, height: 96, borderRadius: 7),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 2),
                      SkeletonBox(
                        width: 110.0 + ((idx * 31) % 60),
                        height: 15,
                        borderRadius: 5,
                      ),
                      const SizedBox(height: 8),
                      const SkeletonBox(
                        width: 165,
                        height: 11,
                        borderRadius: 4,
                      ),
                      const SizedBox(height: 7),
                      const SkeletonBox(
                        width: 120,
                        height: 11,
                        borderRadius: 4,
                      ),
                      const SizedBox(height: 7),
                      const SkeletonBox(
                        width: 185,
                        height: 11,
                        borderRadius: 4,
                      ),
                      const SizedBox(height: 10),
                      const Row(
                        children: [
                          SkeletonBox(width: 64, height: 18, borderRadius: 5),
                          SizedBox(width: 6),
                          SkeletonBox(width: 56, height: 18, borderRadius: 5),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 三列海报网格骨架（用于发现页片单网格）
class SkeletonPosterGrid extends StatelessWidget {
  const SkeletonPosterGrid({
    super.key,
    this.count = 9,
    this.padding = const EdgeInsets.fromLTRB(12, 8, 12, 20),
  });

  final int count;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return SkeletonScope(
      child: GridView.builder(
        padding: padding,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 10,
          crossAxisSpacing: 8,
          childAspectRatio: 0.56,
        ),
        itemCount: count,
        itemBuilder: (_, _) => const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: SkeletonBox(
                width: double.infinity,
                height: double.infinity,
                borderRadius: 8,
              ),
            ),
            SizedBox(height: 6),
            SkeletonBox(width: 76, height: 12, borderRadius: 4),
            SizedBox(height: 4),
            SkeletonBox(width: 48, height: 10, borderRadius: 4),
          ],
        ),
      ),
    );
  }
}

/// 发现页单行横向海报轨道骨架（与 176px 轨道高度精确对齐）
class SkeletonPosterRow extends StatelessWidget {
  const SkeletonPosterRow({super.key, this.itemCount = 4});

  final int itemCount;

  @override
  Widget build(BuildContext context) {
    return SkeletonScope(
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: itemCount,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, _) => const SizedBox(
          width: 96,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SkeletonBox(width: 96, height: 136, borderRadius: 7),
              SizedBox(height: 6),
              SkeletonBox(width: 78, height: 11, borderRadius: 4),
              SizedBox(height: 4),
              SkeletonBox(width: 44, height: 9, borderRadius: 4),
            ],
          ),
        ),
      ),
    );
  }
}

/// 发现页横向榜单轨道骨架
class SkeletonDiscoverRails extends StatelessWidget {
  const SkeletonDiscoverRails({super.key, this.railCount = 3});

  final int railCount;

  @override
  Widget build(BuildContext context) {
    return SkeletonScope(
      child: ListView.builder(
        padding: const EdgeInsets.only(top: 6, bottom: 20),
        itemCount: railCount,
        itemBuilder: (_, _) => Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(14, 0, 14, 10),
                child: Row(
                  children: [
                    SkeletonBox(width: 96, height: 16, borderRadius: 5),
                    Spacer(),
                    SkeletonBox(width: 36, height: 13, borderRadius: 4),
                  ],
                ),
              ),
              SizedBox(
                height: 194,
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  scrollDirection: Axis.horizontal,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: 4,
                  separatorBuilder: (_, _) => const SizedBox(width: 10),
                  itemBuilder: (_, _) => const SizedBox(
                    width: 104,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SkeletonBox(width: 104, height: 146, borderRadius: 8),
                        SizedBox(height: 7),
                        SkeletonBox(width: 82, height: 12, borderRadius: 4),
                        SizedBox(height: 4),
                        SkeletonBox(width: 54, height: 10, borderRadius: 4),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 热门短评卡片骨架
class SkeletonReviewList extends StatelessWidget {
  const SkeletonReviewList({super.key, this.count = 3});

  final int count;

  @override
  Widget build(BuildContext context) {
    return SkeletonScope(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Align(
            alignment: Alignment.centerLeft,
            child: SkeletonBox(width: 78, height: 15, borderRadius: 5),
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Column(
                children: [
                  for (var i = 0; i < count; i++) ...[
                    if (i > 0) const Divider(height: 18),
                    const Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            SkeletonBox(width: 24, height: 24, circle: true),
                            SizedBox(width: 8),
                            SkeletonBox(width: 72, height: 12, borderRadius: 4),
                            Spacer(),
                            SkeletonBox(width: 56, height: 10, borderRadius: 4),
                          ],
                        ),
                        SizedBox(height: 8),
                        SkeletonBox(
                          width: double.infinity,
                          height: 12,
                          borderRadius: 4,
                        ),
                        SizedBox(height: 5),
                        SkeletonBox(width: 210, height: 12, borderRadius: 4),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 详情页找片时的来源与选集骨架
class SkeletonSourcesAndEpisodes extends StatelessWidget {
  const SkeletonSourcesAndEpisodes({super.key});

  @override
  Widget build(BuildContext context) {
    return SkeletonScope(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 18),
          const SkeletonBox(width: 72, height: 15, borderRadius: 5),
          const SizedBox(height: 10),
          const Row(
            children: [
              SkeletonBox(width: 86, height: 32, borderRadius: 8),
              SizedBox(width: 8),
              SkeletonBox(width: 78, height: 32, borderRadius: 8),
              SizedBox(width: 8),
              SkeletonBox(width: 92, height: 32, borderRadius: 8),
            ],
          ),
          const SizedBox(height: 16),
          const SkeletonBox(width: 64, height: 15, borderRadius: 5),
          const SizedBox(height: 10),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: 8,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 4,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              mainAxisExtent: 38,
            ),
            itemBuilder: (_, _) => const SkeletonBox(
              width: double.infinity,
              height: 38,
              borderRadius: 8,
            ),
          ),
        ],
      ),
    );
  }
}
