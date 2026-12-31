import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../data/models/celebrity_models.dart';
import '../../services/celebrity_service.dart';
import 'poster_image.dart';
import 'skeleton.dart';
import 'swipe_navigation.dart';
import '../pages/celebrity_detail_page.dart';

/// 影片详情页演员表：展示导演与演员头像、姓名与饰演角色，点击进入影人详情
class CreditsSection extends StatelessWidget {
  const CreditsSection({
    super.key,
    required this.credits,
    this.loading = false,
    this.subjectDoubanId = '',
  });

  final List<CelebrityCredit> credits;
  final bool loading;
  final String subjectDoubanId;

  void _openPerson(BuildContext context, CelebrityCredit credit) {
    Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (_) => CelebrityDetailPage.fromCredit(credit),
      ),
    );
  }

  Widget _loadingPlaceholder(ColorScheme cs, TextTheme tt) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '演员表',
          style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        SkeletonScope(
          child: Wrap(
            spacing: 10,
            runSpacing: 12,
            children: [
              for (var i = 0; i < 4; i++)
                SizedBox(
                  width: 82,
                  child: Column(
                    children: [
                      const SkeletonBox(
                        width: 52,
                        height: 52,
                        circle: true,
                      ),
                      const SizedBox(height: 6),
                      SkeletonBox(
                        width: 56,
                        height: 11,
                        borderRadius: 4,
                      ),
                      const SizedBox(height: 4),
                      SkeletonBox(
                        width: 42,
                        height: 9,
                        borderRadius: 4,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _personWrap(
    BuildContext context,
    List<CelebrityCredit> list,
    ColorScheme cs,
    TextTheme tt,
  ) {
    return Wrap(
      spacing: 10,
      runSpacing: 12,
      children: [
        for (final credit in list)
          SizedBox(
            width: 82,
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => _openPerson(context, credit),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _CreditAvatar(
                      credit: credit,
                      colorScheme: cs,
                      subjectDoubanId: subjectDoubanId,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      credit.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: tt.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (credit.displayRole.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        credit.displayRole,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: tt.labelSmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontSize: 10.5,
                          height: 1.25,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final directors = credits.where((c) => c.isDirector).toList();
    final actors = credits
        .where((c) => c.isActor && !c.isDirector)
        .toList();

    if (credits.isEmpty) {
      if (!loading) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: _loadingPlaceholder(cs, tt),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (directors.isNotEmpty) ...[
          Row(
            children: [
              Text(
                '导演',
                style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
              if (loading) ...[
                const SizedBox(width: 8),
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          _personWrap(context, directors, cs, tt),
          if (actors.isNotEmpty) const SizedBox(height: 16),
        ],
        if (actors.isNotEmpty) ...[
          Row(
            children: [
              Text(
                '演员表 (${actors.length})',
                style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
              if (loading) ...[
                const SizedBox(width: 8),
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          _personWrap(context, actors, cs, tt),
        ],
      ],
    );
  }
}

class _CreditAvatar extends StatefulWidget {
  const _CreditAvatar({
    required this.credit,
    required this.colorScheme,
    required this.subjectDoubanId,
  });

  final CelebrityCredit credit;
  final ColorScheme colorScheme;
  final String subjectDoubanId;

  @override
  State<_CreditAvatar> createState() => _CreditAvatarState();
}

class _CreditAvatarState extends State<_CreditAvatar> {
  String _resolvedAvatarUrl = '';
  bool _resolving = false;

  @override
  void initState() {
    super.initState();
    _resolveIfNeeded();
  }

  @override
  void didUpdateWidget(covariant _CreditAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.credit.avatarUrl != widget.credit.avatarUrl ||
        oldWidget.credit.name != widget.credit.name ||
        oldWidget.subjectDoubanId != widget.subjectDoubanId) {
      _resolvedAvatarUrl = '';
      _resolveIfNeeded();
    }
  }

  void _resolveIfNeeded() {
    if (widget.credit.avatarUrl.trim().isNotEmpty ||
        _resolvedAvatarUrl.isNotEmpty ||
        _resolving) {
      return;
    }
    final svc = context.read<CelebrityService?>();
    if (svc == null) return;
    _resolving = true;
    final name = widget.credit.name;
    final subjectId = widget.subjectDoubanId;
    unawaited(_resolveAsync(svc, name, subjectId));
  }

  Future<void> _resolveAsync(
    CelebrityService svc,
    String name,
    String subjectId,
  ) async {
    try {
      final credit = await svc.resolveCelebrityByName(
        name,
        subjectDoubanId: subjectId,
      );
      if (!mounted) return;
      setState(() {
        _resolvedAvatarUrl = credit?.avatarUrl.trim() ?? '';
        _resolving = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _resolving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = widget.credit.avatarUrl.trim().isNotEmpty
        ? widget.credit.avatarUrl.trim()
        : _resolvedAvatarUrl;
    if (url.isNotEmpty) {
      return PosterImage(
        url: url,
        width: 52,
        height: 52,
        borderRadius: 26,
      );
    }
    if (_resolving) {
      return Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          color: widget.colorScheme.surfaceContainerHighest,
          shape: BoxShape.circle,
        ),
        alignment: Alignment.center,
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 1.8,
            color: widget.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return CircleAvatar(
      radius: 26,
      backgroundColor: widget.colorScheme.primaryContainer,
      foregroundColor: widget.colorScheme.onPrimaryContainer,
      child: Text(
        widget.credit.initials,
        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
      ),
    );
  }
}
