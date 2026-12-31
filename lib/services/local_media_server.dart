import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 本地局域网 HTTP 媒体服务：
/// - 绑定系统自动分配的空闲端口（port 0），避免端口冲突；
/// - 支持 Range 206 断点拖动，用于将本地已下载的 MP4 或离线 HLS（index.m3u8 + ts）投屏给局域网电视 / 盒子。
class LocalMediaServer {
  LocalMediaServer._();
  static final LocalMediaServer instance = LocalMediaServer._();

  HttpServer? _server;
  final Map<String, Directory> _mountedDirs = {};
  final Map<String, File> _mountedFiles = {};
  final Map<String, String> _virtualPlaylists = {};
  int _virtualSeq = 0;

  static const int _maxVirtualPlaylists = 24;

  bool get isRunning => _server != null;
  int? get port => _server?.port;

  Future<void> ensureStarted() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _server!.listen(_handleRequest, onError: (_) {});
  }

  Future<String?> getLanIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      String? fallback;
      for (final iface in interfaces) {
        final lower = iface.name.toLowerCase();
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (ip.startsWith('127.') || ip.startsWith('169.254.')) continue;
          if (lower.contains('wlan') ||
              lower.contains('wifi') ||
              lower.startsWith('en')) {
            return ip;
          }
          if (ip.startsWith('192.168.') || ip.startsWith('10.')) {
            fallback ??= ip;
          } else {
            fallback ??= ip;
          }
        }
      }
      return fallback;
    } catch (_) {
      return null;
    }
  }

  /// 注册一个内存中的纯净 HLS 播放列表，返回本机回环地址供播放器直接流式拉取远端正片切片
  Future<String> registerVirtualPlaylist(String content) async {
    await ensureStarted();
    final id =
        '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}_${++_virtualSeq}';
    _virtualPlaylists[id] = content;
    while (_virtualPlaylists.length > _maxVirtualPlaylists) {
      _virtualPlaylists.remove(_virtualPlaylists.keys.first);
    }
    return 'http://127.0.0.1:${_server!.port}/virtual/$id.m3u8';
  }

  /// 将本地文件（MP4 或目录内的 index.m3u8）暴露为局域网 HTTP URL
  Future<String?> exposeLocalMedia(String localPath) async {
    final file = File(localPath);
    if (!await file.exists()) return null;
    await ensureStarted();
    final ip = await getLanIp();
    if (ip == null || _server == null) return null;

    final token = localPath.hashCode.abs().toRadixString(16);
    if (localPath.toLowerCase().endsWith('.m3u8')) {
      _mountedDirs[token] = file.parent;
      final name = Uri.encodeComponent(p.basename(localPath));
      return 'http://$ip:${_server!.port}/hls/$token/$name';
    } else {
      _mountedFiles[token] = file;
      final name = Uri.encodeComponent(p.basename(localPath));
      return 'http://$ip:${_server!.port}/file/$token/$name';
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      req.response.headers.set('Access-Control-Allow-Origin', '*');
      final segments = req.uri.pathSegments;
      if (segments.length == 2 && segments[0] == 'virtual') {
        final name = segments[1];
        final id =
            name.endsWith('.m3u8') ? name.substring(0, name.length - 5) : name;
        final content = _virtualPlaylists[id];
        if (content == null) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        final bytes = utf8.encode(content);
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/vnd.apple.mpegurl; charset=utf-8',
        );
        req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        req.response.headers.contentLength = bytes.length;
        if (req.method != 'HEAD') {
          req.response.add(bytes);
        }
        await req.response.close();
        return;
      }

      if (segments.length >= 3 && segments[0] == 'hls') {
        final dir = _mountedDirs[segments[1]];
        if (dir == null) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        final relName = p.basename(Uri.decodeComponent(segments.sublist(2).join('/')));
        final target = File(p.join(dir.path, relName));
        await _serveFile(req, target);
        return;
      }

      if (segments.length >= 2 && segments[0] == 'file') {
        final target = _mountedFiles[segments[1]];
        if (target == null) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        await _serveFile(req, target);
        return;
      }

      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _serveFile(HttpRequest req, File file) async {
    if (!await file.exists()) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    final totalLen = await file.length();
    final ext = p.extension(file.path).toLowerCase();
    final mime = switch (ext) {
      '.m3u8' => 'application/vnd.apple.mpegurl',
      '.ts' => 'video/mp2t',
      '.mp4' || '.m4s' => 'video/mp4',
      '.mkv' => 'video/x-matroska',
      '.key' || '.bin' => 'application/octet-stream',
      _ => 'application/octet-stream',
    };

    req.response.headers.set(HttpHeaders.contentTypeHeader, mime);
    req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');

    final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
    if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
      final rangeSpec = rangeHeader.substring(6).split(',').first.trim();
      final parts = rangeSpec.split('-');
      final start = int.tryParse(parts[0]) ?? 0;
      final end = (parts.length > 1 && parts[1].isNotEmpty)
          ? (int.tryParse(parts[1]) ?? totalLen - 1)
          : totalLen - 1;
      final safeStart = start.clamp(0, totalLen - 1);
      final safeEnd = end.clamp(safeStart, totalLen - 1);
      final chunkLen = safeEnd - safeStart + 1;

      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $safeStart-$safeEnd/$totalLen',
      );
      req.response.headers.contentLength = chunkLen;
      await req.response.addStream(file.openRead(safeStart, safeEnd + 1));
      await req.response.close();
      return;
    }

    req.response.statusCode = HttpStatus.ok;
    req.response.headers.contentLength = totalLen;
    if (req.method != 'HEAD') {
      await req.response.addStream(file.openRead());
    }
    await req.response.close();
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }
}
