import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/ui/responsive.dart';
import '../../services/app_update_service.dart';
import '../widgets/swipe_navigation.dart';
import 'discover_page.dart';
import 'library_page.dart';
import 'search_page.dart';
import 'sources_page.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  static final ValueNotifier<({int tab, LibrarySection? section, int seq})?>
      navSignal = ValueNotifier(null);

  /// 从任意页面或全局提示条跳转到「片库」指定分类（如 下载 / 追片 / 已存）
  static void jumpToLibrary(LibrarySection section) {
    navSignal.value = (
      tab: 1,
      section: section,
      seq: (navSignal.value?.seq ?? 0) + 1,
    );
    navigatorKey.currentState?.popUntil((route) => route.isFirst);
  }

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with RouteAware {
  int _index = 0;
  LibrarySection? _requestedLibrarySection;
  int _librarySelectionSeq = 0;
  late final PageController _shellPageController;
  late final TabSwipeCoordinator _swipeCoordinator;
  ModalRoute<void>? _subscribedRoute;

  @override
  void initState() {
    super.initState();
    _shellPageController = PageController(initialPage: _index);
    _swipeCoordinator = TabSwipeCoordinator(
      outerController: _shellPageController,
      outerPageCount: 3,
    );
    HomeShell.navSignal.addListener(_onNavSignal);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && route != _subscribedRoute) {
      if (_subscribedRoute != null) {
        appRouteObserver.unsubscribe(this);
      }
      appRouteObserver.subscribe(this, route);
      _subscribedRoute = route;
    }
    // 屏幕旋转/页面返回后确保 PageController 与底部导航选中页严格一致
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncShellPageToIndex();
    });
  }

  @override
  void didPopNext() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncShellPageToIndex();
    });
  }

  void _syncShellPageToIndex() {
    if (!mounted || !_shellPageController.hasClients) return;
    final target = _index.clamp(0, 2);
    final current = _shellPageController.page;
    if (current == null) return;
    if ((current - target).abs() > 0.001) {
      _swipeCoordinator.resetActiveDrag();
      _shellPageController.jumpToPage(target);
    }
  }

  void _selectShellTab(int idx) {
    _swipeCoordinator.resetActiveDrag();
    _swipeCoordinator.clearPendingEdgeEntry(idx);
    if (_index != idx) {
      setState(() => _index = idx);
    }
    if (_shellPageController.hasClients) {
      _shellPageController.jumpToPage(idx);
    }
  }

  void _onNavSignal() {
    final sig = HomeShell.navSignal.value;
    if (sig == null || !mounted) return;
    _swipeCoordinator.resetActiveDrag();
    _swipeCoordinator.clearPendingEdgeEntry(sig.tab);
    setState(() {
      _index = sig.tab;
      if (sig.section != null) {
        _requestedLibrarySection = sig.section;
        _librarySelectionSeq = sig.seq;
      }
    });
    if (_shellPageController.hasClients) {
      _shellPageController.jumpToPage(sig.tab);
    }
  }

  @override
  void dispose() {
    appRouteObserver.unsubscribe(this);
    HomeShell.navSignal.removeListener(_onNavSignal);
    _swipeCoordinator.dispose();
    _shellPageController.dispose();
    super.dispose();
  }

  void _openSearch() {
    Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (_) => const SearchPage(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasAppUpdate =
        context.watch<AppUpdateService?>()?.hasAnyUpdate ?? false;
    final width = MediaQuery.sizeOf(context).width;
    final isDesktop = width >= AppBreakpoints.desktopWidth;
    final extendedRail = width >= AppBreakpoints.wideDesktopWidth;

    final bodyPager = TabSwipeHost(
      coordinator: _swipeCoordinator,
      child: PageView(
        controller: _shellPageController,
        physics: const NeverScrollableScrollPhysics(
          parent: ClampingScrollPhysics(),
        ),
        onPageChanged: (idx) {
          if (_index != idx) {
            setState(() => _index = idx);
          }
        },
        children: [
          RepaintBoundary(
            child: DiscoverPage(
              isActive: _index == 0,
              onJumpSearch: _openSearch,
            ),
          ),
          RepaintBoundary(
            child: LibraryPage(
              isActive: _index == 1,
              onJumpSearch: _openSearch,
              requestedSection: _requestedLibrarySection,
              selectionSeq: _librarySelectionSeq,
            ),
          ),
          RepaintBoundary(
            child: SourcesPage(isActive: _index == 2),
          ),
        ],
      ),
    );

    if (isDesktop) {
      return Scaffold(
        body: Row(
          children: [
            _DesktopSidebar(
              selectedIndex: _index,
              extended: extendedRail,
              hasAppUpdate: hasAppUpdate,
              onSelect: _selectShellTab,
              onSearch: _openSearch,
            ),
            VerticalDivider(
              width: 1,
              thickness: 1,
              color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
            ),
            Expanded(child: bodyPager),
          ],
        ),
      );
    }

    return Scaffold(
      body: bodyPager,
      bottomNavigationBar: RepaintBoundary(
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
            child: Container(
              height: 54,
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF1D1D1F) : Colors.white,
                borderRadius: BorderRadius.circular(28),
                border: Border.all(
                  color: cs.outlineVariant.withValues(
                    alpha: isDark ? 0.35 : 0.6,
                  ),
                  width: 0.8,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.06),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
              child: Row(
                children: [
                  _NavPillItem(
                    icon: Icons.explore_outlined,
                    activeIcon: Icons.explore_rounded,
                    label: '发现',
                    selected: _index == 0,
                    onTap: () => _selectShellTab(0),
                  ),
                  _NavPillItem(
                    icon: Icons.video_library_outlined,
                    activeIcon: Icons.video_library_rounded,
                    label: '片库',
                    selected: _index == 1,
                    onTap: () => _selectShellTab(1),
                  ),
                  _NavPillItem(
                    icon: Icons.tune_outlined,
                    activeIcon: Icons.tune_rounded,
                    label: '源站',
                    selected: _index == 2,
                    showDot: hasAppUpdate,
                    onTap: () => _selectShellTab(2),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopSidebar extends StatelessWidget {
  const _DesktopSidebar({
    required this.selectedIndex,
    required this.extended,
    required this.hasAppUpdate,
    required this.onSelect,
    required this.onSearch,
  });

  final int selectedIndex;
  final bool extended;
  final bool hasAppUpdate;
  final ValueChanged<int> onSelect;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      width: extended ? 176 : 72,
      color: isDark ? const Color(0xFF171719) : cs.surfaceContainerLowest,
      padding: EdgeInsets.fromLTRB(
        extended ? 12 : 10,
        14,
        extended ? 12 : 10,
        14,
      ),
      child: Column(
        crossAxisAlignment:
            extended ? CrossAxisAlignment.stretch : CrossAxisAlignment.center,
        children: [
          Row(
            mainAxisAlignment:
                extended ? MainAxisAlignment.start : MainAxisAlignment.center,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.asset(
                  'assets/icon/app_icon_rounded.png',
                  width: 28,
                  height: 28,
                ),
              ),
              if (extended) ...[
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    'Your Cinema',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tt.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 16),
          _SidebarNavTile(
            icon: Icons.explore_outlined,
            activeIcon: Icons.explore_rounded,
            label: '发现',
            selected: selectedIndex == 0,
            extended: extended,
            onTap: () => onSelect(0),
          ),
          const SizedBox(height: 4),
          _SidebarNavTile(
            icon: Icons.video_library_outlined,
            activeIcon: Icons.video_library_rounded,
            label: '片库',
            selected: selectedIndex == 1,
            extended: extended,
            onTap: () => onSelect(1),
          ),
          const SizedBox(height: 4),
          _SidebarNavTile(
            icon: Icons.tune_outlined,
            activeIcon: Icons.tune_rounded,
            label: '源站',
            selected: selectedIndex == 2,
            extended: extended,
            showDot: hasAppUpdate,
            onTap: () => onSelect(2),
          ),
          const Spacer(),
          _SidebarNavTile(
            icon: Icons.search_rounded,
            activeIcon: Icons.search_rounded,
            label: '搜索',
            selected: false,
            extended: extended,
            onTap: onSearch,
          ),
        ],
      ),
    );
  }
}

class _SidebarNavTile extends StatelessWidget {
  const _SidebarNavTile({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.selected,
    required this.extended,
    this.showDot = false,
    required this.onTap,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool selected;
  final bool extended;
  final bool showDot;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final iconWidget = Stack(
      clipBehavior: Clip.none,
      children: [
        Icon(
          selected ? activeIcon : icon,
          size: 20,
          color: selected ? cs.primary : cs.onSurfaceVariant,
        ),
        if (showDot)
          Positioned(
            right: -3,
            top: -2,
            child: Container(
              width: 6.5,
              height: 6.5,
              decoration: BoxDecoration(
                color: cs.primary,
                shape: BoxShape.circle,
              ),
            ),
          ),
      ],
    );

    return Tooltip(
      message: extended ? '' : label,
      child: Material(
        color: selected
            ? cs.primary.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: SizedBox(
            height: 40,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: extended ? 12 : 0),
              child: Row(
                mainAxisAlignment: extended
                    ? MainAxisAlignment.start
                    : MainAxisAlignment.center,
                children: [
                  iconWidget,
                  if (extended) ...[
                    const SizedBox(width: 10),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                        color: selected ? cs.primary : cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavPillItem extends StatelessWidget {
  const _NavPillItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.selected,
    this.showDot = false,
    required this.onTap,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool selected;
  final bool showDot;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final iconColor = selected ? cs.primary : cs.onSurfaceVariant;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedScale(
          scale: selected ? 1.0 : 0.94,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            height: double.infinity,
            decoration: BoxDecoration(
              color: selected
                  ? cs.primary.withValues(alpha: 0.12)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(22),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 190),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeIn,
                      transitionBuilder: (child, animation) {
                        final scale = Tween<double>(
                          begin: 0.72,
                          end: 1.0,
                        ).animate(
                          CurvedAnimation(
                            parent: animation,
                            curve: Curves.easeOutCubic,
                          ),
                        );
                        return FadeTransition(
                          opacity: animation,
                          child: ScaleTransition(scale: scale, child: child),
                        );
                      },
                      child: Icon(
                        selected ? activeIcon : icon,
                        key: ValueKey('${selected ? 'active' : 'idle'}_$label'),
                        size: 20,
                        color: iconColor,
                      ),
                    ),
                    if (showDot)
                      Positioned(
                        right: -3,
                        top: -2,
                        child: Container(
                          width: 6.5,
                          height: 6.5,
                          decoration: BoxDecoration(
                            color: cs.primary,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 6),
                AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? cs.primary : cs.onSurfaceVariant,
                  ),
                  child: Text(label),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
