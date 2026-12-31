import 'package:material_ui/material_ui.dart';

import '../../data/models/community_models.dart';
import '../../services/hls_ad_cleaner.dart';
import 'ad_segment_preview_dialog.dart';
import 'danmaku_overlay.dart';

/// 独立弹幕设置面板（竖屏为底部弹窗，横屏全屏为右侧滑出抽屉）
class DanmakuSettingsPanel extends StatefulWidget {
  const DanmakuSettingsPanel({
    super.key,
    required this.settings,
    required this.bundle,
    required this.loading,
    required this.onChanged,
    required this.onRefresh,
    this.offsetSeconds = 0,
    this.onOffsetChanged,
    this.episodeOffset = 0,
    this.onEpisodeOffsetChanged,
    this.showEpisodeOffset = false,
    this.autoSkipAds = true,
    this.onAutoSkipAdsChanged,
    this.hlsCleanResult,
    this.onInspectAdSegment,
    this.showAdSkipOption = false,
    this.darkOverlay = false,
    this.onClose,
  });

  final DanmakuSettings settings;
  final DanmakuBundle? bundle;
  final bool loading;
  final ValueChanged<DanmakuSettings> onChanged;
  final VoidCallback onRefresh;
  final int offsetSeconds;
  final ValueChanged<int>? onOffsetChanged;
  final int episodeOffset;
  final ValueChanged<int>? onEpisodeOffsetChanged;
  final bool showEpisodeOffset;
  final bool autoSkipAds;
  final ValueChanged<bool>? onAutoSkipAdsChanged;
  final HlsCleanResult? hlsCleanResult;
  final ValueChanged<HlsDetectedAd>? onInspectAdSegment;
  final bool showAdSkipOption;
  final bool darkOverlay;
  final VoidCallback? onClose;

  static String formatOffsetLabel(int seconds) {
    if (seconds == 0) return '已同步';
    if (seconds > 0) return '推迟 ${seconds}s';
    return '提前 ${-seconds}s';
  }

  static String formatEpisodeOffsetLabel(int offset) {
    if (offset == 0) return '自动';
    if (offset > 0) return '+$offset集';
    return '$offset集';
  }

  @override
  State<DanmakuSettingsPanel> createState() => _DanmakuSettingsPanelState();
}

class _DanmakuSettingsPanelState extends State<DanmakuSettingsPanel> {
  static const _areas = <(double, String)>[
    (0.25, '1/4屏'),
    (0.5, '半屏'),
    (0.75, '3/4屏'),
    (1.0, '全屏'),
  ];

  static const _scales = <(double, String)>[
    (0.85, '小'),
    (1.0, '中'),
    (1.2, '大'),
  ];

  static const _offsetSteps = <(int, String)>[
    (-5, '提前5s'),
    (-1, '提前1s'),
    (1, '推迟1s'),
    (5, '推迟5s'),
  ];

  static const _episodeOffsetSteps = <(int, String)>[
    (-5, '-5集'),
    (-1, '-1集'),
    (1, '+1集'),
    (5, '+5集'),
  ];

  bool _adListExpanded = false;

  String? _buildAdSummarySubtitle() {
    final res = widget.hlsCleanResult;
    if (res == null) return null;
    final filtered = res.removedAdCount;
    final restored = res.restoredAdCount;
    final sec = res.totalRemovedSeconds;

    if (filtered > 0 && restored > 0) {
      return widget.autoSkipAds
          ? '已过滤 $filtered 段 · 已恢复 $restored 段'
          : '广告 $filtered 段 · 已恢复 $restored 段';
    }
    if (filtered > 0) {
      return widget.autoSkipAds
          ? '已过滤 $filtered 段共 ${sec}s'
          : '已对齐 $filtered 段广告时长';
    }
    if (restored > 0) {
      return '已恢复 $restored 段正片';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final darkOverlay = widget.darkOverlay;
    final settings = widget.settings;
    final bundle = widget.bundle;
    final loading = widget.loading;
    final offsetSeconds = widget.offsetSeconds;
    final episodeOffset = widget.episodeOffset;
    final autoSkipAds = widget.autoSkipAds;
    final hlsCleanResult = widget.hlsCleanResult;
    final detectedAds = hlsCleanResult?.detectedAds ?? const <HlsDetectedAd>[];
    final canExpandAdList = detectedAds.isNotEmpty;
    final isAdListExpanded = _adListExpanded && canExpandAdList;
    final adSubtitle = _buildAdSummarySubtitle();

    final fg = darkOverlay ? Colors.white : cs.onSurface;
    final muted = darkOverlay ? Colors.white70 : cs.onSurfaceVariant;
    final chipBg = darkOverlay
        ? Colors.white.withValues(alpha: 0.12)
        : cs.surfaceContainerHigh;
    final activeBg = darkOverlay ? Colors.white : cs.primary;
    final activeFg = darkOverlay ? Colors.black : cs.onPrimary;
    final dividerColor = darkOverlay
        ? Colors.white.withValues(alpha: 0.12)
        : cs.outlineVariant.withValues(alpha: 0.6);

    final totalCount = bundle?.totalCount ?? 0;
    final sourcesText = bundle?.sourcesSummary ?? '';
    final matchedLabel = bundle?.matchedEpisodeLabel.trim() ?? '';
    final metaLine = [
      if (matchedLabel.isNotEmpty) matchedLabel,
      if (sourcesText.isNotEmpty) sourcesText,
    ].join(' · ');

    Widget buildChoiceRow<T>({
      required String label,
      required List<(T, String)> options,
      required bool Function(T) isSelected,
      required ValueChanged<T> onPick,
    }) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: tt.labelMedium?.copyWith(
              color: muted,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              for (var i = 0; i < options.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(
                  child: Material(
                    color: isSelected(options[i].$1) ? activeBg : chipBg,
                    borderRadius: BorderRadius.circular(8),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => onPick(options[i].$1),
                      child: Container(
                        height: 36,
                        alignment: Alignment.center,
                        child: Text(
                          options[i].$2,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: isSelected(options[i].$1) ? activeFg : fg,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      );
    }

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16,
        darkOverlay ? 14 : 0,
        16,
        darkOverlay ? 16 : 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                '弹幕设置',
                style: tt.titleMedium?.copyWith(
                  color: fg,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              Switch(
                value: settings.enabled,
                onChanged: (v) =>
                    widget.onChanged(settings.copyWith(enabled: v)),
              ),
              if (widget.onClose != null) ...[
                const SizedBox(width: 4),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  color: muted,
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          buildChoiceRow<double>(
            label: '显示区域',
            options: _areas,
            isSelected: (v) => (settings.areaFraction - v).abs() < 0.05,
            onPick: (v) => widget.onChanged(
              settings.copyWith(enabled: true, areaFraction: v),
            ),
          ),
          const SizedBox(height: 14),
          buildChoiceRow<double>(
            label: '字号大小',
            options: _scales,
            isSelected: (v) => (settings.fontScale - v).abs() < 0.05,
            onPick: (v) => widget.onChanged(
              settings.copyWith(enabled: true, fontScale: v),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Text(
                '不透明度',
                style: tt.labelMedium?.copyWith(
                  color: muted,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Text(
                '${(settings.opacity * 100).round()}%',
                style: tt.labelMedium?.copyWith(
                  color: fg,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              activeTrackColor: activeBg,
              inactiveTrackColor: chipBg,
              thumbColor: activeBg,
            ),
            child: Slider(
              value: settings.opacity.clamp(0.3, 1.0),
              min: 0.3,
              max: 1.0,
              onChanged: (v) => widget.onChanged(
                settings.copyWith(enabled: true, opacity: v),
              ),
            ),
          ),
          if (widget.onOffsetChanged != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Text(
                  '时间校准',
                  style: tt.labelMedium?.copyWith(
                    color: muted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                Text(
                  DanmakuSettingsPanel.formatOffsetLabel(offsetSeconds),
                  style: tt.labelMedium?.copyWith(
                    color: offsetSeconds == 0
                        ? muted
                        : (darkOverlay ? Colors.white : cs.primary),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (offsetSeconds != 0) ...[
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: () => widget.onOffsetChanged!(0),
                    child: Text(
                      '重置',
                      style: tt.labelMedium?.copyWith(
                        color: darkOverlay ? Colors.white70 : cs.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                for (var i = 0; i < _offsetSteps.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(
                    child: Material(
                      color: chipBg,
                      borderRadius: BorderRadius.circular(8),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => widget.onOffsetChanged!(
                          (offsetSeconds + _offsetSteps[i].$1).clamp(-300, 300),
                        ),
                        child: Container(
                          height: 34,
                          alignment: Alignment.center,
                          child: Text(
                            _offsetSteps[i].$2,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: fg,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
          if ((widget.showEpisodeOffset || episodeOffset != 0) &&
              widget.onEpisodeOffsetChanged != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Text(
                  '集数校准',
                  style: tt.labelMedium?.copyWith(
                    color: muted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                Text(
                  DanmakuSettingsPanel.formatEpisodeOffsetLabel(episodeOffset),
                  style: tt.labelMedium?.copyWith(
                    color: episodeOffset == 0
                        ? muted
                        : (darkOverlay ? Colors.white : cs.primary),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (episodeOffset != 0) ...[
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: () => widget.onEpisodeOffsetChanged!(0),
                    child: Text(
                      '重置',
                      style: tt.labelMedium?.copyWith(
                        color: darkOverlay ? Colors.white70 : cs.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                for (var i = 0; i < _episodeOffsetSteps.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(
                    child: Material(
                      color: chipBg,
                      borderRadius: BorderRadius.circular(8),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => widget.onEpisodeOffsetChanged!(
                          (episodeOffset + _episodeOffsetSteps[i].$1)
                              .clamp(-500, 500),
                        ),
                        child: Container(
                          height: 34,
                          alignment: Alignment.center,
                          child: Text(
                            _episodeOffsetSteps[i].$2,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: fg,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
          if (widget.showAdSkipOption && widget.onAutoSkipAdsChanged != null) ...[
            const SizedBox(height: 12),
            Container(
              decoration: BoxDecoration(
                color: chipBg,
                borderRadius: BorderRadius.circular(10),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            onTap: canExpandAdList
                                ? () => setState(
                                      () => _adListExpanded = !_adListExpanded,
                                    )
                                : null,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        '自动跳过广告',
                                        style: tt.labelMedium?.copyWith(
                                          color: fg,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      if (canExpandAdList) ...[
                                        const SizedBox(width: 4),
                                        AnimatedRotation(
                                          turns: isAdListExpanded ? 0.5 : 0.0,
                                          duration: const Duration(
                                            milliseconds: 160,
                                          ),
                                          child: Icon(
                                            Icons.keyboard_arrow_down_rounded,
                                            size: 18,
                                            color: muted,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  if (adSubtitle != null) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      adSubtitle,
                                      style: tt.labelSmall?.copyWith(
                                        color: muted,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Switch(
                          value: autoSkipAds,
                          onChanged: widget.onAutoSkipAdsChanged,
                        ),
                      ),
                    ],
                  ),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topCenter,
                    child: isAdListExpanded
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Divider(height: 1, color: dividerColor),
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxHeight: 220,
                                ),
                                child: ListView.separated(
                                  shrinkWrap: true,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 4,
                                  ),
                                  itemCount: detectedAds.length,
                                  separatorBuilder: (_, _) => Divider(
                                    height: 1,
                                    indent: 38,
                                    color: dividerColor.withValues(alpha: 0.55),
                                  ),
                                  itemBuilder: (_, idx) {
                                    final ad = detectedAds[idx];
                                    final statusText = ad.isAd
                                        ? (autoSkipAds ? '已过滤' : '广告')
                                        : '已恢复';
                                    final badgeBg = ad.isAd
                                        ? (darkOverlay
                                            ? Colors.white.withValues(
                                                alpha: 0.16,
                                              )
                                            : cs.primaryContainer)
                                        : (darkOverlay
                                            ? Colors.white.withValues(
                                                alpha: 0.07,
                                              )
                                            : cs.surfaceContainerLowest);
                                    final badgeFg = ad.isAd
                                        ? (darkOverlay
                                            ? Colors.white
                                            : cs.onPrimaryContainer)
                                        : muted;
                                    return Material(
                                      type: MaterialType.transparency,
                                      child: InkWell(
                                        onTap: widget.onInspectAdSegment == null
                                            ? null
                                            : () => widget
                                                .onInspectAdSegment!(ad),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 8,
                                          ),
                                          child: Row(
                                            children: [
                                              Icon(
                                                Icons
                                                    .play_circle_outline_rounded,
                                                size: 18,
                                                color: muted,
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      AdSegmentPreviewDialog
                                                          .formatTimeRange(
                                                        ad.startMs,
                                                        ad.endMs,
                                                      ),
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        fontSize: 12.5,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: fg,
                                                        fontFeatures: const [
                                                          FontFeature
                                                              .tabularFigures(),
                                                        ],
                                                      ),
                                                    ),
                                                    const SizedBox(height: 1),
                                                    Text(
                                                      '片段 ${ad.index + 1} · ${ad.durationSeconds}s',
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: tt.labelSmall
                                                          ?.copyWith(
                                                        color: muted,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 7,
                                                  vertical: 3,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: badgeBg,
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                  border: ad.isAd
                                                      ? null
                                                      : Border.all(
                                                          color: dividerColor,
                                                        ),
                                                ),
                                                child: Text(
                                                  statusText,
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w600,
                                                    color: badgeFg,
                                                  ),
                                                ),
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
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: chipBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        loading ? '正在聚合弹幕' : '已加载 $totalCount 条弹幕',
                        style: tt.labelMedium?.copyWith(
                          color: fg,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (metaLine.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          metaLine,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.labelSmall?.copyWith(color: muted),
                        ),
                      ],
                    ],
                  ),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: darkOverlay ? Colors.white : cs.primary,
                  ),
                  onPressed: loading ? null : widget.onRefresh,
                  icon: loading
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: darkOverlay ? Colors.white : cs.primary,
                          ),
                        )
                      : const Icon(Icons.refresh_rounded, size: 16),
                  label: Text(loading ? '加载中' : '重新获取'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
