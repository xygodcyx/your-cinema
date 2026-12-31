import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../services/dlna_cast_service.dart';
import '../../services/local_media_server.dart';
import 'app_snack_bar.dart';
import 'loading_progress_bar.dart';

class CastSheet extends StatefulWidget {
  const CastSheet({
    super.key,
    required this.title,
    required this.mediaUrl,
    this.isLocalFile = false,
  });

  final String title;
  final String mediaUrl;
  final bool isLocalFile;

  static Future<void> show(
    BuildContext context, {
    required String title,
    required String mediaUrl,
    bool isLocalFile = false,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => CastSheet(
        title: title,
        mediaUrl: mediaUrl,
        isLocalFile: isLocalFile,
      ),
    );
  }

  @override
  State<CastSheet> createState() => _CastSheetState();
}

class _CastSheetState extends State<CastSheet> {
  String? _lanUrl;
  bool _initializingScan = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<DlnaCastService>().discover().whenComplete(() {
        if (mounted) setState(() => _initializingScan = false);
      });
      if (mounted) setState(() => _initializingScan = false);
      _prepareLanLink();
    });
  }

  Future<void> _prepareLanLink() async {
    if (widget.isLocalFile) {
      final url = await LocalMediaServer.instance.exposeLocalMedia(
        widget.mediaUrl,
      );
      if (mounted) setState(() => _lanUrl = url);
    } else {
      if (mounted) setState(() => _lanUrl = widget.mediaUrl);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cast = context.watch<DlnaCastService>();
    final cs = Theme.of(context).colorScheme;
    final active = cast.activeDevice;

    final isScanning = cast.isScanning || _initializingScan;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.cast_rounded, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '局域网投屏',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ),
              if (isScanning)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                TextButton.icon(
                  onPressed: () => cast.discover(),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('扫描'),
                ),
            ],
          ),
          if (isScanning)
            const LoadingProgressBar(
              label: '扫描局域网设备',
              padding: EdgeInsets.only(top: 6, bottom: 2),
            ),
          if (cast.statusMessage.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              cast.statusMessage,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
            ),
          ],
          const SizedBox(height: 12),
          if (active != null) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: cs.primaryContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: cs.primary.withValues(alpha: 0.3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(Icons.tv_rounded, size: 18, color: cs.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          active.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      TextButton(
                        onPressed: () => cast.stop(),
                        child: const Text('断开'),
                      ),
                    ],
                  ),
                  if (cast.positionInfo.duration.inSeconds > 0) ...[
                    Slider(
                      value: cast.positionInfo.position.inSeconds
                          .clamp(0, cast.positionInfo.duration.inSeconds)
                          .toDouble(),
                      max: cast.positionInfo.duration.inSeconds.toDouble(),
                      onChangeEnd: (v) =>
                          cast.seek(Duration(seconds: v.round())),
                      onChanged: (_) {},
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          DlnaCastService.formatDlnaDuration(
                            cast.positionInfo.position,
                          ),
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                        Text(
                          DlnaCastService.formatDlnaDuration(
                            cast.positionInfo.duration,
                          ),
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      IconButton.filledTonal(
                        onPressed: () => cast.setVolume(cast.volume - 10),
                        icon: const Icon(Icons.volume_down_rounded),
                      ),
                      IconButton.filled(
                        onPressed: () =>
                            cast.isPlaying ? cast.pause() : cast.play(),
                        icon: Icon(
                          cast.isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                      ),
                      IconButton.filledTonal(
                        onPressed: () => cast.setVolume(cast.volume + 10),
                        icon: const Icon(Icons.volume_up_rounded),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: cast.devices.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Center(
                      child: Text(
                        isScanning ? '正在查找附近电视设备' : '暂无可用设备',
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                    ),
                  )
                : ListView.separated(
                    shrinkWrap: true,
                    itemCount: cast.devices.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, index) {
                      final dev = cast.devices[index];
                      final isSelected = active?.id == dev.id;
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.tv_rounded,
                          color: isSelected ? cs.primary : cs.onSurfaceVariant,
                        ),
                        title: Text(
                          dev.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          dev.host,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        trailing: FilledButton.tonal(
                          onPressed: () => cast.castMedia(
                            device: dev,
                            mediaUrl: widget.mediaUrl,
                            title: widget.title,
                            isLocalFile: widget.isLocalFile,
                          ),
                          child: Text(isSelected ? '重投' : '投屏'),
                        ),
                      );
                    },
                  ),
          ),
          if (_lanUrl != null) ...[
            const Divider(height: 20),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _lanUrl!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: _lanUrl!));
                    if (!context.mounted) return;
                    AppSnackBar.show(context, '已复制播放链接');
                  },
                  child: const Text('复制地址'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
