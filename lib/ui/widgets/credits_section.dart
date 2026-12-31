import 'package:material_ui/material_ui.dart';

import '../../data/models/celebrity_models.dart';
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
  });

  final List<CelebrityCredit> credits;
  final bool loading;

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
                    _CreditAvatar(credit: credit, colorScheme: cs),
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

class _CreditAvatar extends StatelessWidget {
  const _CreditAvatar({
    required this.credit,
    required this.colorScheme,
  });

  final CelebrityCredit credit;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    final url = credit.avatarUrl.trim();
    if (url.isEmpty) {
      return CircleAvatar(
        radius: 26,
        backgroundColor: colorScheme.primaryContainer,
        foregroundColor: colorScheme.onPrimaryContainer,
        child: Text(
          credit.initials,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
        ),
      );
    }
    return PosterImage(
      url: url,
      width: 52,
      height: 52,
      borderRadius: 26,
    );
  }
}
