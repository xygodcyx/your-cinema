import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../data/db/app_database.dart';
import '../../data/models/chart_models.dart';
import '../../data/models/media_models.dart';
import '../../data/models/video_models.dart';
import '../../services/download_manager.dart';
import '../../services/search_engine.dart';
import '../widgets/cast_sheet.dart';
import '../widgets/poster_image.dart';
import 'player_page.dart';

class VideoDetailPage extends StatefulWidget {
  const VideoDetailPage._({
    this.initialVideo,
    this.chartEntry,
  });

  factory VideoDetailPage.fromVideo({required VideoItem video}) =>
      VideoDetailPage._(initialVideo: video);

  factory VideoDetailPage.fromChart({required ChartEntry entry}) =>
      VideoDetailPage._(chartEntry: entry);

  final VideoItem? initialVideo;
  final ChartEntry? chartEntry;

  @override
  State<VideoDetailPage> createState() => _VideoDetailPageState();
}

class _VideoDetailPageState extends State<VideoDetailPage> {
  VideoItem? _video;
  WatchHistoryEntry? _history;
  bool _isFavorite = false;
  bool _resolvingSources = false;
  int _selectedSourceIdx = 0;
  CancelToken? _cancelToken;

  String get _title => _video?.title ?? widget.chartEntry?.title ?? '';
  String get _coverUrl {
    final v = _video?.coverUrl ?? '';
    if (v.isNotEmpty) return v;
    return widget.chartEntry?.coverUrl ?? '';
  }

  String get _score {
    final c = widget.chartEntry?.score ?? '';
    if (c.isNotEmpty) return c;
    return _video?.score ?? '';
  }

  String get _displayDate {
    final v = _video?.displayDate ?? '';
    if (v.isNotEmpty) return v;
    return widget.chartEntry?.displayDate ?? '';
  }

  String get _region {
    final v = _video?.area ?? '';
    if (v.isNotEmpty) return v;
    return widget.chartEntry?.region ?? '';
  }

  String get _genres {
    final c = widget.chartEntry?.genres ?? '';
    if (c.isNotEmpty) return c;
    return _video?.typeName ?? '';
  }

  String get _director {
    final v = _video?.director ?? '';
    if (v.isNotEmpty) return v;
    return widget.chartEntry?.director ?? '';
  }

  String get _actors {
    final v = _video?.actors ?? '';
    if (v.isNotEmpty) return v;
    return widget.chartEntry?.actors ?? '';
  }

  String get _summary {
    final v = _video?.summary ?? '';
    if (v.isNotEmpty) return v;
    return widget.chartEntry?.quote ?? '';
  }

  String get _favoriteKey {
    final did = _video?.doubanId.isNotEmpty == true
        ? _video!.doubanId
        : (widget.chartEntry?.doubanId ?? '');
    if (did.isNotEmpty) return 'db_$did';
    return 'title_${TextNormalizer.canonicalTitleKey(_title)}';
  }

  List<VideoSourceLine> get _sources => _video?.sources ?? const [];

  VideoSourceLine? get _activeSource =>
      (_selectedSourceIdx >= 0 && _selectedSourceIdx < _sources.length)
          ? _sources[_selectedSourceIdx]
          : null;

  @override
  void initState() {
    super.initState();
    _video = widget.initialVideo;
    _hydrate();
  }

  Future<void> _hydrate() async {
    final db = AppDatabase.instance;

    if (_video?.id != null) {
      final fresh = await db.getVideoById(_video!.id!);
      if (fresh != null) _video = fresh;
    } else if (_video == null && widget.chartEntry != null) {
      _video = await db.findVideoByTitleOrDouban(
        title: widget.chartEntry!.title,
        doubanId: widget.chartEntry!.doubanId,
      );
    }

    final fav = await db.isFavorite(_favoriteKey);
    WatchHistoryEntry? hist;
    if (_video?.id != null) {
      hist = await db.getWatchHistoryForVideo(_video!.id!);
    }

    if (!mounted) return;
    setState(() {
      _isFavorite = fav;
      _history = hist;
    });

    if (_sources.isEmpty) {
      await _matchRemoteSources();
    }
  }

  Future<void> _matchRemoteSources() async {
    if (_resolvingSources) return;
    _cancelToken?.cancel();
    final token = CancelToken();
    _cancelToken = token;

    setState(() => _resolvingSources = true);
    final engine = context.read<MultiSourceSearchEngine>();

    VideoItem? matched;
    if (widget.chartEntry != null) {
      matched = await engine.resolvePlayableForChartEntry(
        widget.chartEntry!,
        cancelToken: token,
      );
    } else if (_title.isNotEmpty) {
      final fakeEntry = ChartEntry(
        chartKey: '',
        rank: 0,
        doubanId: _video?.doubanId ?? '',
        title: _title,
        coverUrl: _coverUrl,
        score: _score,
        year: _video?.year ?? '',
        releaseDate: _video?.releaseDate ?? '',
        region: _region,
        genres: _genres,
        director: _director,
        actors: _actors,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      matched = await engine.resolvePlayableForChartEntry(
        fakeEntry,
        cancelToken: token,
      );
    }

    WatchHistoryEntry? hist;
    if (matched?.id != null) {
      hist = await AppDatabase.instance.getWatchHistoryForVideo(matched!.id!);
    }

    if (!mounted) return;
    setState(() {
      if (matched != null) {
        _video = matched;
        _selectedSourceIdx = 0;
      }
      _history = hist ?? _history;
      _resolvingSources = false;
    });
  }

  Future<void> _toggleFavorite() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final added = await AppDatabase.instance.toggleFavorite(
      FavoriteEntry(
        uniqueKey: _favoriteKey,
        videoId: _video?.id,
        doubanId: _video?.doubanId.isNotEmpty == true
            ? _video!.doubanId
            : (widget.chartEntry?.doubanId ?? ''),
        title: _title,
        coverUrl: _coverUrl,
        score: _score,
        year: _displayDate,
        director: _director,
        actors: _actors,
        addedAt: now,
      ),
    );
    if (!mounted) return;
    setState(() => _isFavorite = added);
  }

  void _openPlayer({
    int? sourceIdx,
    int? episodeIdx,
    int initialPosMs = 0,
  }) {
    final sIdx = sourceIdx ?? _selectedSourceIdx;
    if (sIdx < 0 || sIdx >= _sources.length) return;
    final eps = _sources[sIdx].episodes;
    if (eps.isEmpty) return;
    final eIdx = (episodeIdx ?? 0).clamp(0, eps.length - 1);

    Navigator.of(context)
        .push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(
          title: _title,
          mediaUrl: eps[eIdx].url,
          video: _video,
          sourceIndex: sIdx,
          episodeIndex: eIdx,
          initialPositionMs: initialPosMs,
        ),
      ),
    )
        .then((_) async {
      if (_video?.id != null && mounted) {
        final hist =
            await AppDatabase.instance.getWatchHistoryForVideo(_video!.id!);
        if (mounted) setState(() => _history = hist);
      }
    });
  }

  void _playDefaultOrResume() {
    if (_sources.isEmpty) return;
    if (_history != null) {
      final matchedSourceIdx = _sources.indexWhere(
        (s) => s.sourceName == _history!.sourceName,
      );
      _openPlayer(
        sourceIdx: matchedSourceIdx >= 0 ? matchedSourceIdx : 0,
        episodeIdx: _history!.episodeIndex,
        initialPosMs: _history!.positionMs,
      );
    } else {
      _openPlayer(sourceIdx: _selectedSourceIdx, episodeIdx: 0);
    }
  }

  Future<void> _downloadEpisode(EpisodeItem ep) async {
    final dm = context.read<DownloadManager>();
    await dm.enqueue(
      videoId: _video?.id,
      videoTitle: _title,
      coverUrl: _coverUrl,
      episodeTitle: ep.title,
      sourceName: _activeSource?.sourceName ?? '网络源',
      sourceUrl: ep.url,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已加入下载 · ${ep.title}')),
    );
  }

  void _openCastDefault() {
    final eps = _activeSource?.episodes ?? const [];
    if (eps.isEmpty) return;
    final ep = eps.first;
    CastSheet.show(
      context,
      title: '$_title ${ep.title}',
      mediaUrl: ep.url,
    );
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final episodes = _activeSource?.episodes ?? const [];

    return Scaffold(
      appBar: AppBar(
        title: Text(_title),
        actions: [
          IconButton(
            tooltip: _isFavorite ? '取消收藏' : '收藏',
            onPressed: _toggleFavorite,
            icon: Icon(
              _isFavorite
                  ? Icons.bookmark_rounded
                  : Icons.bookmark_outline_rounded,
              color: _isFavorite ? cs.primary : null,
            ),
          ),
          IconButton(
            tooltip: '重新搜源',
            onPressed: _resolvingSources ? null : _matchRemoteSources,
            icon: const Icon(Icons.sync_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PosterImage(
                url: _coverUrl,
                width: 112,
                height: 160,
                borderRadius: 10,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _title,
                      style: tt.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if ((_video?.subtitle ?? '').isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        _video!.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (_score.isNotEmpty && _score != '0.0')
                          _MetaPill(
                            text: '评分 $_score',
                            highlighted: true,
                          ),
                        if (_displayDate.isNotEmpty)
                          _MetaPill(text: _displayDate),
                        if (_region.isNotEmpty) _MetaPill(text: _region),
                        if ((_video?.remarks ?? '').isNotEmpty)
                          _MetaPill(text: _video!.remarks),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (_genres.isNotEmpty)
                      _MetaLine(label: '类型', value: _genres),
                    if (_director.isNotEmpty)
                      _MetaLine(label: '导演', value: _director),
                    if (_actors.isNotEmpty)
                      _MetaLine(label: '主演', value: _actors, maxLines: 2),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _sources.isEmpty ? null : _playDefaultOrResume,
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: Text(
                    _history != null
                        ? '继续 · ${_history!.episodeTitle}'
                        : '播放',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                onPressed: episodes.isEmpty ? null : _openCastDefault,
                icon: const Icon(Icons.cast_rounded, size: 18),
                label: const Text('投屏'),
              ),
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                onPressed: episodes.isEmpty
                    ? null
                    : () => _downloadEpisode(episodes.first),
                icon: const Icon(Icons.download_rounded, size: 18),
                label: const Text('下载'),
              ),
            ],
          ),
          if (_resolvingSources) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(minHeight: 2),
            const SizedBox(height: 8),
            Text(
              '并发检索自定义资源站中',
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
          if (!_resolvingSources && _sources.isEmpty) ...[
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '当前资源站未命中可播片源',
                        style: tt.bodyMedium?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _matchRemoteSources,
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (_sources.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text(
              '来源 (${_sources.length})',
              style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < _sources.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(_sources[i].displayLabel),
                        selected: i == _selectedSourceIdx,
                        onSelected: (_) =>
                            setState(() => _selectedSourceIdx = i),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Text(
                  '选集 (${episodes.length})',
                  style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                if (episodes.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => _showBatchDownloadSheet(episodes),
                    icon: const Icon(Icons.download_for_offline_outlined, size: 18),
                    label: const Text('选集下载'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < episodes.length; i++)
                  ActionChip(
                    label: Text(episodes[i].title),
                    onPressed: () => _openPlayer(
                      sourceIdx: _selectedSourceIdx,
                      episodeIdx: i,
                    ),
                  ),
              ],
            ),
          ],
          if (_summary.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text(
              '简介',
              style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              _summary,
              style: tt.bodyMedium?.copyWith(
                color: cs.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _showBatchDownloadSheet(List<EpisodeItem> episodes) {
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '选择下载集数',
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: episodes
                        .map(
                          (ep) => ActionChip(
                            avatar: const Icon(Icons.download_rounded, size: 16),
                            label: Text(ep.title),
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              _downloadEpisode(ep);
                            },
                          ),
                        )
                        .toList(),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({required this.text, this.highlighted = false});

  final String text;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: highlighted ? cs.primaryContainer : cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: highlighted ? FontWeight.w700 : FontWeight.w500,
          color: highlighted ? cs.onPrimaryContainer : cs.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _MetaLine extends StatelessWidget {
  const _MetaLine({
    required this.label,
    required this.value,
    this.maxLines = 1,
  });

  final String label;
  final String value;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Text(
        '$label：$value',
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
      ),
    );
  }
}
