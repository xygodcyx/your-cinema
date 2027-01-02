import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/theme_controller.dart';
import '../../core/ui/responsive.dart';
import '../../data/db/app_database.dart';
import '../../data/models/source_models.dart';
import '../../services/app_update_service.dart';
import '../../services/crawler_service.dart';
import '../../services/image_cache_service.dart';
import '../../services/maccms_client.dart';
import '../widgets/about_disclaimer_sheet.dart';
import '../widgets/app_snack_bar.dart';
import '../widgets/loading_progress_bar.dart';
import '../widgets/skeleton.dart';
import '../widgets/update_dialog.dart';

class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key, this.isActive = true});

  final bool isActive;

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage>
    with AutomaticKeepAliveClientMixin {
  final MacCmsClient _client = MacCmsClient();
  Timer? _activeRefreshTimer;
  List<CollectSource> _sources = const [];
  int? _imageCacheBytes;
  bool _loading = true;
  bool _testingAll = false;
  int _testDone = 0;
  int _testTotal = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant SourcesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      // 等横滑切页动画完成后再扫描磁盘缓存与源站状态，消除切页卡顿
      _activeRefreshTimer?.cancel();
      _activeRefreshTimer = Timer(const Duration(milliseconds: 220), () {
        if (!mounted || !widget.isActive) return;
        _load();
      });
    } else if (!widget.isActive && oldWidget.isActive) {
      _activeRefreshTimer?.cancel();
    }
  }

  @override
  void dispose() {
    _activeRefreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final db = AppDatabase.instance;
    final imageFuture = ImageCacheService.getDiskCacheBytes();
    await db.ensureDefaultSourcesSeeded();
    final results = await Future.wait([
      db.getCollectSources(),
      imageFuture,
    ]);
    if (!mounted) return;
    setState(() {
      _sources = results[0] as List<CollectSource>;
      _imageCacheBytes = results[1] as int;
      _loading = false;
    });
  }

  Future<void> _testSingle(CollectSource src) async {
    final res = await _client.testSource(src);
    if (src.id != null) {
      await AppDatabase.instance.updateCollectSourceStatus(
        id: src.id!,
        latencyMs: res.ok ? res.latencyMs : null,
        lastStatus: res.ok ? '${res.latencyMs}ms' : '不可用',
      );
    }
    await _load();
  }

  Future<void> _testAll() async {
    if (_testingAll) return;
    final targets = _sources.where((s) => s.enabled).toList();
    if (targets.isEmpty) return;
    setState(() {
      _testingAll = true;
      _testDone = 0;
      _testTotal = targets.length;
    });
    await Future.wait(
      targets.map((src) async {
        await _testSingle(src);
        if (mounted) {
          setState(() => _testDone++);
        }
      }),
    );
    if (mounted) {
      setState(() {
        _testingAll = false;
        _testDone = 0;
        _testTotal = 0;
      });
    }
  }

  String _shortHost(String url) {
    final uri = Uri.tryParse(url);
    if (uri != null && uri.host.isNotEmpty) return uri.host;
    return url;
  }

  Future<void> _openEditDialog([CollectSource? existing]) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final urlCtrl = TextEditingController(text: existing?.apiUrl ?? '');
    final prioCtrl = TextEditingController(
      text: (existing?.priority ?? 5).toString(),
    );
    var format = existing?.format ?? 'auto';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? '添加片源' : '编辑片源'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: '名称'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: urlCtrl,
                decoration: const InputDecoration(
                  labelText: '地址',
                  hintText: 'https://...',
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: format,
                      decoration: const InputDecoration(labelText: '格式'),
                      items: const [
                        DropdownMenuItem(value: 'auto', child: Text('自动')),
                        DropdownMenuItem(value: 'json', child: Text('JSON')),
                        DropdownMenuItem(value: 'xml', child: Text('XML')),
                      ],
                      onChanged: (v) {
                        if (v != null) setDialogState(() => format = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: prioCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: '优先级'),
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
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

    if (ok != true) return;
    final name = nameCtrl.text.trim();
    final url = urlCtrl.text.trim();
    if (name.isEmpty || url.isEmpty) return;

    await AppDatabase.instance.upsertCollectSource(
      CollectSource(
        id: existing?.id,
        name: name,
        apiUrl: url,
        format: format,
        enabled: existing?.enabled ?? true,
        priority: int.tryParse(prioCtrl.text.trim()) ?? 5,
        createdAt: existing?.createdAt ?? DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await _load();
  }

  Future<void> _openImportDialog() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('批量导入'),
        content: TextField(
          controller: ctrl,
          maxLines: 6,
          decoration: const InputDecoration(
            hintText: '粘贴片源配置内容',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('导入'),
          ),
        ],
      ),
    );

    if (ok != true) return;
    try {
      final decoded = jsonDecode(ctrl.text.trim());
      final list = decoded is List ? decoded : [decoded];
      var added = 0;
      for (final item in list) {
        if (item is Map<String, dynamic>) {
          final src = CollectSource.fromImportJson(item);
          if (src.apiUrl.startsWith('http')) {
            await AppDatabase.instance.upsertCollectSource(src);
            added++;
          }
        }
      }
      await _load();
      if (!mounted) return;
      AppSnackBar.show(context, '已导入 $added 个片源');
    } catch (_) {
      if (!mounted) return;
      AppSnackBar.show(context, '内容格式无效');
    }
  }

  Future<void> _exportSources() async {
    final jsonText = const JsonEncoder.withIndent('  ')
        .convert(_sources.map((s) => s.toExportJson()).toList());
    await Clipboard.setData(ClipboardData(text: jsonText));
    if (!mounted) return;
    AppSnackBar.show(context, '已复制备份内容');
  }

  Future<void> _openCrawlSheet({CollectSource? singleSource}) async {
    var recentHours = 24;
    var maxPages = 5;
    final kwCtrl = TextEditingController();

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            0,
            16,
            MediaQuery.of(ctx).viewInsets.bottom + 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                singleSource == null ? '手动采集' : '采集 ${singleSource.name}',
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: kwCtrl,
                decoration: const InputDecoration(labelText: '关键词（可选）'),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  for (final entry in const [
                    (24, '近 24 小时'),
                    (168, '近 7 天'),
                    (0, '不限时间'),
                  ])
                    ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(entry.$2),
                      selected: recentHours == entry.$1,
                      onSelected: (_) =>
                          setSheetState(() => recentHours = entry.$1),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final pages in const [3, 5, 15, 30])
                    ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      label: Text('每源 $pages 页'),
                      selected: maxPages == pages,
                      onSelected: (_) => setSheetState(() => maxPages = pages),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              FilledButton(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  context
                      .read<SourceCrawlerService>()
                      .startCrawl(
                        targetSources:
                            singleSource != null ? [singleSource] : null,
                        recentHours: recentHours > 0 ? recentHours : null,
                        keyword: kwCtrl.text.trim().isNotEmpty
                            ? kwCtrl.text.trim()
                            : null,
                        maxPagesPerSource: maxPages,
                      )
                      .then((_) => _load());
                },
                child: const Text('开始采集'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final crawler = context.watch<SourceCrawlerService>();
    final themeCtrl = context.watch<ThemeController>();
    final updateSvc = context.watch<AppUpdateService?>();
    final crawlState = crawler.state;
    final enabledCount = _sources.where((s) => s.enabled).length;

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 48,
        title: Text('源站 ($enabledCount/${_sources.length})'),
        actions: [
          TextButton(
            onPressed: _testingAll ? null : _testAll,
            child: Text(_testingAll ? '测速中' : '测速'),
          ),
          TextButton(
            onPressed: crawlState.running ? null : () => _openCrawlSheet(),
            child: const Text('采集'),
          ),
          IconButton(
            tooltip: '添加',
            onPressed: () => _openEditDialog(),
            icon: const Icon(Icons.add_rounded, size: 22),
          ),
        ],
      ),
      body: ResponsiveCenter(
        maxWidth: 920,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
          children: [
          if (_testingAll) ...[
            Card(
              child: LoadingProgressBar(
                label: '测试源站',
                progress: _testTotal > 0 ? _testDone / _testTotal : null,
                detail: _testTotal > 0 ? '$_testDone/$_testTotal' : null,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (crawlState.running || crawlState.statusText.isNotEmpty) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            crawlState.statusText,
                            style: tt.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (crawlState.running)
                          TextButton(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: crawler.cancel,
                            child: const Text('停止'),
                          ),
                      ],
                    ),
                    if (crawlState.running) ...[
                      const SizedBox(height: 6),
                      LinearProgressIndicator(
                        value: crawlState.totalPages > 0
                            ? crawlState.progress
                            : null,
                        minHeight: 2.5,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (_loading && _sources.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LoadingProgressBar(
                      label: '加载源站',
                      padding: EdgeInsets.only(bottom: 10),
                    ),
                    SkeletonScope(
                      child: Column(
                        children: [
                          SkeletonBox(width: double.infinity, height: 34),
                          SizedBox(height: 8),
                          SkeletonBox(width: double.infinity, height: 34),
                          SizedBox(height: 8),
                          SkeletonBox(width: double.infinity, height: 34),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            )
          else if (_sources.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    Text(
                      '暂无片源',
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.tonal(
                      onPressed: () => _openEditDialog(),
                      child: const Text('添加片源'),
                    ),
                  ],
                ),
              ),
            )
          else
            Card(
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (var i = 0; i < _sources.length; i++) ...[
                    if (i > 0)
                      const Divider(height: 1, indent: 12, endIndent: 12),
                    _buildCompactSourceRow(_sources[i], cs, tt),
                  ],
                ],
              ),
            ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: _openImportDialog,
                  child: const Text('批量导入'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: _exportSources,
                  child: const Text('导出备份'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () async {
                    for (final s in PresetSources.defaults()) {
                      await AppDatabase.instance.upsertCollectSource(s);
                    }
                    await _load();
                  },
                  child: const Text('恢复默认'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Text(
            '外观',
            style: tt.labelLarge?.copyWith(
              fontWeight: FontWeight.w700,
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          SegmentedButton<ThemeMode>(
            showSelectedIcon: false,
            style: const ButtonStyle(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            segments: const [
              ButtonSegment(value: ThemeMode.system, label: Text('跟随系统')),
              ButtonSegment(value: ThemeMode.light, label: Text('浅色')),
              ButtonSegment(value: ThemeMode.dark, label: Text('深色')),
            ],
            selected: {themeCtrl.mode},
            onSelectionChanged: (set) => themeCtrl.setMode(set.first),
          ),
          const SizedBox(height: 16),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  title: const Text(
                    '图片缓存',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    _imageCacheBytes == null
                        ? '读取中'
                        : ImageCacheService.formatBytes(_imageCacheBytes!),
                    style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                  trailing: TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('清空图片缓存'),
                          content: const Text('将删除已缓存的全部封面和图片，之后会重新下载。'),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.of(ctx).pop(false),
                              child: const Text('取消'),
                            ),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor:
                                    Theme.of(ctx).colorScheme.error,
                                foregroundColor:
                                    Theme.of(ctx).colorScheme.onError,
                              ),
                              onPressed: () => Navigator.of(ctx).pop(true),
                              child: const Text('清空'),
                            ),
                          ],
                        ),
                      );
                      if (ok != true) return;
                      await ImageCacheService.clearAll();
                      await AppDatabase.instance.purgeLegacyDynamicCache();
                      await _load();
                      if (!context.mounted) return;
                      AppSnackBar.show(context, '已清空图片缓存');
                    },
                    child: const Text('清空'),
                  ),
                ),
                const Divider(height: 1, indent: 12, endIndent: 12),
                if (updateSvc != null) ...[
                  ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    leading: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        const Icon(Icons.system_update_rounded, size: 18),
                        if (updateSvc.hasAnyUpdate)
                          Positioned(
                            right: -2,
                            top: -2,
                            child: Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: cs.primary,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                      ],
                    ),
                    title: const Text(
                      '检查更新',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      updateSvc.downloadingHotPatch
                          ? '正在下载热更新'
                          : updateSvc.hasHotPatchReady
                              ? '热更新已就绪，点击重启'
                              : updateSvc.hasUpdate
                                  ? '新版本 ${updateSvc.latestRelease!.tagName}'
                                  : updateSvc.hotUpdateSupported
                                      ? 'v${updateSvc.displayVersion}'
                                      : 'v${updateSvc.displayVersion}  热更新不可用',
                      style: tt.labelSmall?.copyWith(
                        color: updateSvc.hasAnyUpdate
                            ? cs.primary
                            : cs.onSurfaceVariant,
                      ),
                    ),
                    trailing: updateSvc.checking
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.chevron_right_rounded, size: 18),
                    onTap: updateSvc.checking
                        ? null
                        : () async {
                            if (updateSvc.hasHotPatchReady) {
                              await UpdateDialog.show(
                                context,
                                allowIgnore: false,
                              );
                              return;
                            }
                            final res = await updateSvc.checkForUpdates(
                              silent: false,
                            );
                            if (!context.mounted) return;
                            if (res.hasUpdate || res.restartRequired) {
                              await UpdateDialog.show(
                                context,
                                allowIgnore: false,
                              );
                            } else if (res.error != null) {
                              AppSnackBar.show(context, res.error!);
                            } else {
                              AppSnackBar.show(
                                context,
                                '已是最新版本 v${updateSvc.displayVersion}',
                              );
                            }
                          },
                  ),
                  const Divider(height: 1, indent: 12, endIndent: 12),
                ],
                ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  leading: const Icon(Icons.gavel_outlined, size: 18),
                  title: const Text(
                    '开源说明与免责声明',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    'MIT  github.com/xygodcyx/your-cinema',
                    style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded, size: 18),
                  onTap: () => AboutDisclaimerSheet.show(context),
                ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildCompactSourceRow(
    CollectSource src,
    ColorScheme cs,
    TextTheme tt,
  ) {
    final latency = src.latencyMs;
    final dotColor = !src.enabled
        ? cs.outlineVariant
        : latency == null
            ? cs.onSurfaceVariant.withValues(alpha: 0.45)
            : latency < 1500
                ? const Color(0xFF2E7D32)
                : const Color(0xFFB26A00);

    final statusLabel = latency != null
        ? '${latency}ms'
        : (src.lastStatus.isNotEmpty ? src.lastStatus : '');

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 5, 2, 5),
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        src.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: src.enabled
                              ? cs.onSurface
                              : cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (statusLabel.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Text(
                        statusLabel,
                        style: tt.labelSmall?.copyWith(
                          color: latency != null && latency < 1500
                              ? const Color(0xFF2E7D32)
                              : cs.onSurfaceVariant,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
                Text(
                  _shortHost(src.apiUrl),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tt.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          Transform.scale(
            scale: 0.76,
            child: Switch(
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              value: src.enabled,
              onChanged: (v) async {
                if (src.id == null) return;
                await AppDatabase.instance.toggleCollectSource(src.id!, v);
                await _load();
              },
            ),
          ),
          PopupMenuButton<String>(
            padding: EdgeInsets.zero,
            iconSize: 19,
            onSelected: (action) async {
              switch (action) {
                case 'crawl':
                  await _openCrawlSheet(singleSource: src);
                case 'test':
                  await _testSingle(src);
                case 'edit':
                  await _openEditDialog(src);
                case 'delete':
                  if (src.id != null) {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: Text('删除采集源「${src.name}」'),
                        content: const Text('将删除该采集源配置，且无法恢复。'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.of(ctx).pop(false),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: Theme.of(ctx).colorScheme.error,
                              foregroundColor: Theme.of(ctx).colorScheme.onError,
                            ),
                            onPressed: () => Navigator.of(ctx).pop(true),
                            child: const Text('删除'),
                          ),
                        ],
                      ),
                    );
                    if (ok != true) return;
                    await AppDatabase.instance.deleteCollectSource(src.id!);
                    await _load();
                  }
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'crawl', child: Text('采集')),
              PopupMenuItem(value: 'test', child: Text('测速')),
              PopupMenuItem(value: 'edit', child: Text('编辑')),
              PopupMenuItem(value: 'delete', child: Text('删除')),
            ],
          ),
        ],
      ),
    );
  }
}
