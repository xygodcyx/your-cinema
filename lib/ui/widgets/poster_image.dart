import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/douban_chart_service.dart';

class PosterImage extends StatelessWidget {
  const PosterImage({
    super.key,
    required this.url,
    this.width,
    this.height,
    this.borderRadius = 8,
  });

  final String url;
  final double? width;
  final double? height;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final clean = url.trim();

    Widget placeholder() => Container(
          width: width,
          height: height,
          color: cs.surfaceContainerHighest,
          alignment: Alignment.center,
          child: Icon(
            Icons.movie_outlined,
            size: 24,
            color: cs.onSurfaceVariant.withValues(alpha: 0.5),
          ),
        );

    if (clean.isEmpty ||
        (!clean.startsWith('http://') && !clean.startsWith('https://'))) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: placeholder(),
      );
    }

    final headers = clean.contains('doubanio.com')
        ? DoubanChartService.imageHeaders
        : const <String, String>{
            'User-Agent':
                'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
          };

    final dpr = MediaQuery.devicePixelRatioOf(context);
    final logicalW = (width != null && width!.isFinite && width! > 0)
        ? width!
        : 140.0;
    final decodeWidth = (logicalW * dpr).round().clamp(160, 480);

    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: CachedNetworkImage(
        imageUrl: clean,
        httpHeaders: headers,
        width: width,
        height: height,
        memCacheWidth: decodeWidth,
        fit: BoxFit.cover,
        fadeInDuration: const Duration(milliseconds: 80),
        fadeOutDuration: Duration.zero,
        placeholder: (_, _) => placeholder(),
        errorWidget: (_, _, _) => placeholder(),
      ),
    );
  }
}
