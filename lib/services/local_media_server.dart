import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 供局域网共享页面展示的一条离线媒体
class LanShareEntry {
  const LanShareEntry({
    required this.title,
    required this.episodeTitle,
    required this.localPath,
    this.coverUrl = '',
    this.sourceName = '',
  });

  final String title;
  final String episodeTitle;
  final String localPath;
  final String coverUrl;
  final String sourceName;
}

/// 本地局域网 HTTP 媒体服务：
/// - 优先绑定固定端口 8765，被占用时自动回退系统分配的空闲端口，避免端口冲突；
/// - 支持 Range 206 断点拖动，用于将本地已下载的 MP4 或离线 HLS（index.m3u8 + ts）投屏给局域网电视 / 盒子；
/// - 提供 `/` 网页片库与在线播放页，局域网内的电脑 / 手机浏览器可直接输入地址观看。
class LocalMediaServer {
  LocalMediaServer._();
  static final LocalMediaServer instance = LocalMediaServer._();

  HttpServer? _server;
  Future<void>? _starting;
  final Map<String, Directory> _mountedDirs = {};
  final Map<String, File> _mountedFiles = {};
  final Map<String, String> _mountedHlsNames = {};
  final Map<String, String> _virtualPlaylists = {};
  int _virtualSeq = 0;

  /// 由 App 注入的离线媒体列表回调（通常来自 DownloadManager 的已完成任务）
  List<LanShareEntry> Function()? catalogProvider;

  static const int _preferredPort = 8765;
  static const int _maxVirtualPlaylists = 24;

  bool get isRunning => _server != null;
  int? get port => _server?.port;

  Future<void> ensureStarted() async {
    if (_server != null) return;
    final pending = _starting;
    if (pending != null) {
      await pending;
      return;
    }
    final future = _bindAndListen();
    _starting = future;
    try {
      await future;
    } finally {
      if (identical(_starting, future)) _starting = null;
    }
  }

  Future<void> _bindAndListen() async {
    HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.anyIPv4, _preferredPort);
    } catch (_) {
      server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    }
    _server = server;
    server.listen(_handleRequest, onError: (_) {});
  }

  /// 启动共享并返回局域网访问地址；无可用网络接口时返回 null
  Future<String?> startSharing() async {
    await ensureStarted();
    final ip = await getLanIp();
    if (ip == null || _server == null) return null;
    return 'http://$ip:${_server!.port}/';
  }

  Future<void> stopSharing() => stop();

  Future<String?> getLanIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      String? best;
      var bestScore = -1;
      for (final iface in interfaces) {
        final lower = iface.name.toLowerCase();
        // 跳过常见的虚拟网卡 / 隧道，避免返回 docker、VPN 地址给局域网设备
        if (lower.startsWith('lo') ||
            lower.startsWith('docker') ||
            lower.startsWith('veth') ||
            lower.startsWith('br-') ||
            lower.startsWith('virbr') ||
            lower.startsWith('vmnet') ||
            lower.startsWith('utun') ||
            lower.startsWith('tun') ||
            lower.startsWith('tap') ||
            lower.startsWith('tailscale')) {
          continue;
        }
        var score = 0;
        if (lower.contains('wlan') ||
            lower.contains('wifi') ||
            lower.contains('wi-fi') ||
            lower.startsWith('en') ||
            lower.startsWith('eth')) {
          score += 20;
        }
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (ip.startsWith('127.') || ip.startsWith('169.254.')) continue;
          var ipScore = score;
          if (ip.startsWith('192.168.')) {
            ipScore += 10;
          } else if (ip.startsWith('10.')) {
            ipScore += 8;
          } else if (RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(ip)) {
            ipScore += 6;
          } else {
            ipScore += 2;
          }
          if (ipScore > bestScore) {
            bestScore = ipScore;
            best = ip;
          }
        }
      }
      return best;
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

    final token = _registerPath(localPath);
    final name = Uri.encodeComponent(p.basename(localPath));
    final route = _isPlaylist(localPath) ? 'hls' : 'file';
    return 'http://$ip:${_server!.port}/$route/$token/$name';
  }

  bool _isPlaylist(String path) => path.toLowerCase().endsWith('.m3u8');

  String _registerPath(String localPath) {
    final token = localPath.hashCode.abs().toRadixString(16);
    final file = File(localPath);
    if (_isPlaylist(localPath)) {
      _mountedFiles.remove(token);
      _mountedDirs[token] = file.parent;
      _mountedHlsNames[token] = p.basename(localPath);
    } else {
      _mountedDirs.remove(token);
      _mountedHlsNames.remove(token);
      _mountedFiles[token] = file;
    }
    return token;
  }

  String _mediaUrlForToken(String token) {
    final file = _mountedFiles[token];
    if (file != null) {
      return '/file/$token/${Uri.encodeComponent(p.basename(file.path))}';
    }
    final hlsName = _mountedHlsNames[token];
    if (hlsName != null) {
      return '/hls/$token/${Uri.encodeComponent(hlsName)}';
    }
    return '';
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      req.response.headers.set('Access-Control-Allow-Origin', '*');
      final segments = req.uri.pathSegments;
      if (segments.isEmpty || segments[0] == 'index.html') {
        await _serveIndex(req);
        return;
      }
      if (segments.length == 1 && segments[0] == 'favicon.ico') {
        req.response.statusCode = HttpStatus.noContent;
        await req.response.close();
        return;
      }
      if (segments.length >= 2 && segments[0] == 'watch') {
        await _serveWatch(req, segments[1]);
        return;
      }
      if ((segments.length == 1 && segments[0] == 'api') ||
          (segments.length >= 2 &&
              segments[0] == 'api' &&
              segments[1] == 'list')) {
        await _serveApiList(req);
        return;
      }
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
        final rawRel = segments.sublist(2).join('/').replaceAll('\\', '/');
        final normalizedRel = p.posix.normalize(rawRel);
        if (normalizedRel.isEmpty ||
            normalizedRel == '..' ||
            normalizedRel.startsWith('../') ||
            normalizedRel.startsWith('/')) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        final target = File(
          p.joinAll([dir.path, ...normalizedRel.split('/')]),
        );
        if (!p.isWithin(p.normalize(dir.path), p.normalize(target.path))) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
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

  Iterable<LanShareEntry> _catalogEntries() {
    List<LanShareEntry> items;
    try {
      items = catalogProvider?.call() ?? const [];
    } catch (_) {
      items = const [];
    }
    return items;
  }

  String _htmlEscape(String text) => const HtmlEscape().convert(text);

  Future<void> _serveApiList(HttpRequest req) async {
    final groups = <String, List<Map<String, String>>>{};
    for (final item in _catalogEntries()) {
      final token = _registerPath(item.localPath);
      groups.putIfAbsent(item.title, () => []).add({
        'episode': item.episodeTitle,
        'title': item.title,
        'token': token,
        'url': _mediaUrlForToken(token),
        'watch': '/watch/$token',
      });
    }
    final payload = {
      for (final e in groups.entries) e.key: e.value,
    };
    final bytes = utf8.encode(jsonEncode(payload));
    req.response.statusCode = HttpStatus.ok;
    req.response.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/json; charset=utf-8',
    );
    req.response.headers.contentLength = bytes.length;
    if (req.method != 'HEAD') req.response.add(bytes);
    await req.response.close();
  }

  Future<void> _serveIndex(HttpRequest req) async {
    final entries = _catalogEntries().toList(growable: false);
    final groups = <String, List<LanShareEntry>>{};
    for (final item in entries) {
      groups.putIfAbsent(item.title, () => []).add(item);
    }
    final sb = StringBuffer();
    sb.write('<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">');
    sb.write(
      '<meta name="viewport" content="width=device-width,initial-scale=1">',
    );
    sb.write('<title>我的片库 - 局域网共享</title>');
    sb.write(_baseCss);
    sb.write('</head><body><header><h1>我的片库</h1>');
    sb.write(
      '<p class="sub">局域网离线媒体 - 共 ${entries.length} 个视频</p></header>',
    );
    if (groups.isEmpty) {
      sb.write('<p class="empty">暂无已下载完成的离线视频</p>');
    } else {
      sb.write('<main>');
      for (final entry in groups.entries) {
        sb.write(
          '<section class="group"><h2>${_htmlEscape(entry.key)}</h2>'
          '<div class="eps">',
        );
        for (final item in entry.value) {
          final token = _registerPath(item.localPath);
          final label = item.episodeTitle.trim().isNotEmpty
              ? item.episodeTitle.trim()
              : '播放';
          sb.write(
            '<a class="ep" href="/watch/$token">${_htmlEscape(label)}</a>',
          );
        }
        sb.write('</div></section>');
      }
      sb.write('</main>');
    }
    sb.write('</body></html>');
    await _serveHtml(req, sb.toString());
  }

  Future<void> _serveWatch(HttpRequest req, String token) async {
    final entries = _catalogEntries().toList(growable: false);
    LanShareEntry? entry;
    for (final e in entries) {
      if (_registerPath(e.localPath) == token) {
        entry = e;
        break;
      }
    }
    final url = _mediaUrlForToken(token);
    if (url.isEmpty || !_safeToken(token)) {
      await _serveNotFoundHtml(req);
      return;
    }
    final episodeTitle = entry?.episodeTitle.trim() ?? '';
    final title = entry != null
        ? '${entry.title}${episodeTitle.isEmpty ? '' : ' - $episodeTitle'}'
        : '播放';
    final isHls = url.startsWith('/hls/');
    final safeUrl = _htmlEscape(url);
    final sb = StringBuffer();
    sb.write('<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">');
    sb.write(
      '<meta name="viewport" content="width=device-width,initial-scale=1">',
    );
    sb.write('<title>${_htmlEscape(title)}</title>');
    sb.write(_baseCss);
    sb.write('</head><body><header><a class="back" href="/">← 返回片库</a>');
    sb.write('<h1>${_htmlEscape(title)}</h1></header><main class="player">');
    if (isHls) {
      final jsUrl = jsonEncode(url);
      sb.write(
        '<video id="player" controls autoplay playsinline preload="metadata" '
        'src="$safeUrl"></video>',
      );
      sb.write(
        '<script src="https://cdn.jsdelivr.net/npm/hls.js@1/dist/hls.min.js">'
        '</script>',
      );
      sb.write('<script>(function(){');
      sb.write('var v=document.getElementById("player");var s=$jsUrl;');
      sb.write(
        'if(v.canPlayType("application/vnd.apple.mpegurl")){return;}',
      );
      sb.write(
        'if(window.Hls&&Hls.isSupported()){v.removeAttribute("src");'
        'v.load();var h=new Hls();h.loadSource(s);h.attachMedia(v);}',
      );
      sb.write('})();</script>');
      sb.write(
        '<p class="sub">若当前浏览器无法播放 HLS，请使用 Safari 打开或直接访问 '
        '<a href="$safeUrl">m3u8 地址</a>。</p>',
      );
    } else {
      sb.write(
        '<video controls autoplay playsinline preload="metadata" '
        'src="$safeUrl"></video>',
      );
    }
    sb.write('</main></body></html>');
    await _serveHtml(req, sb.toString());
  }

  bool _safeToken(String token) =>
      token.isNotEmpty && RegExp(r'^[0-9a-f]+$').hasMatch(token);

  Future<void> _serveNotFoundHtml(HttpRequest req) async {
    final bytes = utf8.encode(
      '<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width,initial-scale=1">'
      '<title>未找到</title></head>'
      '<body><p>该视频不存在或已被删除。</p><p><a href="/">返回片库</a></p>'
      '</body></html>',
    );
    req.response.statusCode = HttpStatus.notFound;
    req.response.headers.set(
      HttpHeaders.contentTypeHeader,
      'text/html; charset=utf-8',
    );
    req.response.headers.contentLength = bytes.length;
    if (req.method != 'HEAD') req.response.add(bytes);
    await req.response.close();
  }

  Future<void> _serveHtml(HttpRequest req, String html) async {
    final bytes = utf8.encode(html);
    req.response.statusCode = HttpStatus.ok;
    req.response.headers.set(
      HttpHeaders.contentTypeHeader,
      'text/html; charset=utf-8',
    );
    req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    req.response.headers.contentLength = bytes.length;
    if (req.method != 'HEAD') req.response.add(bytes);
    await req.response.close();
  }

  static const String _baseCss = '''
<style>
*{box-sizing:border-box}
body{margin:0;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif;background:#101114;color:#eaeaf0}
header{padding:20px 16px 8px;max-width:980px;margin:0 auto}
h1{margin:0 0 4px;font-size:22px}
.sub{margin:0;color:#9aa0ac;font-size:13px}
.empty{max-width:980px;margin:40px auto;text-align:center;color:#9aa0ac}
main{max-width:980px;margin:0 auto;padding:8px 16px 40px}
.group{margin-top:18px;background:#181a20;border-radius:12px;padding:14px}
.group h2{margin:0 0 10px;font-size:16px}
.eps{display:flex;flex-wrap:wrap;gap:8px}
.ep{display:inline-block;padding:8px 12px;border-radius:8px;background:#262a33;color:#eaeaf0;text-decoration:none;font-size:13px}
.ep:hover{background:#323846}
.back{color:#8ab4ff;text-decoration:none;font-size:13px}
.player video{width:100%;max-height:78vh;background:#000;border-radius:10px;margin-top:12px}
</style>
''';

  Future<void> _serveFile(HttpRequest req, File file) async {
    if (!await file.exists()) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    final totalLen = await file.length();
    final ext = p.extension(file.path).toLowerCase();
    final mime = switch (ext) {
      '.m3u8' => 'application/vnd.apple.mpegurl; charset=utf-8',
      '.ts' => 'video/mp2t',
      '.mp4' || '.m4s' => 'video/mp4',
      '.mkv' => 'video/x-matroska',
      '.key' || '.bin' => 'application/octet-stream',
      _ => 'application/octet-stream',
    };

    final isHead = req.method == 'HEAD';
    req.response.headers.set(HttpHeaders.contentTypeHeader, mime);
    req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (ext == '.m3u8') {
      req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    }

    final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
    if (totalLen > 0 &&
        rangeHeader != null &&
        rangeHeader.startsWith('bytes=')) {
      final rangeSpec = rangeHeader.substring(6).split(',').first.trim();
      final parts = rangeSpec.split('-');
      int? start;
      int? end;
      if (parts.length == 2) {
        if (parts[0].isEmpty && parts[1].isNotEmpty) {
          // 后缀范围：bytes=-500 表示最后 500 字节
          final suffixLen = int.tryParse(parts[1]);
          if (suffixLen != null && suffixLen > 0) {
            start = totalLen - suffixLen;
            if (start < 0) start = 0;
            end = totalLen - 1;
          }
        } else {
          start = int.tryParse(parts[0]);
          if (parts[1].isNotEmpty) {
            end = int.tryParse(parts[1]);
          } else {
            end = totalLen - 1;
          }
        }
      }
      if (start == null ||
          start < 0 ||
          start >= totalLen ||
          (end != null && end < start)) {
        req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$totalLen',
        );
        await req.response.close();
        return;
      }
      final safeEnd = (end ?? totalLen - 1).clamp(start, totalLen - 1);
      final chunkLen = safeEnd - start + 1;

      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$safeEnd/$totalLen',
      );
      req.response.headers.contentLength = chunkLen;
      if (!isHead) {
        await req.response.addStream(file.openRead(start, safeEnd + 1));
      }
      await req.response.close();
      return;
    }

    req.response.statusCode = HttpStatus.ok;
    req.response.headers.contentLength = totalLen;
    if (!isHead && totalLen > 0) {
      await req.response.addStream(file.openRead());
    }
    await req.response.close();
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    await server?.close(force: true);
    _mountedDirs.clear();
    _mountedFiles.clear();
    _mountedHlsNames.clear();
    _virtualPlaylists.clear();
    _virtualSeq = 0;
  }
}
