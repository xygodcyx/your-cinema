import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../data/db/app_database.dart';
import '../../data/models/chart_models.dart';
import '../../data/models/media_models.dart';
import '../../data/models/platform_models.dart';
import '../../data/models/video_models.dart';
import '../../services/download_manager.dart';
import '../../services/platforms/platform_sync_service.dart';
import '../../services/series_auto_download_service.dart';
import '../../services/stream_speed_tester.dart';
import '../widgets/cast_sheet.dart';
import '../widgets/loading_progress_bar.dart';
import '../widgets/poster_image.dart';
import '../widgets/skeleton.dart';
import '../widgets/video_meta_card.dart';
import 'player_page.dart';
import 'video_detail_page.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    this.isActive = true,
    this.onJumpSearch,
  });

  final bool isActive;
  final VoidCallback? onJumpSearch;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  List<VideoItem> _localVideos = const [];
  List<WatchHistoryEntry> _history = const [];
  final Set<String> _expandedDownloadGroups = {};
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
      context.read<PlatformSyncService>().reload();
    }
  }

  Future<void> _reloadAll() async {
    final db = AppDatabase.instance;
    final results = await Future.wait([
      db.getLibraryVideos(query: _localFilter, limit: 120),
      db.getWatchHistory(limit: 60),
    ]);
    if (!mounted) return;
    setState(() {
      _localVideos = results[0] as List<VideoItem>;
      _history = results[1] as List<WatchHistoryEntry>;
      _loading = false;
    });
  }

  Future<void> _openBindPlatformDialog(
    MediaPlatform initialPlatform, [
    PlatformAccount? existing,
  ]) async {
    var platform = existing?.platform ?? initialPlatform;
    final idCtrl = TextEditingController(text: existing?.identifier ?? '');
    final nameCtrl = TextEditingController(text: existing?.displayName ?? '');
    final tokenCtrl = TextEditingController(text: existing?.token ?? '');
    var includeDoing = existing?.includeDoing ?? false;
    var autoSync = existing?.autoSync ?? true;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? '绑定平台' : '编辑平台'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (existing == null)
                  DropdownButtonFormField<MediaPlatform>(
                    initialValue: platform,
                    decoration: const InputDecoration(labelText: '平台'),
                    items: MediaPlatform.values
                        .map(
                          (p) => DropdownMenuItem(
                            value: p,
                            child: Text(p.label),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setDialogState(() => platform = v);
                    },
                  ),
                const SizedBox(height: 10),
                TextField(
                  controller: idCtrl,
                  decoration: InputDecoration(
                    labelText: platform.identifierLabel,
                    hintText: platform.identifierHint,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: '备注名（可选）'),
                ),
                if (platform != MediaPlatform.letterboxd) ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: tokenCtrl,
                    decoration: InputDecoration(
                      labelText: platform.tokenLabel,
                    ),
                  ),
                ],
                if (platform == MediaPlatform.douban ||
                    platform == MediaPlatform.bangumi)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('同时同步在看'),
                    value: includeDoing,
                    onChanged: (v) => setDialogState(() => includeDoing = v),
                  ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('切回自动同步'),
                  value: autoSync,
                  onChanged: (v) => setDialogState(() => autoSync = v),
                ),
              ],
            ),
          ),
          actions: [
            if (existing?.id != null)
              TextButton(
                onPressed: () async {
                  Navigator.of(ctx).pop(false);
                  await context
                      .read<PlatformSyncService>()
                      .deleteAccount(existing!.id!);
                },
                child: const Text('删除'),
              ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );

    if (ok != true || !mounted) return;
    final identifier = idCtrl.text.trim();
    if (identifier.isEmpty) return;

    final syncSvc = context.read<PlatformSyncService>();
    final saved = await syncSvc.saveAccount(
      PlatformAccount(
        id: existing?.id,
        platform: platform,
        identifier: identifier,
        displayName: nameCtrl.text.trim(),
        token: tokenCtrl.text.trim(),
        includeDoing: includeDoing,
        autoSync: autoSync,
        enabled: existing?.enabled ?? true,
        createdAt: existing?.createdAt ?? DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await syncSvc.syncAccount(saved);
    await _reloadAll();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final downloadGroups = context.watch<DownloadManager>().groupedTasks;
    final syncSvc = context.watch<PlatformSyncService>();

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 48,
        title: const Text('片库'),
        actions: [
          if (widget.onJumpSearch != null)
            IconButton(
              tooltip: '搜索',
              onPressed: widget.onJumpSearch,
              icon: const Icon(Icons.search_rounded, size: 22),
            ),
          IconButton(
            tooltip: '刷新',
            onPressed: () {
              _reloadAll();
              syncSvc.reload();
            },
            icon: const Icon(Icons.refresh_rounded, size: 22),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          tabs: [
            Tab(text: '片库 (${_localVideos.length})'),
            Tab(text: '想看 (${syncSvc.items.length})'),
            Tab(text: '历史 (${_history.length})'),
            Tab(text: '下载 (${downloadGroups.length})'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildLocalTab(),
          _buildWatchlistSyncTab(syncSvc),
          _buildHistoryTab(),
          _buildDownloadsTab(downloadGroups),
        ],
      ),
    );
  }

  Widget _buildLocalTab() {
    final cs = Theme.of(context).colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          child: TextField(
            onChanged: (v) {
              _localFilter = v;
              _reloadAll();
            },
            decoration: const InputDecoration(
              hintText: '筛选片库',
              prefixIcon: Icon(Icons.search_rounded, size: 18),
              isDense: true,
            ),
          ),
        ),
        Expanded(
          child: _loading
              ? const SkeletonVideoCardList(count: 5)
              : _localVideos.isEmpty
                  ? Center(
                      child: Text(
                        '暂无片库影片',
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _reloadAll,
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 2, 12, 20),
                        itemCount: _localVideos.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (_, idx) {
                          final v = _localVideos[idx];
                          final badges = <String>[
                            for (final line in v.sources.take(3))
                              line.hasSpeedResult
                                  ? '${line.sourceName} ${line.speedBadgeText}'
                                  : line.sourceName,
                          ];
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
                            sourceBadges: badges,
                            trailing: IconButton(
                              visualDensity: VisualDensity.compact,
                              onPressed: () async {
                                if (v.id == null) return;
                                await AppDatabase.instance.deleteVideo(v.id!);
                                await _reloadAll();
                              },
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 18,
                              ),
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

  Widget _buildWatchlistSyncTab(PlatformSyncService syncSvc) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final accounts = syncSvc.accounts;
    final items = syncSvc.items;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 34,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: accounts.length + 1,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (_, idx) {
                      if (idx == accounts.length) {
                        return ActionChip(
                          visualDensity: VisualDensity.compact,
                          avatar: const Icon(Icons.add_rounded, size: 16),
                          label: const Text('绑定平台'),
                          onPressed: () =>
                              _openBindPlatformDialog(MediaPlatform.douban),
                        );
                      }
                      final acc = accounts[idx];
                      return InputChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(acc.title),
                        onPressed: () =>
                            _openBindPlatformDialog(acc.platform, acc),
                      );
                    },
                  ),
                ),
              ),
              if (accounts.isNotEmpty)
                syncSvc.isSyncing
                    ? TextButton(
                        onPressed: syncSvc.cancelSync,
                        child: const Text('停止'),
                      )
                    : TextButton.icon(
                        onPressed: () async {
                          await syncSvc.syncAll();
                          await _reloadAll();
                        },
                        icon: const Icon(Icons.sync_rounded, size: 16),
                        label: const Text('同步'),
                      ),
            ],
          ),
        ),
        if (syncSvc.isSyncing)
          LoadingProgressBar(
            label: syncSvc.statusText.isNotEmpty ? syncSvc.statusText : '同步想看',
            progress: syncSvc.syncProgress,
            detail: syncSvc.syncTotal > 0
                ? '${syncSvc.syncDone}/${syncSvc.syncTotal}'
                : null,
          ),
        Expanded(
          child: accounts.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '绑定影视平台账号',
                          style: tt.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: MediaPlatform.values
                              .map(
                                (p) => FilledButton.tonal(
                                  onPressed: () => _openBindPlatformDialog(p),
                                  child: Text(p.label),
                                ),
                              )
                              .toList(),
                        ),
                      ],
                    ),
                  ),
                )
              : items.isEmpty
                  ? Center(
                      child: Text(
                        syncSvc.isSyncing ? '正在同步想看列表' : '暂无同步条目',
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: () async {
                        await syncSvc.syncAll();
                        await _reloadAll();
                      },
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
                        itemCount: items.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (_, idx) {
                          final item = items[idx];
                          final badges = <String>[
                            item.platform.label,
                            item.syncStatus.label,
                            if (item.fastestSummary.isNotEmpty)
                              item.fastestSummary,
                          ];

                          return VideoMetaCard(
                            title: item.title,
                            coverUrl: item.coverUrl,
                            score: item.score,
                            dateText: item.releaseDate.isNotEmpty
                                ? item.releaseDate
                                : item.year,
                            genres: item.genres,
                            director: item.director,
                            actors: item.actors,
                            sourceBadges: badges,
                            trailing: item.syncStatus ==
                                        PlatformSyncItemStatus.ready &&
                                    item.matchedVideoId != null
                                ? IconButton(
                                    tooltip: '播放最快源',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () async {
                                      final v = await AppDatabase.instance
                                          .getVideoById(item.matchedVideoId!);
                                      if (!mounted ||
                                          v == null ||
                                          v.sources.isEmpty) {
                                        return;
                                      }
                                      final eps = v.sources.first.episodes;
                                      if (eps.isEmpty) return;
                                      Navigator.of(context).push(
                                        MaterialPageRoute<void>(
                                          builder: (_) => PlayerPage(
                                            title: v.title,
                                            mediaUrl: eps.first.url,
                                            video: v,
                                            sourceIndex: 0,
                                            episodeIndex: 0,
                                          ),
                                        ),
                                      );
                                    },
                                    icon: Icon(
                                      Icons.play_circle_filled_rounded,
                                      size: 24,
                                      color: cs.primary,
                                    ),
                                  )
                                : IconButton(
                                    tooltip: '重新匹配',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () async {
                                      await syncSvc.retryItem(item);
                                      await _reloadAll();
                                    },
                                    icon: const Icon(
                                      Icons.refresh_rounded,
                                      size: 20,
                                    ),
                                  ),
                            onTap: () async {
                              VideoItem? video;
                              if (item.matchedVideoId != null) {
                                video = await AppDatabase.instance
                                    .getVideoById(item.matchedVideoId!);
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
                                            doubanId: item.platform ==
                                                    MediaPlatform.douban
                                                ? item.externalId
                                                : '',
                                            title: item.title,
                                            coverUrl: item.coverUrl,
                                            score: item.score,
                                            year: item.year,
                                            releaseDate: item.releaseDate,
                                            genres: item.genres,
                                            director: item.director,
                                            actors: item.actors,
                                            updatedAt: item.updatedAt,
                                          ),
                                        ),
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
          padding: const EdgeInsets.fromLTRB(12, 4, 8, 2),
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
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
            itemCount: _history.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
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
                      final sortedSources =
                          StreamSpeedTester.sortLinesBySpeed(video.sources);
                      final sortedVideo =
                          video.copyWith(sources: sortedSources);
                      final selection = StreamSpeedTester.pickBestResumeLine(
                        sources: sortedSources,
                        history: h,
                      );
                      Navigator.of(context)
                          .push(
                        MaterialPageRoute<void>(
                          builder: (_) => PlayerPage(
                            title: sortedVideo.title,
                            mediaUrl: selection?.episodeUrl ?? h.playUrl,
                            video: sortedVideo,
                            sourceIndex: selection?.sourceIndex ?? 0,
                            episodeIndex:
                                selection?.episodeIndex ?? h.episodeIndex,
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
                    padding: const EdgeInsets.all(8),
                    child: Row(
                      children: [
                        PosterImage(
                          url: h.coverUrl,
                          width: 58,
                          height: 82,
                          borderRadius: 6,
                        ),
                        const SizedBox(width: 10),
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
                              const SizedBox(height: 3),
                              Text(
                                '${h.episodeTitle}  ${h.sourceName}',
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(color: cs.onSurfaceVariant),
                              ),
                              const SizedBox(height: 6),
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

  String _downloadStatusText(DownloadTask t) {
    final pct = (t.progress * 100).clamp(0, 100).round();
    return switch (t.status) {
      DownloadStatus.completed => '已完成',
      DownloadStatus.failed => '下载失败',
      DownloadStatus.queued =>
        t.errorMessage == '重试中' ? '自动重试中' : '等待中',
      DownloadStatus.paused => '已暂停 $pct%',
      DownloadStatus.downloading => '下载中 $pct%',
    };
  }

  Future<void> _syncExtrasForGroup(
    DownloadManager dm,
    DownloadVideoGroup group,
  ) async {
    final res = await dm.syncOfflineExtrasForGroup(group);
    if (!mounted) return;
    final parts = <String>[];
    if (res.danmakuCount > 0) parts.add('${res.danmakuCount} 条弹幕');
    if (res.commentCount > 0) parts.add('${res.commentCount} 条短评');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          parts.isEmpty ? '未找到可补充的弹幕与短评' : '已补全 ${parts.join('  ')}',
        ),
      ),
    );
  }

  Future<void> _playOfflineGroup(
    DownloadVideoGroup group,
    DownloadTask target,
  ) async {
    final completed = group.tasks
        .where((t) => t.status == DownloadStatus.completed)
        .toList();
    final epIdx = completed.indexWhere((t) => t.taskKey == target.taskKey);

    VideoItem? stored;
    try {
      if (group.videoId != null) {
        stored = await AppDatabase.instance.getVideoById(group.videoId!);
      }
      stored ??= await AppDatabase.instance.findVideoByTitleOrDouban(
        title: group.videoTitle,
      );
    } catch (_) {}
    if (!mounted) return;

    final now = DateTime.now().millisecondsSinceEpoch;
    final canBundleEpisodes = completed.isNotEmpty &&
        completed.every(
          (t) => !t.localPath.contains('#') && !t.localPath.contains(r'$'),
        );
    final offlineSources = canBundleEpisodes
        ? [
            VideoSourceLine(
              videoId: stored?.id ?? group.videoId ?? 0,
              sourceName: group.sourceName.isNotEmpty ? group.sourceName : '离线',
              playFrom: 'local',
              playUrlRaw: completed
                  .map((t) => '${t.episodeTitle}\$${t.localPath}')
                  .join('#'),
              updatedAt: now,
            ),
          ]
        : const <VideoSourceLine>[];

    final offlineVideo = stored != null
        ? stored.copyWith(sources: offlineSources)
        : VideoItem(
            id: group.videoId,
            normalizedKey: group.groupKey,
            title: group.videoTitle,
            coverUrl: group.coverUrl,
            primarySourceName: group.sourceName,
            updatedAt: now,
            sources: offlineSources,
          );

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(
          title: group.videoTitle,
          mediaUrl: target.localPath,
          video: offlineVideo,
          episodeTitle: target.episodeTitle,
          sourceIndex: 0,
          episodeIndex: epIdx >= 0 ? epIdx : 0,
          isLocalFile: true,
        ),
      ),
    );
  }

  Future<void> _confirmDeleteGroup(
    DownloadManager dm,
    DownloadVideoGroup group,
  ) async {
    if (group.totalCount <= 1) {
      await dm.deleteGroup(group.groupKey);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除「${group.videoTitle}」全部下载'),
        content: Text('将移除已添加的 ${group.totalCount} 集离线文件，删除后可重新选择其他片源下载。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await dm.deleteGroup(group.groupKey);
    }
  }

  Widget _buildDownloadsTab(List<DownloadVideoGroup> groups) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final dm = context.read<DownloadManager>();
    final seriesSvc = context.watch<SeriesAutoDownloadService?>();
    final subs = seriesSvc?.subscriptions ?? const <SeriesAutoDownloadRule>[];

    if (groups.isEmpty && subs.isEmpty) {
      return Center(
        child: Text('暂无下载任务', style: TextStyle(color: cs.onSurfaceVariant)),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 20),
      children: [
        if (subs.isNotEmpty && seriesSvc != null) ...[
          Card(
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.autorenew_rounded,
                        size: 17,
                        color: cs.primary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '自动追更下载 (${subs.length})',
                        style: tt.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: seriesSvc.isChecking
                            ? null
                            : () async {
                                final found = await seriesSvc.checkAllNow(
                                  reason: 'manual',
                                );
                                if (!mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      found > 0
                                          ? '发现 $found 集更新，已开始自动下载'
                                          : '暂无新集更新',
                                    ),
                                  ),
                                );
                              },
                        icon: seriesSvc.isChecking
                            ? const SizedBox(
                                width: 13,
                                height: 13,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                ),
                              )
                            : const Icon(Icons.refresh_rounded, size: 16),
                        label: Text(seriesSvc.isChecking ? '检测中' : '检查更新'),
                      ),
                    ],
                  ),
                  if (seriesSvc.isChecking)
                    LoadingProgressBar(
                      label: '检查更新',
                      progress: seriesSvc.checkProgress,
                      detail: seriesSvc.checkTotal > 0
                          ? '${seriesSvc.checkDone}/${seriesSvc.checkTotal}'
                          : null,
                      padding: const EdgeInsets.fromLTRB(0, 2, 4, 4),
                    ),
                  const Divider(height: 8),
                  for (var i = 0; i < subs.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  subs[i].videoTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tt.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  subs[i].completed
                                      ? '已完结  ${subs[i].sourceName}'
                                      : '${subs[i].lastEpisodeTitle.isNotEmpty ? '最新 ${subs[i].lastEpisodeTitle}' : (subs[i].remarks.isNotEmpty ? subs[i].remarks : '连载中')}  ${subs[i].sourceName}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tt.labelSmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Switch(
                            value: subs[i].enabled && !subs[i].completed,
                            onChanged: (v) =>
                                seriesSvc.setEnabled(subs[i].groupKey, v),
                          ),
                          IconButton(
                            tooltip: '取消追更',
                            visualDensity: VisualDensity.compact,
                            onPressed: () =>
                                seriesSvc.unsubscribe(subs[i].groupKey),
                            icon: const Icon(Icons.close_rounded, size: 17),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (groups.isNotEmpty) const SizedBox(height: 10),
        ],
        for (var idx = 0; idx < groups.length; idx++) ...[
          if (idx > 0) const SizedBox(height: 8),
          _buildDownloadGroupCard(
            groups[idx],
            dm: dm,
            hasAutoSub: seriesSvc?.isActiveForGroup(groups[idx].groupKey) ??
                false,
          ),
        ],
      ],
    );
  }

  Widget _buildDownloadGroupCard(
    DownloadVideoGroup group, {
    required DownloadManager dm,
    required bool hasAutoSub,
  }) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final isMulti = group.totalCount > 1;
    final expanded =
        isMulti && _expandedDownloadGroups.contains(group.groupKey);
    final overallPct = (group.overallProgress * 100).clamp(0, 100).round();
    final firstCompleted = group.tasks
        .where((t) => t.status == DownloadStatus.completed)
        .firstOrNull;

    final summary = !isMulti
        ? '${group.tasks.first.episodeTitle}  ${_downloadStatusText(group.tasks.first)}'
        : (group.isAllCompleted
            ? '已下载 ${group.totalCount} 集'
            : '已完成 ${group.completedCount}/${group.totalCount} 集  $overallPct%');

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: isMulti
                ? () {
                    setState(() {
                      if (expanded) {
                        _expandedDownloadGroups.remove(group.groupKey);
                      } else {
                        _expandedDownloadGroups.add(group.groupKey);
                      }
                    });
                  }
                : null,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  PosterImage(
                    url: group.coverUrl,
                    width: 56,
                    height: 78,
                    borderRadius: 6,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                group.videoTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tt.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (hasAutoSub) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: cs.primaryContainer,
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  '追更',
                                  style: tt.labelSmall?.copyWith(
                                    color: cs.onPrimaryContainer,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                            if (group.sourceName.isNotEmpty) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: cs.surfaceContainerHigh,
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  group.sourceName,
                                  style: tt.labelSmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                    fontSize: 10.5,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          summary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 6),
                        LinearProgressIndicator(
                          value: group.overallProgress,
                          minHeight: 3,
                          borderRadius: BorderRadius.circular(2),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            if (firstCompleted != null) ...[
                              FilledButton.tonal(
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed: () =>
                                    _playOfflineGroup(group, firstCompleted),
                                child: const Text('播放'),
                              ),
                              const SizedBox(width: 6),
                            ],
                            if (!isMulti && group.isAllCompleted) ...[
                              OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed: () => CastSheet.show(
                                  context,
                                  title:
                                      '${group.videoTitle} ${group.tasks.first.episodeTitle}',
                                  mediaUrl: group.tasks.first.localPath,
                                  isLocalFile: true,
                                ),
                                child: const Text('投屏'),
                              ),
                            ] else if (group.hasRunning) ...[
                              OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed: () =>
                                    dm.pauseGroup(group.groupKey),
                                child: Text(isMulti ? '全部暂停' : '暂停'),
                              ),
                            ] else if (group.hasPausedOrFailed) ...[
                              FilledButton.tonal(
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed: () =>
                                    dm.resumeGroup(group.groupKey),
                                child: Text(isMulti ? '全部继续' : '继续'),
                              ),
                            ],
                            const Spacer(),
                            TextButton(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                ),
                              ),
                              onPressed: dm.isSyncingExtras(group.groupKey)
                                  ? null
                                  : () => _syncExtrasForGroup(dm, group),
                              child: Text(
                                dm.isSyncingExtras(group.groupKey)
                                    ? '补全中'
                                    : '补弹评',
                              ),
                            ),
                            if (isMulti)
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                ),
                                onPressed: () {
                                  setState(() {
                                    if (expanded) {
                                      _expandedDownloadGroups
                                          .remove(group.groupKey);
                                    } else {
                                      _expandedDownloadGroups
                                          .add(group.groupKey);
                                    }
                                  });
                                },
                                icon: Icon(
                                  expanded
                                      ? Icons.expand_less_rounded
                                      : Icons.expand_more_rounded,
                                  size: 18,
                                ),
                                label: Text(expanded ? '收起' : '选集'),
                              ),
                            IconButton(
                              tooltip: isMulti ? '删除全部' : '删除',
                              visualDensity: VisualDensity.compact,
                              onPressed: () =>
                                  _confirmDeleteGroup(dm, group),
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 18,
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
          ),
          if (expanded) ...[
            const Divider(height: 1),
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 6,
              ),
              itemCount: group.tasks.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, epIdx) {
                final t = group.tasks[epIdx];
                final isDone = t.status == DownloadStatus.completed;
                final isRunning = t.status == DownloadStatus.downloading ||
                    t.status == DownloadStatus.queued;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 72,
                        child: Text(
                          t.episodeTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          _downloadStatusText(t),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (isDone) ...[
                        IconButton(
                          tooltip: '播放',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => _playOfflineGroup(group, t),
                          icon: const Icon(
                            Icons.play_arrow_rounded,
                            size: 19,
                          ),
                        ),
                        IconButton(
                          tooltip: '投屏',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => CastSheet.show(
                            context,
                            title: '${t.videoTitle} ${t.episodeTitle}',
                            mediaUrl: t.localPath,
                            isLocalFile: true,
                          ),
                          icon: const Icon(Icons.cast_rounded, size: 17),
                        ),
                      ] else if (isRunning)
                        IconButton(
                          tooltip: '暂停',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => dm.pause(t.taskKey),
                          icon: const Icon(Icons.pause_rounded, size: 18),
                        )
                      else
                        IconButton(
                          tooltip: t.status == DownloadStatus.failed
                              ? '重试'
                              : '继续',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => dm.resume(t.taskKey),
                          icon: const Icon(
                            Icons.download_rounded,
                            size: 18,
                          ),
                        ),
                      IconButton(
                        tooltip: '删除',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => dm.delete(t.taskKey),
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 16,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}
