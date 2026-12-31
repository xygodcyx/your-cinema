import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show Drag, DragEndDetails, DragStartDetails, DragUpdateDetails;
import 'package:material_ui/material_ui.dart';

import '../../data/models/video_models.dart';

/// 通用选集区块：
/// - 支持正序 / 倒序切换；
/// - 支持网格 / 列表视图切换；
/// - 列表模式下自动展示当前集的真实分集名（若源站或公开剧集元数据包含）。
class EpisodePickerSection extends StatefulWidget {
  const EpisodePickerSection({
    super.key,
    required this.episodes,
    required this.onSelectEpisode,
    this.activeIndex,
    this.activeTitle,
    this.episodeNames = const {},
    this.trailing,
    this.initialDescending = false,
    this.onDescendingChanged,
  });

  final List<EpisodeItem> episodes;
  final void Function(int originalIndex) onSelectEpisode;
  final int? activeIndex;
  final String? activeTitle;
  final Map<int, String> episodeNames; // 1-based 集数 -> 分集名
  final Widget? trailing;
  final bool initialDescending;
  final ValueChanged<bool>? onDescendingChanged;

  /// 解析单个集数项的标签与分集副标题（若存在）
  static ({String label, String subtitle}) parseEpisodeLabelAndName(
    EpisodeItem ep,
    int originalIndex,
    Map<int, String> episodeNames,
  ) {
    final raw = ep.title.trim();
    // 1. 先检查源站本身是否已包含“第01集 副标题”格式
    final inlineMatch =
        RegExp(r'^(第\s*\d+\s*[集话期話])\s*[-:：\s]+(.+)$').firstMatch(raw);
    if (inlineMatch != null) {
      final label = inlineMatch.group(1)!.replaceAll(RegExp(r'\s+'), '');
      final sub = inlineMatch.group(2)!.trim();
      if (sub.isNotEmpty) return (label: label, subtitle: sub);
    }

    // 2. 用集数编号匹配外部公开分集标题
    final numMatch = RegExp(r'(\d+)').firstMatch(raw);
    final epNum = numMatch != null
        ? (int.tryParse(numMatch.group(1)!) ?? (originalIndex + 1))
        : (originalIndex + 1);
    final extraName = (episodeNames[epNum] ?? '').trim();
    if (extraName.isNotEmpty && extraName != raw) {
      return (label: raw, subtitle: extraName);
    }
    return (label: raw, subtitle: '');
  }

  /// 计算展示顺序索引（正序 `[0..n-1]` 或倒序 `[n-1..0]`）
  static List<int> orderedIndices(int count, {required bool descending}) {
    if (count <= 0) return const [];
    if (!descending) return List<int>.generate(count, (i) => i);
    return List<int>.generate(count, (i) => count - 1 - i);
  }

  @override
  State<EpisodePickerSection> createState() => _EpisodePickerSectionState();
}

class _EpisodePickerSectionState extends State<EpisodePickerSection> {
  static const double _gridItemExtent = 38;
  static const double _gridMainSpacing = 8;
  static const double _listItemExtent = 46;
  static const double _listItemGap = 6;

  late bool _descending;
  bool _listMode = false;
  late final _ChainedScrollController _gridController;
  late final _ChainedScrollController _listController;

  @override
  void initState() {
    super.initState();
    _descending = widget.initialDescending;
    _gridController = _ChainedScrollController(
      parentPositionGetter: _resolveParentPosition,
    );
    _listController = _ChainedScrollController(
      parentPositionGetter: _resolveParentPosition,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollToActive(descending: _descending);
    });
  }

  @override
  void didUpdateWidget(covariant EpisodePickerSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialDescending != widget.initialDescending &&
        widget.initialDescending != _descending) {
      _descending = widget.initialDescending;
    }
  }

  ScrollPosition? _resolveParentPosition() {
    if (!mounted) return null;
    return Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
  }

  @override
  void dispose() {
    _gridController.dispose();
    _listController.dispose();
    super.dispose();
  }

  int _gridColumns() {
    final maxLen = widget.episodes.fold<int>(
      0,
      (prev, e) => e.title.length > prev ? e.title.length : prev,
    );
    return maxLen > 6 ? 3 : 4;
  }

  bool _isActive(int origIdx, EpisodeItem ep) {
    if (widget.activeTitle != null &&
        widget.activeTitle!.isNotEmpty &&
        ep.title.trim() == widget.activeTitle!.trim()) {
      return true;
    }
    return widget.activeIndex != null && widget.activeIndex == origIdx;
  }

  int? _activeOriginalIndex() {
    final eps = widget.episodes;
    if (eps.isEmpty) return null;
    if (widget.activeTitle != null && widget.activeTitle!.isNotEmpty) {
      final matched = eps.indexWhere(
        (e) => e.title.trim() == widget.activeTitle!.trim(),
      );
      if (matched >= 0) return matched;
    }
    final idx = widget.activeIndex;
    if (idx != null && idx >= 0 && idx < eps.length) return idx;
    return null;
  }

  void _toggleDescending() {
    final next = !_descending;
    setState(() => _descending = next);
    widget.onDescendingChanged?.call(next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollToActive(descending: next);
    });
  }

  void _toggleListMode() {
    setState(() => _listMode = !_listMode);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollToActive(descending: _descending);
    });
  }

  void _scrollToActive({required bool descending}) {
    final eps = widget.episodes;
    if (eps.isEmpty) return;
    final activeOrig = _activeOriginalIndex();
    if (activeOrig == null) return;
    final bounded = _listMode ? eps.length > 7 : eps.length > 24;
    if (!bounded) return;

    final indices = EpisodePickerSection.orderedIndices(
      eps.length,
      descending: descending,
    );
    final displayIdx = indices.indexOf(activeOrig);
    if (displayIdx < 0) return;

    final controller = _listMode ? _listController : _gridController;
    if (!controller.hasClients) return;
    final position = controller.position;
    if (!position.hasPixels ||
        !position.hasContentDimensions ||
        position.maxScrollExtent <= 0) {
      return;
    }

    final double itemOffset;
    final double viewportSpan;
    if (_listMode) {
      final rowStride = _listItemExtent + _listItemGap;
      itemOffset = displayIdx * rowStride;
      viewportSpan = _listItemExtent;
    } else {
      final cols = _gridColumns();
      final rowStride = _gridItemExtent + _gridMainSpacing;
      itemOffset = (displayIdx ~/ cols) * rowStride;
      viewportSpan = _gridItemExtent;
    }

    final viewport = position.viewportDimension;
    final centered = itemOffset - (viewport - viewportSpan) / 2;
    final target = centered.clamp(0.0, position.maxScrollExtent);
    if ((position.pixels - target).abs() < 0.5) return;
    controller.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final eps = widget.episodes;
    if (eps.isEmpty) return const SizedBox.shrink();

    final indices = EpisodePickerSection.orderedIndices(
      eps.length,
      descending: _descending,
    );

    final Widget content = _listMode
        ? _buildList(eps, indices, cs, tt)
        : _buildGrid(eps, indices, cs, tt);

    final needsScrollCap = _listMode ? eps.length > 7 : eps.length > 24;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              '选集 (${eps.length})',
              style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            if (eps.length > 1) ...[
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: _toggleDescending,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.swap_vert_rounded,
                        size: 16,
                        color: cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        _descending ? '倒序' : '正序',
                        style: tt.labelSmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: _listMode ? '网格视图' : '列表视图',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                onPressed: _toggleListMode,
                icon: Icon(
                  _listMode
                      ? Icons.grid_view_rounded
                      : Icons.view_list_rounded,
                  size: 18,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
            if (widget.trailing != null) ...[
              const SizedBox(width: 2),
              widget.trailing!,
            ],
          ],
        ),
        const SizedBox(height: 8),
        if (needsScrollCap)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: content,
          )
        else
          content,
      ],
    );
  }

  Widget _buildGrid(
    List<EpisodeItem> eps,
    List<int> indices,
    ColorScheme cs,
    TextTheme tt,
  ) {
    final cols = _gridColumns();
    final bounded = eps.length > 24;

    return GridView.builder(
      key: const ValueKey('episode_picker_grid'),
      controller: bounded ? _gridController : null,
      primary: false,
      shrinkWrap: !bounded,
      physics: bounded
          ? const ClampingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            )
          : const NeverScrollableScrollPhysics(),
      itemCount: indices.length,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: cols,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        mainAxisExtent: 38,
      ),
      itemBuilder: (_, idx) {
        final origIdx = indices[idx];
        final ep = eps[origIdx];
        final active = _isActive(origIdx, ep);
        return Material(
          color: active ? cs.primaryContainer : cs.surfaceContainerLowest,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(
              color: active
                  ? cs.primary.withValues(alpha: 0.5)
                  : cs.outlineVariant.withValues(alpha: 0.8),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => widget.onSelectEpisode(origIdx),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  ep.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tt.labelMedium?.copyWith(
                    color: active ? cs.onPrimaryContainer : cs.onSurface,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildList(
    List<EpisodeItem> eps,
    List<int> indices,
    ColorScheme cs,
    TextTheme tt,
  ) {
    final bounded = eps.length > 7;

    return ListView.builder(
      key: const ValueKey('episode_picker_list'),
      controller: bounded ? _listController : null,
      primary: false,
      shrinkWrap: !bounded,
      physics: bounded
          ? const ClampingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            )
          : const NeverScrollableScrollPhysics(),
      itemExtent: bounded ? _listItemExtent : null,
      itemCount: indices.length,
      itemBuilder: (_, idx) {
        final origIdx = indices[idx];
        final ep = eps[origIdx];
        final active = _isActive(origIdx, ep);
        final parsed = EpisodePickerSection.parseEpisodeLabelAndName(
          ep,
          origIdx,
          widget.episodeNames,
        );

        return Padding(
          padding: const EdgeInsets.only(bottom: _listItemGap),
          child: Material(
            color: active ? cs.primaryContainer : cs.surfaceContainerLowest,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(
                color: active
                    ? cs.primary.withValues(alpha: 0.5)
                    : cs.outlineVariant.withValues(alpha: 0.75),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => widget.onSelectEpisode(origIdx),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Text(
                      parsed.label,
                      style: tt.labelMedium?.copyWith(
                        color: active ? cs.onPrimaryContainer : cs.onSurface,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (parsed.subtitle.isNotEmpty) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          parsed.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.bodySmall?.copyWith(
                            color: active
                                ? cs.onPrimaryContainer
                                : cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ] else
                      const Spacer(),
                    if (active)
                      Icon(
                        Icons.play_arrow_rounded,
                        size: 18,
                        color: cs.primary,
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

enum _HandoffEdge { top, bottom }

/// 支持边界联动父级页面的滚动控制器：
/// 单次手势/滚动事件内只滚动集数列表，到达底部或顶部立即停住，不传递惯性；
/// 仅当手势开始时列表已位于对应边界，用户再次滑动才继续滚动外层页面。
class _ChainedScrollController extends ScrollController {
  _ChainedScrollController({required this.parentPositionGetter});

  final ScrollPosition? Function() parentPositionGetter;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return _ChainedScrollPosition(
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
      parentPositionGetter: parentPositionGetter,
    );
  }
}

class _ChainedScrollPosition extends ScrollPositionWithSingleContext {
  _ChainedScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
    required this.parentPositionGetter,
  });

  final ScrollPosition? Function() parentPositionGetter;
  ScrollHoldController? _parentHold;

  ScrollPosition? scrollableParentPosition() {
    final parent = parentPositionGetter();
    if (parent == null ||
        identical(parent, this) ||
        !parent.hasPixels ||
        !parent.hasContentDimensions) {
      return null;
    }
    if (parent.maxScrollExtent <= parent.minScrollExtent) {
      return null;
    }
    return parent;
  }

  void releaseParentHold() {
    final hold = _parentHold;
    _parentHold = null;
    hold?.cancel();
  }

  @override
  ScrollHoldController hold(VoidCallback holdCancelCallback) {
    final innerHold = super.hold(holdCancelCallback);
    releaseParentHold();
    final parent = scrollableParentPosition();
    if (parent != null && parent.activity?.isScrolling == true) {
      _parentHold = parent.hold(() {
        _parentHold = null;
      });
    }
    return _ChainedHoldController(innerHold, releaseParentHold);
  }

  @override
  Drag drag(DragStartDetails details, VoidCallback dragCancelCallback) {
    final innerDrag = super.drag(details, dragCancelCallback);
    return _ChainedDrag(this, innerDrag);
  }

  @override
  void pointerScroll(double delta) {
    if (delta == 0.0 || !hasPixels || !hasContentDimensions) {
      super.pointerScroll(delta);
      return;
    }
    // 仅在本次滚动开始前已处于对应边界时才继续滚动父页面；
    // 本次已把集数列表滚到边界时直接停住，剩余的滚动量不再穿透到页面。
    final atEdge = delta > 0
        ? pixels >= maxScrollExtent - 0.5
        : pixels <= minScrollExtent + 0.5;
    if (atEdge) {
      final parent = scrollableParentPosition();
      if (parent != null) {
        parent.pointerScroll(delta);
        return;
      }
    }
    super.pointerScroll(delta);
  }

  @override
  void dispose() {
    releaseParentHold();
    super.dispose();
  }
}

class _ChainedHoldController implements ScrollHoldController {
  _ChainedHoldController(this._innerHold, this._onCancel);

  final ScrollHoldController _innerHold;
  final VoidCallback _onCancel;

  @override
  void cancel() {
    _onCancel();
    _innerHold.cancel();
  }
}

class _ChainedDrag implements Drag {
  _ChainedDrag(this._innerPosition, this._innerDrag);

  final _ChainedScrollPosition _innerPosition;
  final Drag _innerDrag;
  ScrollPosition? _parent;
  Drag? _parentDrag;
  _HandoffEdge? _handoffEdge;
  double? _parentScrollOrigin;
  bool _gestureDecided = false;

  static const double _eps = 1e-6;

  DragUpdateDetails _syntheticUpdate(
    DragUpdateDetails source,
    double primaryDelta,
  ) {
    // 省略 sourceTimeStamp，避免跨容器接力瞬间再次触发 iOS 起滑死区阈值
    return DragUpdateDetails(
      delta: Offset(0, primaryDelta),
      primaryDelta: primaryDelta,
      globalPosition: source.globalPosition,
      localPosition: source.localPosition,
    );
  }

  void _releaseParentDrag() {
    final drag = _parentDrag;
    _parentDrag = null;
    _parent = null;
    _handoffEdge = null;
    _parentScrollOrigin = null;
    drag?.cancel();
  }

  void _handoffToParent(
    ScrollPosition parent,
    _HandoffEdge edge,
    DragUpdateDetails source,
    double overflowDy,
  ) {
    _parent = parent;
    _handoffEdge = edge;
    _parentScrollOrigin = parent.pixels;
    _parentDrag = parent.drag(
      DragStartDetails(
        globalPosition: source.globalPosition,
        localPosition: source.localPosition,
      ),
      () {
        _parentDrag = null;
        _parent = null;
        _handoffEdge = null;
        _parentScrollOrigin = null;
      },
    );
    _parentDrag!.update(_syntheticUpdate(source, overflowDy));
  }

  @override
  void update(DragUpdateDetails details) {
    final dy = details.primaryDelta ?? 0.0;
    if (dy == 0.0) return;
    _applyDragUpdate(details, dy);
  }

  void _applyDragUpdate(DragUpdateDetails source, double dy) {
    final scrollDelta = -dy; // >0 向下浏览内容，<0 向上浏览内容

    if (_parentDrag != null && _parent != null && _parent!.hasPixels) {
      final parent = _parent!;
      final origin = _parentScrollOrigin ?? parent.pixels;
      if (_handoffEdge == _HandoffEdge.bottom) {
        if (scrollDelta >= 0) {
          _parentDrag!.update(_syntheticUpdate(source, dy));
          return;
        }
        final retraceRoom = math.max(0.0, parent.pixels - origin);
        if (retraceRoom <= _eps) {
          _releaseParentDrag();
          _applyInnerOrHandoff(source, dy);
          return;
        }
        if (scrollDelta.abs() <= retraceRoom + _eps) {
          _parentDrag!.update(_syntheticUpdate(source, dy));
          return;
        }
        _parentDrag!.update(_syntheticUpdate(source, retraceRoom));
        _releaseParentDrag();
        _applyInnerOrHandoff(source, dy - retraceRoom);
        return;
      }

      if (_handoffEdge == _HandoffEdge.top) {
        if (scrollDelta <= 0) {
          _parentDrag!.update(_syntheticUpdate(source, dy));
          return;
        }
        final retraceRoom = math.max(0.0, origin - parent.pixels);
        if (retraceRoom <= _eps) {
          _releaseParentDrag();
          _applyInnerOrHandoff(source, dy);
          return;
        }
        if (scrollDelta <= retraceRoom + _eps) {
          _parentDrag!.update(_syntheticUpdate(source, dy));
          return;
        }
        _parentDrag!.update(_syntheticUpdate(source, -retraceRoom));
        _releaseParentDrag();
        _applyInnerOrHandoff(source, dy + retraceRoom);
        return;
      }
    }

    _applyInnerOrHandoff(source, dy);
  }

  void _applyInnerOrHandoff(DragUpdateDetails source, double dy) {
    if (dy.abs() <= _eps) return;
    final update = dy == source.primaryDelta
        ? source
        : _syntheticUpdate(source, dy);
    if (!_innerPosition.hasPixels || !_innerPosition.hasContentDimensions) {
      _innerDrag.update(update);
      return;
    }

    if (!_gestureDecided) {
      _gestureDecided = true;
      final scrollDelta = -dy;
      final edge = scrollDelta > 0 ? _HandoffEdge.bottom : _HandoffEdge.top;
      final atEdge = scrollDelta > 0
          ? _innerPosition.pixels >=
              _innerPosition.maxScrollExtent - _eps
          : _innerPosition.pixels <= _innerPosition.minScrollExtent + _eps;
      if (atEdge) {
        final parent = _innerPosition.scrollableParentPosition();
        if (parent != null) {
          _handoffToParent(parent, edge, source, dy);
          return;
        }
      }
    }

    // 单次手势内只滚动集数列表，到达边界后停住；下次手势从边界继续时才滚动父页面
    _innerDrag.update(update);
  }

  @override
  void end(DragEndDetails details) {
    final parentDrag = _parentDrag;
    _parentDrag = null;
    _parent = null;
    _handoffEdge = null;
    _parentScrollOrigin = null;

    if (parentDrag != null) {
      _innerDrag.cancel();
      parentDrag.end(details);
      return;
    }

    _innerPosition.releaseParentHold();
    _innerDrag.end(details);
  }

  @override
  void cancel() {
    _releaseParentDrag();
    _innerPosition.releaseParentHold();
    _innerDrag.cancel();
  }
}
