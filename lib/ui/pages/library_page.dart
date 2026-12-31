import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../data/db/app_database.dart';
import '../../data/models/chart_models.dart';
import '../../data/models/media_models.dart';
import '../../data/models/video_models.dart';
import '../../services/download_manager.dart';
import '../widgets/cast_sheet.dart';
import '../widgets/poster_image.dart';
import '../widgets/video_meta_card.dart';
import 'player_page.dart';
import 'video_detail_page.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key, this.isActive = true});

  final bool isActive;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  List<VideoItem> _localVideos = const [];
  List<WatchHistoryEntry> _history = const [];
  List<FavoriteEntry> _favorites = const [];
  String _localFilter = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _reloadAll();
  }

  @override
  void didUpdateWidget(covariant LibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _reloadAll();
    }
  }

  Future<void> _reloadAll() async {
    final db = AppDatabase.instance;
    final results = await Future.wait([
      db.getLibraryVideos(query: _localFilter, limit: 100),
      db.getWatchHistory(limit: 60),
      db.getFavorites(),
    ]);
    if (!mounted) return;
    setState(() {
      _localVideos = results[0] as List<VideoItem>;
      _history = results[1] as List<WatchHistoryEntry>;
      _favorites = results[2] as List<FavoriteEntry>;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final downloads = context.watch<DownloadManager>().tasks;

    return Scaffold(
      appBar: AppBar(
        title: const Text('片库'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _reloadAll,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          tabs: [
            Tab(text: '本地 (${_localVideos.length})'),
            Tab(text: '历史 (${_history.length})'),
            Tab(text: '收藏 (${_favorites.length})'),
            Tab(text: '下载 (${downloads.length})'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildLocalTab(),
          _buildHistoryTab(),
          _buildFavoritesTab(),
          _buildDownloadsTab(downloads),
        ],
      ),
    );
  }

  Widget _buildLocalTab() {
    final cs = Theme.of(context).colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: TextField(
            onChanged: (v) {
              _localFilter = v;
              _reloadAll();
            },
            decoration: const InputDecoration(
              hintText: '筛选本地已存影片',
              prefixIcon: Icon(Icons.search_rounded, size: 20),
              isDense: true,
            ),
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _localVideos.isEmpty
                  ? Center(
                      child: Text(
                        '暂无本地影片',
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _reloadAll,
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                        itemCount: _localVideos.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (_, idx) {
                          final v = _localVideos[idx];
                          return VideoMetaCard(
                            title: v.title,
                            coverUrl: v.coverUrl,
                            score: v.score,
                            dateText: v.displayDate,
                            region: v.area,
                            genres: v.typeName,
                            director: v.director,
                            actors: v.actors,
                            remarks: v.remarks,
                            sourceBadges: v.uniqueSourceNames,
                            trailing: IconButton(
                              visualDensity: VisualDensity.compact,
                              onPressed: () async {
                                if (v.id == null) return;
                                await AppDatabase.instance.deleteVideo(v.id!);
                                await _reloadAll();
                              },
                              icon: const Icon(Icons.delete_outline_rounded, size: 18),
                            ),
                            onTap: () {
                              Navigator.of(context)
                                  .push(
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      VideoDetailPage.fromVideo(video: v),
                                ),
                              )
                                  .then((_) => _reloadAll());
                            },
                          );
                        },
                      ),
                    ),
        ),
      ],
    );
  }

  Widget _buildHistoryTab() {
    final cs = Theme.of(context).colorScheme;
    if (_history.isEmpty) {
      return Center(
        child: Text('暂无观看记录', style: TextStyle(color: cs.onSurfaceVariant)),
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 8, 2),
          child: Row(
            children: [
              const Spacer(),
              TextButton(
                onPressed: () async {
                  await AppDatabase.instance.clearWatchHistory();
                  await _reloadAll();
                },
                child: const Text('清空'),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            itemCount: _history.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (_, idx) {
              final h = _history[idx];
              return Card(
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () async {
                    final video =
                        await AppDatabase.instance.getVideoById(h.videoId);
                    if (!mounted) return;
                    if (video != null && video.sources.isNotEmpty) {
                      final sIdx = video.sources
                          .indexWhere((s) => s.sourceName == h.sourceName);
                      Navigator.of(context)
                          .push(
                        MaterialPageRoute<void>(
                          builder: (_) => PlayerPage(
                            title: video.title,
                            mediaUrl: h.playUrl,
                            video: video,
                            sourceIndex: sIdx >= 0 ? sIdx : 0,
                            episodeIndex: h.episodeIndex,
                            initialPositionMs: h.positionMs,
                          ),
                        ),
                      )
                          .then((_) => _reloadAll());
                    } else if (h.playUrl.isNotEmpty) {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => PlayerPage(
                            title: h.videoTitle,
                            mediaUrl: h.playUrl,
                            initialPositionMs: h.positionMs,
                          ),
                        ),
                      );
                    }
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Row(
                      children: [
                        PosterImage(
                          url: h.coverUrl,
                          width: 64,
                          height: 90,
                          borderRadius: 6,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                h.videoTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .titleSmall
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${h.episodeTitle} · ${h.sourceName}',
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(color: cs.onSurfaceVariant),
                              ),
                              const SizedBox(height: 8),
                              LinearProgressIndicator(
                                value: h.progress,
                                minHeight: 3,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: () async {
                            await AppDatabase.instance
                                .deleteWatchHistory(h.videoId);
                            await _reloadAll();
                          },
                          icon: const Icon(Icons.close_rounded, size: 18),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildFavoritesTab() {
    final cs = Theme.of(context).colorScheme;
    if (_favorites.isEmpty) {
      return Center(
        child: Text('暂无收藏', style: TextStyle(color: cs.onSurfaceVariant)),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      itemCount: _favorites.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (_, idx) {
        final f = _favorites[idx];
        return VideoMetaCard(
          title: f.title,
          coverUrl: f.coverUrl,
          score: f.score,
          dateText: f.year,
          director: f.director,
          actors: f.actors,
          trailing: IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: () async {
              await AppDatabase.instance.toggleFavorite(f);
              await _reloadAll();
            },
            icon: const Icon(Icons.bookmark_remove_outlined, size: 18),
          ),
          onTap: () async {
            VideoItem? video;
            if (f.videoId != null) {
              video = await AppDatabase.instance.getVideoById(f.videoId!);
            }
            if (!mounted) return;
            Navigator.of(context)
                .push(
              MaterialPageRoute<void>(
                builder: (_) => video != null
                    ? VideoDetailPage.fromVideo(video: video)
                    : VideoDetailPage.fromChart(
                        entry: ChartEntry(
                          chartKey: '',
                          rank: 0,
                          doubanId: f.doubanId,
                          title: f.title,
                          coverUrl: f.coverUrl,
                          score: f.score,
                          year: f.year,
                          director: f.director,
                          actors: f.actors,
                          updatedAt: f.addedAt,
                        ),
                      ),
              ),
            )
                .then((_) => _reloadAll());
          },
        );
      },
    );
  }

  Widget _buildDownloadsTab(List<DownloadTask> tasks) {
    final cs = Theme.of(context).colorScheme;
    final dm = context.read<DownloadManager>();
    if (tasks.isEmpty) {
      return Center(
        child: Text('暂无下载任务', style: TextStyle(color: cs.onSurfaceVariant)),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      itemCount: tasks.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (_, idx) {
        final t = tasks[idx];
        final isDone = t.status == DownloadStatus.completed;
        final isRunning = t.status == DownloadStatus.downloading ||
            t.status == DownloadStatus.queued;
        final subtitleParts = <String>[
          t.episodeTitle,
          t.sourceName,
          t.status.label,
          if (t.totalSegments > 0)
            '${t.completedSegments}/${t.totalSegments}片',
          if (t.downloadedBytes > 0)
            DownloadManager.formatBytes(t.downloadedBytes),
        ];

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                PosterImage(
                  url: t.coverUrl,
                  width: 58,
                  height: 82,
                  borderRadius: 6,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t.videoTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitleParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: cs.onSurfaceVariant),
                      ),
                      const SizedBox(height: 8),
                      LinearProgressIndicator(
                        value: t.progress,
                        minHeight: 3,
                        borderRadius: BorderRadius.circular(2),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          if (isDone) ...[
                            FilledButton.tonal(
                              onPressed: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => PlayerPage(
                                      title: '${t.videoTitle} ${t.episodeTitle}',
                                      mediaUrl: t.localPath,
                                      isLocalFile: true,
                                    ),
                                  ),
                                );
                              },
                              child: const Text('播放'),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton(
                              onPressed: () => CastSheet.show(
                                context,
                                title: '${t.videoTitle} ${t.episodeTitle}',
                                mediaUrl: t.localPath,
                                isLocalFile: true,
                              ),
                              child: const Text('投屏'),
                            ),
                          ] else if (isRunning) ...[
                            OutlinedButton(
                              onPressed: () => dm.pause(t.taskKey),
                              child: const Text('暂停'),
                            ),
                          ] else ...[
                            FilledButton.tonal(
                              onPressed: () => dm.resume(t.taskKey),
                              child: Text(
                                t.status == DownloadStatus.failed ? '重试' : '继续',
                              ),
                            ),
                          ],
                          const Spacer(),
                          IconButton(
                            tooltip: '删除',
                            onPressed: () => dm.delete(t.taskKey),
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 20,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
