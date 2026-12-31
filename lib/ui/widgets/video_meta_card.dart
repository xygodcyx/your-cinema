import 'package:material_ui/material_ui.dart';

import 'poster_image.dart';

/// 紧凑高信息密度的影片元数据卡片
class VideoMetaCard extends StatelessWidget {
  const VideoMetaCard({
    super.key,
    required this.title,
    required this.coverUrl,
    this.rank,
    this.score = '',
    this.dateText = '',
    this.region = '',
    this.genres = '',
    this.director = '',
    this.actors = '',
    this.remarks = '',
    this.quote = '',
    this.sourceBadges = const [],
    this.trailing,
    required this.onTap,
  });

  final String title;
  final String coverUrl;
  final int? rank;
  final String score;
  final String dateText;
  final String region;
  final String genres;
  final String director;
  final String actors;
  final String remarks;
  final String quote;
  final List<String> sourceBadges;
  final Widget? trailing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    final metaParts = <String>[
      if (dateText.isNotEmpty) dateText,
      if (region.isNotEmpty) region,
      if (genres.isNotEmpty) genres,
      if (remarks.isNotEmpty) remarks,
    ];

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  PosterImage(
                    url: coverUrl,
                    width: 68,
                    height: 98,
                    borderRadius: 6,
                  ),
                  if (rank != null)
                    Positioned(
                      left: 3,
                      top: 3,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: rank! <= 3
                              ? cs.primary
                              : Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '#$rank',
                          style: TextStyle(
                            color: rank! <= 3 ? cs.onPrimary : Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tt.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (score.isNotEmpty && score != '0.0') ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: cs.primaryContainer,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              score,
                              style: TextStyle(
                                color: cs.onPrimaryContainer,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                        ?trailing,
                      ],
                    ),
                    if (metaParts.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        metaParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                    if (director.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        '导演：$director',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                    if (actors.isNotEmpty) ...[
                      const SizedBox(height: 1),
                      Text(
                        '主演：$actors',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                    if (sourceBadges.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: sourceBadges.take(4).map((label) {
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHigh,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              label,
                              style: TextStyle(
                                fontSize: 10,
                                color: cs.onSurfaceVariant,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
