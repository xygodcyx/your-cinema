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
  });

  final List<EpisodeItem> episodes;
  final void Function(int originalIndex) onSelectEpisode;
  final int? activeIndex;
  final String? activeTitle;
  final Map<int, String> episodeNames; // 1-based 集数 -> 分集名
  final Widget? trailing;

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
  bool _descending = false;
  bool _listMode = false;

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
                onTap: () => setState(() => _descending = !_descending),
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
                onPressed: () => setState(() => _listMode = !_listMode),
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
      shrinkWrap: !bounded,
      physics: bounded
          ? const AlwaysScrollableScrollPhysics()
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

    return ListView.separated(
      shrinkWrap: !bounded,
      physics: bounded
          ? const AlwaysScrollableScrollPhysics()
          : const NeverScrollableScrollPhysics(),
      itemCount: indices.length,
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemBuilder: (_, idx) {
        final origIdx = indices[idx];
        final ep = eps[origIdx];
        final active = _isActive(origIdx, ep);
        final parsed = EpisodePickerSection.parseEpisodeLabelAndName(
          ep,
          origIdx,
          widget.episodeNames,
        );

        return Material(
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
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
        );
      },
    );
  }
}
