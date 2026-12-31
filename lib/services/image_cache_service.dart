import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 静态图片资源缓存管理（仅管理海报、头像等图片缓存，不涉及动态数据）
class ImageCacheService {
  static const String _cacheDirKey = 'libCachedImageData';

  static Future<Directory?> _resolveCacheDir() async {
    if (kIsWeb) return null;
    try {
      final tempDir = await getTemporaryDirectory();
      return Directory(p.join(tempDir.path, _cacheDirKey));
    } catch (_) {
      return null;
    }
  }

  /// 计算当前磁盘图片缓存占用字节数
  static Future<int> getDiskCacheBytes() async {
    final dir = await _resolveCacheDir();
    if (dir == null || !await dir.exists()) return 0;
    var total = 0;
    try {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          try {
            total += await entity.length();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }

  /// 清空内存与磁盘图片缓存
  static Future<void> clearAll() async {
    try {
      await CachedNetworkImageProvider.defaultCacheManager.emptyCache();
    } catch (_) {}
    try {
      final dir = await _resolveCacheDir();
      if (dir != null && await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB'];
    var value = bytes.toDouble();
    var idx = 0;
    while (value >= 1024 && idx < units.length - 1) {
      value /= 1024;
      idx++;
    }
    if (idx == 0) return '$bytes B';
    return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[idx]}';
  }
}
