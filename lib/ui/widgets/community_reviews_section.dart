import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../data/models/community_models.dart';
import '../../services/community_comment_service.dart';

/// 只读公开短评展示区（无评论输入框或发评按钮）
class CommunityReviewsSection extends StatefulWidget {
  const CommunityReviewsSection({
    super.key,
    required this.title,
    this.doubanId = '',
  });

  final String title;
  final String doubanId;

  @override
  State<CommunityReviewsSection> createState() =>
      _CommunityReviewsSectionState();
}

class _CommunityReviewsSectionState extends State<CommunityReviewsSection> {
  List<PublicComment> _comments = const [];
  bool _loading = true;
  bool _showAll = false;
  CancelToken? _token;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant CommunityReviewsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title ||
        oldWidget.doubanId != widget.doubanId) {
      _showAll = false;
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
      cancelToken: token,
    );
    if (!mounted || token.isCancelled) return;
    setState(() {
      _comments = list;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _token?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _comments.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: LinearProgressIndicator(minHeight: 2),
      );
    }
    if (_comments.isEmpty) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final visible = _showAll ? _comments : _comments.take(8).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              '热门短评 (${_comments.length})',
              style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Card(
          clipBehavior: Clip.antiAlias,
          child: ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            itemCount: visible.length,
            separatorBuilder: (_, _) => const Divider(height: 16),
            itemBuilder: (_, idx) => _ReviewTile(comment: visible[idx]),
          ),
        ),
        if (!_showAll && _comments.length > 8)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Center(
              child: TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => setState(() => _showAll = true),
                child: Text(
                  '展开全部 ${_comments.length} 条',
                  style: tt.labelMedium?.copyWith(color: cs.primary),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _ReviewTile extends StatefulWidget {
  const _ReviewTile({required this.comment});

  final PublicComment comment;

  @override
  State<_ReviewTile> createState() => _ReviewTileState();
}

class _ReviewTileState extends State<_ReviewTile> {
  bool _expanded = false;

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
    final c = widget.comment;
    final initial = c.author.isNotEmpty ? c.author.substring(0, 1) : '影';

    return InkWell(
      onTap: c.content.length > 90
          ? () => setState(() => _expanded = !_expanded)
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ClipOval(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: c.avatarUrl.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: c.avatarUrl,
                          httpHeaders: _avatarHeaders(c.avatarUrl),
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) => _AvatarFallback(
                            initial: initial,
                          ),
                        )
                      : _AvatarFallback(initial: initial),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  c.author,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tt.labelMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              if (c.ratingStars > 0) ...[
                const SizedBox(width: 6),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: List.generate(
                    c.ratingStars,
                    (_) => Icon(
                      Icons.star_rounded,
                      size: 12,
                      color: cs.primary,
                    ),
                  ),
                ),
              ],
              const Spacer(),
              if (c.createdText.isNotEmpty)
                Text(
                  c.createdText,
                  style: tt.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    fontSize: 10.5,
                  ),
                ),
              if (c.source.isNotEmpty) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    c.source,
                    style: tt.labelSmall?.copyWith(
                      color: cs.onSurfaceVariant,
                      fontSize: 10,
                    ),
                  ),
                ),
              ],
            ],
          ),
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
            Row(
              children: [
                Icon(
                  Icons.thumb_up_alt_outlined,
                  size: 12,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(
                  '${c.likes}',
                  style: tt.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    fontSize: 10.5,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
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
