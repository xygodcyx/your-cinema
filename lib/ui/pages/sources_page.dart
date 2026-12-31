import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/theme_controller.dart';
import '../../data/db/app_database.dart';
import '../../data/models/media_models.dart';
import '../../data/models/source_models.dart';
import '../../services/crawler_service.dart';
import '../../services/maccms_client.dart';
import '../widgets/about_disclaimer_sheet.dart';

class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key, this.isActive = true});

  final bool isActive;

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  final MacCmsClient _client = MacCmsClient();
  List<CollectSource> _sources = const [];
  LibraryStats? _stats;
  bool _testingAll = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant SourcesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _load();
    }
  }

  Future<void> _load() async {
    final db = AppDatabase.instance;
    await db.ensureDefaultSourcesSeeded();
    final list = await db.getCollectSources();
    final stats = await db.getLibraryStats();
    if (!mounted) return;
    setState(() {
      _sources = list;
      _stats = stats;
    });
  }

  Future<void> _testSingle(CollectSource src) async {
    final res = await _client.testSource(src);
    if (src.id != null) {
      await AppDatabase.instance.updateCollectSourceStatus(
        id: src.id!,
        latencyMs: res.ok ? res.latencyMs : null,
        lastStatus: res.message,
      );
    }
    await _load();
  }

  Future<void> _testAll() async {
    if (_testingAll) return;
    setState(() => _testingAll = true);
    await Future.wait(_sources.where((s) => s.enabled).map(_testSingle));
    if (mounted) setState(() => _testingAll = false);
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
          title: Text(existing == null ? '添加资源站' : '编辑资源站'),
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
                  labelText: '接口地址',
                  hintText: 'https://.../api.php/provide/vod/',
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: format,
                      decoration: const InputDecoration(labelText: '协议'),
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
        title: const Text('导入源 (JSON)'),
        content: TextField(
          controller: ctrl,
          maxLines: 7,
          decoration: const InputDecoration(
            hintText: '[{"name":"示例","apiUrl":"https://.../api.php/provide/vod/"}]',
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已导入 $added 个资源站')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('JSON 格式无效')),
      );
    }
  }

  Future<void> _exportSources() async {
    final jsonText = const JsonEncoder.withIndent('  ')
        .convert(_sources.map((s) => s.toExportJson()).toList());
    await Clipboard.setData(ClipboardData(text: jsonText));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制 JSON 到剪贴板')),
    );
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
                singleSource == null
                    ? '自定义采集'
                    : '采集 · ${singleSource.name}',
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: kwCtrl,
                decoration: const InputDecoration(
                  labelText: '关键词（可选）',
                ),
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
                      label: Text(entry.$2),
                      selected: recentHours == entry.$1,
                      onSelected: (_) =>
                          setSheetState(() => recentHours = entry.$1),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  for (final pages in const [3, 5, 15, 30])
                    ChoiceChip(
                      label: Text('每源 $pages 页'),
                      selected: maxPages == pages,
                      onSelected: (_) => setSheetState(() => maxPages = pages),
                    ),
                ],
              ),
              const SizedBox(height: 16),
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
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final crawler = context.watch<SourceCrawlerService>();
    final themeCtrl = context.watch<ThemeController>();
    final crawlState = crawler.state;

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 48,
        title: const Text('源站'),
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
            icon: const Icon(Icons.add_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        children: [
          if (crawlState.running || crawlState.statusText.isNotEmpty) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            crawlState.statusText,
                            style: tt.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (crawlState.running)
                          TextButton(
                            onPressed: crawler.cancel,
                            child: const Text('停止'),
                          ),
                      ],
                    ),
                    if (crawlState.running) ...[
                      const SizedBox(height: 8),
                      LinearProgressIndicator(
                        value: crawlState.totalPages > 0
                            ? crawlState.progress
                            : null,
                        minHeight: 3,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (_sources.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  children: [
                    Text(
                      '暂无自定义资源站',
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.tonal(
                      onPressed: () => _openEditDialog(),
                      child: const Text('添加资源站'),
                    ),
                  ],
                ),
              ),
            )
          else
            for (final src in _sources) ...[
              Card(
                child: ListTile(
                  contentPadding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
                  title: Row(
                    children: [
                      Flexible(
                        child: Text(
                          src.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (src.lastStatus.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          src.lastStatus,
                          style: tt.labelSmall?.copyWith(
                            color: src.latencyMs != null
                                ? cs.primary
                                : cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                  subtitle: Text(
                    src.apiUrl,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Switch(
                        value: src.enabled,
                        onChanged: (v) async {
                          if (src.id == null) return;
                          await AppDatabase.instance
                              .toggleCollectSource(src.id!, v);
                          await _load();
                        },
                      ),
                      PopupMenuButton<String>(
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
                                await AppDatabase.instance
                                    .deleteCollectSource(src.id!);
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
                ),
              ),
              const SizedBox(height: 8),
            ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _openImportDialog,
                icon: const Icon(Icons.file_download_outlined, size: 18),
                label: const Text('导入 JSON'),
              ),
              OutlinedButton.icon(
                onPressed: _exportSources,
                icon: const Icon(Icons.file_upload_outlined, size: 18),
                label: const Text('导出 JSON'),
              ),
              OutlinedButton(
                onPressed: () async {
                  for (final s in PresetSources.defaults()) {
                    await AppDatabase.instance.upsertCollectSource(s);
                  }
                  await _load();
                },
                child: const Text('恢复示例源'),
              ),
            ],
          ),
          const Divider(height: 32),
          Text(
            '外观',
            style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          SegmentedButton<ThemeMode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: ThemeMode.system, label: Text('跟随系统')),
              ButtonSegment(value: ThemeMode.light, label: Text('浅色')),
              ButtonSegment(value: ThemeMode.dark, label: Text('深色')),
            ],
            selected: {themeCtrl.mode},
            onSelectionChanged: (set) => themeCtrl.setMode(set.first),
          ),
          const Divider(height: 32),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '本地数据库',
                      style: tt.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _stats == null
                          ? '读取中'
                          : '影片 ${_stats!.videoCount} · 线路 ${_stats!.sourceLineCount} · 榜单 ${_stats!.chartItemCount} · 离线 ${_stats!.downloadCount}',
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () async {
                  await AppDatabase.instance.clearVideosCache();
                  await _load();
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('已清空本地片库缓存')),
                  );
                },
                child: const Text('清空片库'),
              ),
            ],
          ),
          const Divider(height: 28),
          Card(
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              dense: true,
              leading: const Icon(Icons.gavel_outlined, size: 20),
              title: const Text(
                '开源说明与免责声明',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: const Text('MIT · github.com/xygodcyx/your-cinema'),
              trailing: const Icon(Icons.chevron_right_rounded, size: 18),
              onTap: () => AboutDisclaimerSheet.show(context),
            ),
          ),
        ],
      ),
    );
  }
}
