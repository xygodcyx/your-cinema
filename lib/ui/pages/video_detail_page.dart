import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../data/db/app_database.dart';
import '../../data/models/chart_models.dart';
import '../../data/models/media_models.dart';
import '../../data/models/video_models.dart';
import '../../services/download_manager.dart';
import '../../services/search_engine.dart';
import '../../services/stream_speed_tester.dart';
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
  bool _isInLibrary = false;
  bool _resolvingSources = false;
  bool _speedTesting = false;
  int _selectedSourceIdx = 0;
  CancelToken? _cancelToken;
  CancelToken? _speedToken;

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

    VideoItem? stored;
    if (_video?.id != null) {
      stored = await db.getVideoById(_video!.id!);
    } else if (_title.isNotEmpty) {
      stored = await db.findVideoByTitleOrDouban(
        title: _title,
        doubanId: _video?.doubanId.isNotEmpty == true
            ? _video!.doubanId
            : widget.chartEntry?.doubanId,
      );
    }

    if (stored != null) {
      // 保留内存中新搜到的未入库线路，与库中已有线路合并
      final incomingLines = _video?.sources ?? const <VideoSourceLine>[];
      final existingKeys = stored.sources
          .map((s) => '${s.sourceName}|${s.playFrom}')
          .toSet();
      final merged = StreamSpeedTester.sortLinesBySpeed([
        ...stored.sources,
        ...incomingLines.where(
          (l) => !existingKeys.contains('${l.sourceName}|${l.playFrom}'),
        ),
      ]);
      _video = stored.copyWith(sources: merged);
      _isInLibrary = stored.inLibrary;
    }

    WatchHistoryEntry? hist;
    if (_video?.id != null) {
      hist = await db.getWatchHistoryForVideo(_video!.id!);
    }

    if (!mounted) return;
    setState(() {
      _history = hist;
    });

    if (_sources.isEmpty) {
      await _matchRemoteSources();
    } else if (!_sources.any((s) => s.hasSpeedResult)) {
      unawaited(_runSpeedTest());
    }
  }

  Future<void> _matchRemoteSources() async {
    if (_resolvingSources) return;
    _cancelToken?.cancel();
    final token = CancelToken();
    _cancelToken = token;

    setState(() => _resolvingSources = true);
    final engine = context.read<MultiSourceSearchEngine>();

    final entry = widget.chartEntry ??
        ChartEntry(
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

    final matched = await engine.resolvePlayableForChartEntry(
      entry,
      cancelToken: token,
      autoSave: false,
      autoSpeedTest: false,
    );

    if (!mounted || token.isCancelled) return;
    setState(() {
      if (matched != null) {
        _video = matched.copyWith(id: _video?.id ?? matched.id);
        _selectedSourceIdx = 0;
      }
      _resolvingSources = false;
    });

    if (_sources.isNotEmpty) {
      unawaited(_runSpeedTest());
    }
  }

  Future<void> _runSpeedTest() async {
    if (_sources.isEmpty || _speedTesting) return;
    _speedToken?.cancel();
    final token = CancelToken();
    _speedToken = token;

    setState(() => _speedTesting = true);
    final tester = context.read<MultiSourceSearchEngine>().speedTester;
    final sorted = await tester.testAndSortLines(
      _sources,
      cancelToken: token,
      onProgress: (partial) {
        if (!mounted || token.isCancelled) return;
        setState(() {
          _video = _video?.copyWith(sources: partial);
          _selectedSourceIdx = 0;
        });
      },
    );

    if (!mounted || token.isCancelled) return;
    setState(() {
      _video = _video?.copyWith(sources: sorted);
      _selectedSourceIdx = 0;
      _speedTesting = false;
    });

    if (_video?.id != null) {
      unawaited(AppDatabase.instance.updateVideoSourcesSpeed(_video!.id!, sorted));
    }
  }

  Future<void> _toggleLibrary() async {
    final db = AppDatabase.instance;
    if (_isInLibrary && _video?.id != null) {
      await db.setVideoInLibrary(_video!.id!, false);
      if (!mounted) return;
      setState(() {
        _isInLibrary = false;
        _video = _video!.copyWith(inLibrary: false);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已移出片库')),
      );
      return;
    }

    final base = _video ??
        VideoItem(
          normalizedKey: TextNormalizer.canonicalTitleKey(_title),
          title: _title,
          coverUrl: _coverUrl,
          typeName: _genres,
          year: widget.chartEntry?.year ?? '',
          releaseDate: widget.chartEntry?.releaseDate ?? '',
          area: _region,
          director: _director,
          actors: _actors,
          score: _score,
          doubanId: widget.chartEntry?.doubanId ?? '',
          summary: _summary,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );

    final saved = await context
        .read<MultiSourceSearchEngine>()
        .saveVideoToLibrary(base);
    if (!mounted) return;
    setState(() {
      _video = saved;
      _isInLibrary = true;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已加入片库 ${saved.title}')),
    );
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
      final selection = StreamSpeedTester.pickBestResumeLine(
        sources: _sources,
        history: _history!,
        fallbackSourceIndex: _selectedSourceIdx,
      );
      if (selection != null) {
        if (_selectedSourceIdx != selection.sourceIndex) {
          setState(() => _selectedSourceIdx = selection.sourceIndex);
        }
        _openPlayer(
          sourceIdx: selection.sourceIndex,
          episodeIdx: selection.episodeIndex,
          initialPosMs: _history!.positionMs,
        );
        return;
      }
    }
    _openPlayer(sourceIdx: _selectedSourceIdx, episodeIdx: 0);
  }

  Future<void> _downloadEpisode(EpisodeItem ep) async {
    await _downloadEpisodesBatch([ep]);
  }

  Future<void> _downloadEpisodesBatch(List<EpisodeItem> eps) async {
    if (eps.isEmpty) return;
    final dm = context.read<DownloadManager>();
    final srcName = _activeSource?.sourceName ?? '网络源';
    var added = 0;
    String? blockedBy;

    for (final ep in eps) {
      final res = await dm.enqueue(
        videoId: _video?.id,
        videoTitle: _title,
        coverUrl: _coverUrl,
        episodeTitle: ep.title,
        sourceName: srcName,
        sourceUrl: ep.url,
      );
      if (res.isBlocked) {
        blockedBy = res.blockedBySource;
        break;
      }
      if (!res.alreadyExists) added++;
    }
    if (!mounted) return;
    if (blockedBy != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已使用「$blockedBy」下载，请先删除旧下载后再切换片源'),
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added == 0
              ? '所选集数已在下载列表'
              : (added == 1 ? '已加入下载 ${eps.first.title}' : '已加入下载 $added 集'),
        ),
      ),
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
    _speedToken?.cancel();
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
            tooltip: _isInLibrary ? '移出片库' : '加入片库',
            onPressed: _toggleLibrary,
            icon: Icon(
              _isInLibrary
                  ? Icons.library_add_check_rounded
                  : Icons.library_add_outlined,
              color: _isInLibrary ? cs.primary : null,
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
                          _MetaPill(text: '评分 $_score', highlighted: true),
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
                        ? '继续 ${_history!.episodeTitle}'
                        : '播放',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                onPressed: _toggleLibrary,
                child: Text(_isInLibrary ? '已入库' : '加入片库'),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: '投屏',
                onPressed: episodes.isEmpty ? null : _openCastDefault,
                icon: const Icon(Icons.cast_rounded, size: 20),
              ),
              const SizedBox(width: 6),
              IconButton.filledTonal(
                tooltip: '下载',
                onPressed: episodes.isEmpty
                    ? null
                    : () => _downloadEpisode(episodes.first),
                icon: const Icon(Icons.download_rounded, size: 20),
              ),
            ],
          ),
          if (_resolvingSources) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(minHeight: 2),
            const SizedBox(height: 8),
            Text(
              '找片中...',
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
                        '暂未找到可播片源',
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
            const SizedBox(height: 18),
            Row(
              children: [
                Text(
                  '来源 (${_sources.length})',
                  style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: _speedTesting ? null : _runSpeedTest,
                  icon: const Icon(Icons.speed_rounded, size: 16),
                  label: Text(_speedTesting ? '测速中' : '测速排序'),
                ),
              ],
            ),
            if (_speedTesting) const LinearProgressIndicator(minHeight: 2),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < _sources.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        showCheckmark: false,
                        visualDensity: VisualDensity.compact,
                        label: Text(
                          _sources[i].hasSpeedResult
                              ? '${_sources[i].sourceName} ${_sources[i].speedBadgeText}'
                              : _sources[i].sourceName,
                        ),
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
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => _showBatchDownloadSheet(episodes),
                    icon: const Icon(
                      Icons.download_for_offline_outlined,
                      size: 17,
                    ),
                    label: const Text('批量下载'),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            _buildEpisodeGrid(episodes),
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

  int _episodeGridColumns(List<EpisodeItem> episodes) {
    final maxLen = episodes.fold<int>(
      0,
      (prev, e) => e.title.length > prev ? e.title.length : prev,
    );
    return maxLen > 6 ? 3 : 4;
  }

  Widget _buildEpisodeGrid(List<EpisodeItem> episodes) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final cols = _episodeGridColumns(episodes);

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: episodes.length,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: cols,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        mainAxisExtent: 38,
      ),
      itemBuilder: (_, i) {
        final ep = episodes[i];
        final isLastWatched = _history != null &&
            (_history!.episodeTitle == ep.title || _history!.episodeIndex == i);
        return Material(
          color: isLastWatched
              ? cs.primaryContainer
              : cs.surfaceContainerLowest,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(
              color: isLastWatched
                  ? cs.primary.withValues(alpha: 0.5)
                  : cs.outlineVariant.withValues(alpha: 0.8),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _openPlayer(
              sourceIdx: _selectedSourceIdx,
              episodeIdx: i,
            ),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  ep.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tt.labelMedium?.copyWith(
                    color:
                        isLastWatched ? cs.onPrimaryContainer : cs.onSurface,
                    fontWeight:
                        isLastWatched ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _showBatchDownloadSheet(List<EpisodeItem> episodes) {
    final dm = context.read<DownloadManager>();
    final activeSourceName = (_activeSource?.sourceName ?? '').trim();
    final lockedSource = dm.lockedSourceForVideo(
      videoId: _video?.id,
      videoTitle: _title,
    );

    if (lockedSource != null &&
        activeSourceName.isNotEmpty &&
        lockedSource != activeSourceName) {
      final lockedIdx =
          _sources.indexWhere((s) => s.sourceName.trim() == lockedSource);
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('已有其他片源下载'),
          content: Text(
            '当前已使用「$lockedSource」下载本片，请先删除原有下载再切换其他片源。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('知道了'),
            ),
            if (lockedIdx >= 0)
              FilledButton(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  setState(() => _selectedSourceIdx = lockedIdx);
                  final lockedEps = _sources[lockedIdx].episodes;
                  if (lockedEps.isNotEmpty) {
                    _showBatchDownloadSheet(lockedEps);
                  }
                },
                child: Text('切回 $lockedSource'),
              ),
          ],
        ),
      );
      return;
    }

    final existingUrls = dm.tasks.map((t) => t.sourceUrl).toSet();
    final existingTitles = dm.existingEpisodeTitlesForVideo(
      videoId: _video?.id,
      videoTitle: _title,
    );
    bool isAlreadyQueued(EpisodeItem ep) =>
        existingUrls.contains(ep.url) ||
        existingTitles.contains(ep.title.trim());

    final selectableIndices = <int>[
      for (var i = 0; i < episodes.length; i++)
        if (!isAlreadyQueued(episodes[i])) i,
    ];
    final selected = <int>{};
    final cols = _episodeGridColumns(episodes);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final tt = Theme.of(ctx).textTheme;

        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final allSelected = selectableIndices.isNotEmpty &&
                selected.length == selectableIndices.length;

            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(
                        '批量下载',
                        style: tt.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (activeSourceName.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          activeSourceName,
                          style: tt.labelMedium?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (selected.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          '已选 ${selected.length}',
                          style: tt.labelMedium?.copyWith(
                            color: cs.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      const Spacer(),
                      if (selectableIndices.isNotEmpty)
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () {
                            setSheetState(() {
                              if (allSelected) {
                                selected.clear();
                              } else {
                                selected
                                  ..clear()
                                  ..addAll(selectableIndices);
                              }
                            });
                          },
                          child: Text(allSelected ? '取消全选' : '全选'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 340),
                    child: GridView.builder(
                      shrinkWrap: true,
                      itemCount: episodes.length,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        mainAxisSpacing: 8,
                        crossAxisSpacing: 8,
                        mainAxisExtent: 40,
                      ),
                      itemBuilder: (_, i) {
                        final ep = episodes[i];
                        final isQueued = isAlreadyQueued(ep);
                        final isSelected = selected.contains(i);

                        return Material(
                          color: isQueued
                              ? cs.surfaceContainerHigh
                              : (isSelected
                                  ? cs.primary
                                  : cs.surfaceContainerLowest),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                            side: BorderSide(
                              color: isQueued
                                  ? Colors.transparent
                                  : (isSelected
                                      ? cs.primary
                                      : cs.outlineVariant),
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: isQueued
                                ? null
                                : () {
                                    setSheetState(() {
                                      if (isSelected) {
                                        selected.remove(i);
                                      } else {
                                        selected.add(i);
                                      }
                                    });
                                  },
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  child: Text(
                                    ep.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: tt.labelMedium?.copyWith(
                                      color: isQueued
                                          ? cs.onSurfaceVariant
                                              .withValues(alpha: 0.65)
                                          : (isSelected
                                              ? cs.onPrimary
                                              : cs.onSurface),
                                      fontWeight: isSelected
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                                if (isQueued)
                                  Positioned(
                                    right: 4,
                                    top: 4,
                                    child: Icon(
                                      Icons.check_rounded,
                                      size: 12,
                                      color: cs.onSurfaceVariant
                                          .withValues(alpha: 0.7),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 14),
                  FilledButton(
                    onPressed: selected.isEmpty
                        ? null
                        : () {
                            final ordered = selected.toList()..sort();
                            final chosen = [
                              for (final idx in ordered) episodes[idx],
                            ];
                            Navigator.of(ctx).pop();
                            _downloadEpisodesBatch(chosen);
                          },
                    child: Text(
                      selected.isEmpty
                          ? (selectableIndices.isEmpty ? '全部集数已下载' : '选择下载集数')
                          : '下载所选 (${selected.length})',
                    ),
                  ),
                ],
              ),
            );
          },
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
