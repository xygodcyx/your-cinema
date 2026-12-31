import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/platform/native_bridge.dart';
import '../../services/app_update_service.dart';
import 'loading_progress_bar.dart';

/// 更新提示弹窗：支持 Shorebird 热更新重启生效与 GitHub Release 整包下载安装
class UpdateDialog extends StatelessWidget {
  const UpdateDialog({
    super.key,
    this.allowIgnore = true,
  });

  final bool allowIgnore;

  static bool _showing = false;

  static Future<void> show(
    BuildContext context, {
    bool allowIgnore = true,
  }) async {
    if (_showing) return;
    _showing = true;
    try {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: false,
        barrierLabel: '更新提示',
        barrierColor: Colors.black54,
        transitionDuration: const Duration(milliseconds: 200),
        pageBuilder: (_, _, _) => UpdateDialog(allowIgnore: allowIgnore),
        transitionBuilder: (_, anim, _, child) {
          final curved = CurvedAnimation(
            parent: anim,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
              child: child,
            ),
          );
        },
      );
    } finally {
      _showing = false;
    }
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 MB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final svc = context.watch<AppUpdateService>();
    final rel = svc.latestRelease;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    if (svc.hasHotPatchReady && !svc.hasUpdate) {
      return _buildHotPatchDialog(context, svc, cs, tt);
    }

    if (rel == null) {
      return const SizedBox.shrink();
    }

    final asset = svc.matchedAsset;
    final hasReady = svc.hasReadyInstaller;
    final sizeText = asset?.formattedSize ?? '';
    final detailText = svc.totalBytes > 0
        ? '${_formatBytes(svc.downloadedBytes)} / ${_formatBytes(svc.totalBytes)}'
        : (svc.downloadedBytes > 0 ? _formatBytes(svc.downloadedBytes) : null);

    return PopScope(
      canPop: !svc.downloading && !svc.restarting,
      child: AlertDialog(
        titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
        contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '发现新版本',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                ),
                if (sizeText.isNotEmpty)
                  Text(
                    sizeText,
                    style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: cs.primaryContainer,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                'v${svc.currentVersion} → ${rel.tagName}',
                style: tt.labelMedium?.copyWith(
                  color: cs.onPrimaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  child: SingleChildScrollView(
                    child: _ReleaseNotesBody(notes: rel.notes),
                  ),
                ),
              ),
              if (svc.downloading) ...[
                const SizedBox(height: 12),
                LoadingProgressBar(
                  label: '下载安装包',
                  progress: svc.totalBytes > 0 ? svc.downloadProgress : null,
                  detail: detailText,
                  padding: EdgeInsets.zero,
                ),
              ],
              if (svc.errorMessage.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  svc.errorMessage,
                  style: tt.bodySmall?.copyWith(
                    color: svc.waitingInstallPermission
                        ? cs.primary
                        : cs.error,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: svc.downloading
            ? [
                TextButton(
                  onPressed: svc.cancelDownload,
                  child: const Text('取消下载'),
                ),
              ]
            : [
                if (allowIgnore && !svc.restarting)
                  TextButton(
                    onPressed: () async {
                      await svc.ignoreVersion(rel.version);
                      if (context.mounted) Navigator.of(context).pop();
                    },
                    child: const Text('忽略此版'),
                  ),
                if (!svc.restarting)
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('稍后'),
                  ),
                if (svc.errorMessage.isNotEmpty &&
                    !svc.waitingInstallPermission &&
                    !svc.restarting)
                  OutlinedButton(
                    onPressed: () => NativeBridge.openUrl(rel.htmlUrl),
                    child: const Text('发布页'),
                  ),
                FilledButton(
                  onPressed: svc.restarting
                      ? null
                      : () async {
                          final res = await svc.downloadAndInstall();
                          if (res.ok &&
                              res.status != 'restarting' &&
                              context.mounted) {
                            Navigator.of(context).pop();
                          }
                        },
                  child: Text(
                    svc.restarting
                        ? '正在重启'
                        : (hasReady
                            ? (svc.waitingInstallPermission ? '继续安装' : '立即安装')
                            : (asset != null ? '立即更新' : '前往下载')),
                  ),
                ),
              ],
      ),
    );
  }

  Widget _buildHotPatchDialog(
    BuildContext context,
    AppUpdateService svc,
    ColorScheme cs,
    TextTheme tt,
  ) {
    final badgeText = svc.nextPatchNumber != null
        ? 'v${svc.currentVersion} · 补丁 #${svc.nextPatchNumber}'
        : 'v${svc.currentVersion}';

    return PopScope(
      canPop: !svc.restarting,
      child: AlertDialog(
        titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
        contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '热更新已就绪',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: cs.primaryContainer,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                badgeText,
                style: tt.labelMedium?.copyWith(
                  color: cs.onPrimaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 320,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '重启后生效',
                style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
              if (svc.errorMessage.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  svc.errorMessage,
                  style: tt.bodySmall?.copyWith(color: cs.error),
                ),
              ],
            ],
          ),
        ),
        actions: [
          if (!svc.restarting)
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('稍后'),
            ),
          FilledButton(
            onPressed: svc.restarting
                ? null
                : () async {
                    await svc.restartToApplyHotPatch();
                  },
            child: Text(svc.restarting ? '正在重启' : '立即重启'),
          ),
        ],
      ),
    );
  }
}

class _ReleaseNotesBody extends StatelessWidget {
  const _ReleaseNotesBody({required this.notes});

  final String notes;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final lines = notes
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .where(
          (l) =>
              !l.startsWith('完整提交对比:') && !l.startsWith('**Full Changelog**'),
        )
        .toList();

    if (lines.isEmpty) {
      return Text(
        '包含最新功能优化与问题修复',
        style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < lines.length; i++) ...[
          if (i > 0) const SizedBox(height: 5),
          _buildLine(lines[i], cs, tt),
        ],
      ],
    );
  }

  Widget _buildLine(String line, ColorScheme cs, TextTheme tt) {
    if (line.startsWith('#')) {
      final heading = line.replaceFirst(RegExp(r'^#+\s*'), '');
      return Text(
        heading,
        style: tt.labelLarge?.copyWith(
          fontWeight: FontWeight.w700,
          color: cs.onSurface,
        ),
      );
    }

    if (line.startsWith('- ') || line.startsWith('* ')) {
      final text = line.substring(2).trim();
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6, right: 7),
            child: Container(
              width: 4,
              height: 4,
              decoration: BoxDecoration(
                color: cs.primary,
                shape: BoxShape.circle,
              ),
            ),
          ),
          Expanded(
            child: Text(
              text,
              style: tt.bodySmall?.copyWith(
                color: cs.onSurface,
                height: 1.45,
              ),
            ),
          ),
        ],
      );
    }

    return Text(
      line,
      style: tt.bodySmall?.copyWith(
        color: cs.onSurfaceVariant,
        height: 1.45,
      ),
    );
  }
}
