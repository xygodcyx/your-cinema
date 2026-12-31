import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../data/models/community_models.dart';
import '../../services/community_comment_service.dart';
import 'loading_progress_bar.dart';
import 'skeleton.dart';

/// 只读公开短评与长评展示区（无评论输入框或发评按钮）
class CommunityReviewsSection extends StatefulWidget {
  const CommunityReviewsSection({
    super.key,
    required this.title,
    this.doubanId = '',
    this.useOfflineCache = false,
  });

  final String title;
  final String doubanId;
  final bool useOfflineCache;

  @override
  State<CommunityReviewsSection> createState() =>
      _CommunityReviewsSectionState();
}

class _CommunityReviewsSectionState extends State<CommunityReviewsSection> {
  List<PublicComment> _all = const [];
  bool _loading = true;
  bool _showLongTab = false;
  int _shortVisibleCount = 15;
  int _longVisibleCount = 8;
  CancelToken? _token;

  List<PublicComment> get _shorts =>
      _all.where((c) => !c.isLong).toList(growable: false);

  List<PublicComment> get _longs =>
      _all.where((c) => c.isLong).toList(growable: false);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant CommunityReviewsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final titleChanged = oldWidget.title != widget.title;
    final doubanChanged = oldWidget.doubanId != widget.doubanId;
    // 标题相同且仅由无到有补全豆瓣 ID 时，评论已按标题并行加载中，不重复中断重载
    final shouldReload = titleChanged ||
        (doubanChanged && oldWidget.doubanId.trim().isNotEmpty);
    if (shouldReload) {
      _shortVisibleCount = 15;
      _longVisibleCount = 8;
      _showLongTab = false;
      _load();
    }
  }

  Future<void> _load() async {
    _token?.cancel();
    final token = CancelToken();
    _token = token;
    if (mounted) setState(() => _loading = true);

    final svc = context.read<CommunityCommentService>();
    final list = await svc.fetchComments(
      title: widget.title,
      doubanId: widget.doubanId,
      useOfflineCache: widget.useOfflineCache,
      cancelToken: token,
    );
    if (!mounted || token.isCancelled) return;
    setState(() {
      _all = list;
      _loading = false;
      if (_shorts.isEmpty && _longs.isNotEmpty) {
        _showLongTab = true;
      }
    });
  }

  void _openLongReviewReader(PublicComment comment) {
    final svc = context.read<CommunityCommentService>();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _LongReviewReaderSheet(
        comment: comment,
        commentService: svc,
        saveForOffline: widget.useOfflineCache,
        onFullTextLoaded: (full) {
          if (!mounted) return;
          setState(() {
            _all = _all
                .map(
                  (c) => (c.isLong &&
                          c.externalId.isNotEmpty &&
                          c.externalId == comment.externalId)
                      ? c.copyWith(content: full)
                      : c,
                )
                .toList();
          });
        },
      ),
    );
  }

  @override
  void dispose() {
    _token?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _all.isEmpty) {
      return const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LoadingProgressBar(
            label: '加载评论',
            padding: EdgeInsets.only(bottom: 8),
          ),
          SkeletonReviewList(count: 4),
        ],
      );
    }
    if (_all.isEmpty) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final shorts = _shorts;
    final longs = _longs;
    final isLong = _showLongTab && longs.isNotEmpty;
    final activeList = isLong ? longs : shorts;
    final limit = isLong ? _longVisibleCount : _shortVisibleCount;
    final visible = activeList.take(limit).toList();
    final remaining = activeList.length - visible.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            _TabPill(
              label: '短评 (${shorts.length})',
              selected: !isLong,
              onTap: shorts.isEmpty
                  ? null
                  : () => setState(() => _showLongTab = false),
            ),
            if (longs.isNotEmpty) ...[
              const SizedBox(width: 8),
              _TabPill(
                label: '长评 (${longs.length})',
                selected: isLong,
                onTap: () => setState(() => _showLongTab = true),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        Card(
          clipBehavior: Clip.antiAlias,
          child: ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            itemCount: visible.length,
            separatorBuilder: (_, _) => const Divider(height: 18),
            itemBuilder: (_, idx) {
              final item = visible[idx];
              return item.isLong
                  ? _LongReviewCardItem(
                      comment: item,
                      onTap: () => _openLongReviewReader(item),
                    )
                  : _ShortReviewItem(comment: item);
            },
          ),
        ),
        if (remaining > 0)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Center(
              child: TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () {
                  setState(() {
                    if (isLong) {
                      _longVisibleCount += 12;
                    } else {
                      _shortVisibleCount += 25;
                    }
                  });
                },
                child: Text(
                  '加载更多 (剩余 $remaining)',
                  style: tt.labelMedium?.copyWith(color: cs.primary),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _TabPill extends StatelessWidget {
  const _TabPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: selected ? cs.primaryContainer : cs.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? cs.onPrimaryContainer : cs.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

class _ShortReviewItem extends StatefulWidget {
  const _ShortReviewItem({required this.comment});

  final PublicComment comment;

  @override
  State<_ShortReviewItem> createState() => _ShortReviewItemState();
}

class _ShortReviewItemState extends State<_ShortReviewItem> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final c = widget.comment;

    return InkWell(
      onTap: c.content.length > 90
          ? () => setState(() => _expanded = !_expanded)
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _ReviewAuthorRow(comment: c),
          const SizedBox(height: 6),
          Text(
            c.content,
            maxLines: _expanded ? null : 4,
            overflow: _expanded ? TextOverflow.visible : TextOverflow.ellipsis,
            style: tt.bodySmall?.copyWith(
              color: cs.onSurface,
              height: 1.48,
            ),
          ),
          if (c.likes > 0) ...[
            const SizedBox(height: 5),
            _ReviewLikesRow(likes: c.likes),
          ],
        ],
      ),
    );
  }
}

class _LongReviewCardItem extends StatelessWidget {
  const _LongReviewCardItem({
    required this.comment,
    required this.onTap,
  });

  final PublicComment comment;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (comment.title.isNotEmpty) ...[
            Text(
              comment.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: tt.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 6),
          ],
          _ReviewAuthorRow(comment: comment),
          if (comment.content.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              comment.content,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: tt.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          ],
          const SizedBox(height: 6),
          Row(
            children: [
              if (comment.likes > 0) _ReviewLikesRow(likes: comment.likes),
              const Spacer(),
              Text(
                '阅读全文',
                style: tt.labelSmall?.copyWith(
                  color: cs.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LongReviewReaderSheet extends StatefulWidget {
  const _LongReviewReaderSheet({
    required this.comment,
    required this.commentService,
    required this.onFullTextLoaded,
    this.saveForOffline = false,
  });

  final PublicComment comment;
  final CommunityCommentService commentService;
  final ValueChanged<String> onFullTextLoaded;
  final bool saveForOffline;

  @override
  State<_LongReviewReaderSheet> createState() => _LongReviewReaderSheetState();
}

class _LongReviewReaderSheetState extends State<_LongReviewReaderSheet> {
  late String _content;
  bool _loadingFull = false;
  final CancelToken _token = CancelToken();

  @override
  void initState() {
    super.initState();
    _content = widget.comment.content;
    if (widget.comment.source == '豆瓣' &&
        widget.comment.externalId.isNotEmpty &&
        _content.length <= 700) {
      _loadFull();
    }
  }

  Future<void> _loadFull() async {
    setState(() => _loadingFull = true);
    final full = await widget.commentService.fetchFullLongReview(
      widget.comment,
      saveForOffline: widget.saveForOffline,
      cancelToken: _token,
    );
    if (!mounted || _token.isCancelled) return;
    setState(() {
      _content = full;
      _loadingFull = false;
    });
    widget.onFullTextLoaded(full);
  }

  @override
  void dispose() {
    _token.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final c = widget.comment;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
      minChildSize: 0.5,
      maxChildSize: 0.94,
      builder: (_, scrollCtrl) => ListView(
        controller: scrollCtrl,
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 28),
        children: [
          if (c.title.isNotEmpty) ...[
            Text(
              c.title,
              style: tt.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 10),
          ],
          _ReviewAuthorRow(comment: c),
          const SizedBox(height: 12),
          const Divider(height: 1),
          const SizedBox(height: 14),
          if (_loadingFull)
            const Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LoadingProgressBar(
                  label: '加载全文',
                  padding: EdgeInsets.only(bottom: 12),
                ),
                SkeletonScope(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SkeletonBox(width: double.infinity, height: 13),
                      SizedBox(height: 8),
                      SkeletonBox(width: double.infinity, height: 13),
                      SizedBox(height: 8),
                      SkeletonBox(width: 220, height: 13),
                      SizedBox(height: 16),
                      SkeletonBox(width: double.infinity, height: 13),
                      SizedBox(height: 8),
                      SkeletonBox(width: 260, height: 13),
                    ],
                  ),
                ),
              ],
            )
          else
            Text(
              _content,
              style: tt.bodyMedium?.copyWith(
                color: cs.onSurface,
                height: 1.68,
              ),
            ),
        ],
      ),
    );
  }
}

class _ReviewAuthorRow extends StatelessWidget {
  const _ReviewAuthorRow({required this.comment});

  final PublicComment comment;

  Map<String, String>? _avatarHeaders(String url) {
    if (url.contains('doubanio.com')) {
      return const {'Referer': 'https://movie.douban.com/'};
    }
    if (url.contains('hdslb.com')) {
      return const {'Referer': 'https://www.bilibili.com/'};
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final initial =
        comment.author.isNotEmpty ? comment.author.substring(0, 1) : '影';

    return Row(
      children: [
        ClipOval(
          child: SizedBox(
            width: 24,
            height: 24,
            child: comment.avatarUrl.isNotEmpty
                ? CachedNetworkImage(
                    imageUrl: comment.avatarUrl,
                    httpHeaders: _avatarHeaders(comment.avatarUrl),
                    memCacheWidth: 72,
                    fadeInDuration: const Duration(milliseconds: 60),
                    fadeOutDuration: Duration.zero,
                    fit: BoxFit.cover,
                    errorWidget: (_, _, _) => _AvatarFallback(initial: initial),
                  )
                : _AvatarFallback(initial: initial),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            comment.author,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tt.labelMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        if (comment.ratingStars > 0) ...[
          const SizedBox(width: 6),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: List.generate(
              comment.ratingStars,
              (_) => Icon(Icons.star_rounded, size: 12, color: cs.primary),
            ),
          ),
        ],
        const Spacer(),
        if (comment.createdText.isNotEmpty)
          Text(
            comment.createdText,
            style: tt.labelSmall?.copyWith(
              color: cs.onSurfaceVariant,
              fontSize: 10.5,
            ),
          ),
        if (comment.source.isNotEmpty) ...[
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              comment.source,
              style: tt.labelSmall?.copyWith(
                color: cs.onSurfaceVariant,
                fontSize: 10,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _ReviewLikesRow extends StatelessWidget {
  const _ReviewLikesRow({required this.likes});

  final int likes;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.thumb_up_alt_outlined,
          size: 12,
          color: cs.onSurfaceVariant,
        ),
        const SizedBox(width: 4),
        Text(
          '$likes',
          style: tt.labelSmall?.copyWith(
            color: cs.onSurfaceVariant,
            fontSize: 10.5,
          ),
        ),
      ],
    );
  }
}

class _AvatarFallback extends StatelessWidget {
  const _AvatarFallback({required this.initial});

  final String initial;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      color: cs.surfaceContainerHigh,
      alignment: Alignment.center,
      child: Text(
        initial,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: cs.onSurfaceVariant,
        ),
      ),
    );
  }
}
