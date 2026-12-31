import 'package:material_ui/material_ui.dart';

import 'poster_image.dart';

/// 通用影片元数据列表卡片（用于搜索结果、完整榜单、本地片库）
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
    ];

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  PosterImage(
                    url: coverUrl,
                    width: 80,
                    height: 114,
                    borderRadius: 8,
                  ),
                  if (rank != null)
                    Positioned(
                      left: 4,
                      top: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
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
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 2,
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
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: cs.primaryContainer,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              score,
                              style: TextStyle(
                                color: cs.onPrimaryContainer,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                        ?trailing,
                      ],
                    ),
                    if (metaParts.isNotEmpty || remarks.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        [
                          ...metaParts,
                          if (remarks.isNotEmpty) remarks,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (director.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        '导演：$director',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (actors.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        '主演：$actors',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (quote.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        quote,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurface.withValues(alpha: 0.78),
                        ),
                      ),
                    ],
                    if (sourceBadges.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 5,
                        runSpacing: 4,
                        children: sourceBadges.take(5).map((label) {
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHigh,
                              borderRadius: BorderRadius.circular(5),
                              border: Border.all(
                                color: cs.outlineVariant.withValues(alpha: 0.7),
                              ),
                            ),
                            child: Text(
                              label,
                              style: TextStyle(
                                fontSize: 10.5,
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
