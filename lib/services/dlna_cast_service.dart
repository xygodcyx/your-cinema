import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:xml/xml.dart';

import '../core/platform/native_bridge.dart';
import 'local_media_server.dart';

class DlnaDevice {
  const DlnaDevice({
    required this.id,
    required this.name,
    required this.manufacturer,
    required this.locationUrl,
    required this.avTransportControlUrl,
    this.renderingControlUrl,
  });

  final String id;
  final String name;
  final String manufacturer;
  final String locationUrl;
  final String avTransportControlUrl;
  final String? renderingControlUrl;

  String get host => Uri.tryParse(locationUrl)?.host ?? '';
}

class CastPositionInfo {
  const CastPositionInfo({
    required this.position,
    required this.duration,
  });

  final Duration position;
  final Duration duration;
}

/// 纯 Dart UPnP / DLNA 局域网投屏控制器：
/// - 自动申请 Android WifiManager.MulticastLock；
/// - SSDP 组播扫描局域网电视 / 投影仪 / 盒子 / Kodi；
/// - SOAP 协议控制投屏、播放、暂停、停止、拖动进度与音量。
class DlnaCastService extends ChangeNotifier {
  DlnaCastService({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 5),
                receiveTimeout: const Duration(seconds: 6),
                responseType: ResponseType.plain,
              ),
            );

  static const _ssdpAddress = '239.255.255.250';
  static const _ssdpPort = 1900;

  final Dio _dio;

  final Map<String, DlnaDevice> _devicesByLocation = {};
  List<DlnaDevice> get devices => _devicesByLocation.values.toList();

  bool _scanning = false;
  bool get isScanning => _scanning;

  DlnaDevice? _activeDevice;
  DlnaDevice? get activeDevice => _activeDevice;

  bool _isPlaying = false;
  bool get isPlaying => _isPlaying;

  String _statusMessage = '';
  String get statusMessage => _statusMessage;

  CastPositionInfo _positionInfo = const CastPositionInfo(
    position: Duration.zero,
    duration: Duration.zero,
  );
  CastPositionInfo get positionInfo => _positionInfo;

  int _volume = 50;
  int get volume => _volume;

  Timer? _pollTimer;

  Future<void> discover({Duration timeout = const Duration(seconds: 4)}) async {
    if (_scanning) return;
    _scanning = true;
    _statusMessage = '正在搜索局域网设备';
    notifyListeners();

    await NativeBridge.acquireMulticastLock();
    RawDatagramSocket? socket;

    try {
      socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      );
      socket.broadcastEnabled = true;

      final discoveredLocations = <String>{};
      final sub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket?.receive();
        if (dg == null) return;
        final text = utf8.decode(dg.data, allowMalformed: true);
        final loc = parseSsdpLocation(text);
        if (loc != null && discoveredLocations.add(loc)) {
          unawaited(_inspectDevice(loc));
        }
      });

      const targets = [
        'urn:schemas-upnp-org:service:AVTransport:1',
        'urn:schemas-upnp-org:device:MediaRenderer:1',
      ];
      final dest = InternetAddress(_ssdpAddress);

      for (var burst = 0; burst < 2; burst++) {
        for (final st in targets) {
          final packet = 'M-SEARCH * HTTP/1.1\r\n'
              'HOST: $_ssdpAddress:$_ssdpPort\r\n'
              'MAN: "ssdp:discover"\r\n'
              'MX: 2\r\n'
              'ST: $st\r\n'
              '\r\n';
          socket.send(utf8.encode(packet), dest, _ssdpPort);
        }
        await Future<void>.delayed(const Duration(milliseconds: 700));
      }

      await Future<void>.delayed(timeout);
      await sub.cancel();
    } catch (_) {
      _statusMessage = '请确认已连接 Wi-Fi';
    } finally {
      socket?.close();
      await NativeBridge.releaseMulticastLock();
      _scanning = false;
      if (_devicesByLocation.isEmpty && _statusMessage == '正在搜索局域网设备') {
        _statusMessage = '未发现支持 DLNA 的设备';
      } else if (_devicesByLocation.isNotEmpty) {
        _statusMessage = '发现 ${_devicesByLocation.length} 台设备';
      }
      notifyListeners();
    }
  }

  Future<void> _inspectDevice(String locationUrl) async {
    try {
      final resp = await _dio.get<String>(locationUrl);
      final xmlText = resp.data ?? '';
      final device = parseDeviceDescriptionXml(locationUrl, xmlText);
      if (device != null) {
        _devicesByLocation[locationUrl] = device;
        _statusMessage = '发现 ${_devicesByLocation.length} 台设备';
        notifyListeners();
      }
    } catch (_) {}
  }

  /// 投屏在线流或本地离线文件（本地文件自动经由 LocalMediaServer 转为局域网 HTTP 地址）
  Future<bool> castMedia({
    required DlnaDevice device,
    required String mediaUrl,
    required String title,
    bool isLocalFile = false,
  }) async {
    var targetUrl = mediaUrl;
    if (isLocalFile) {
      final lanUrl = await LocalMediaServer.instance.exposeLocalMedia(mediaUrl);
      if (lanUrl == null) {
        _statusMessage = '无法获取局域网地址';
        notifyListeners();
        return false;
      }
      targetUrl = lanUrl;
    }

    _activeDevice = device;
    _statusMessage = '正在连接 ${device.name}';
    notifyListeners();

    try {
      final safeUri = _xmlEscape(targetUrl);
      final metadata = _xmlEscape(_buildDidlMetadata(title, targetUrl));

      final setUriBody = '''
<u:SetAVTransportURI xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
  <InstanceID>0</InstanceID>
  <CurrentURI>$safeUri</CurrentURI>
  <CurrentURIMetaData>$metadata</CurrentURIMetaData>
</u:SetAVTransportURI>''';

      await _sendSoap(
        controlUrl: device.avTransportControlUrl,
        serviceType: 'urn:schemas-upnp-org:service:AVTransport:1',
        action: 'SetAVTransportURI',
        bodyXml: setUriBody,
      );

      await play();
      _startPositionPolling();
      _statusMessage = '已投屏至 ${device.name}';
      notifyListeners();
      return true;
    } catch (_) {
      _statusMessage = '投屏失败，请重试';
      notifyListeners();
      return false;
    }
  }

  Future<void> play() async {
    final dev = _activeDevice;
    if (dev == null) return;
    await _sendSoap(
      controlUrl: dev.avTransportControlUrl,
      serviceType: 'urn:schemas-upnp-org:service:AVTransport:1',
      action: 'Play',
      bodyXml: '''
<u:Play xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
  <InstanceID>0</InstanceID>
  <Speed>1</Speed>
</u:Play>''',
    );
    _isPlaying = true;
    notifyListeners();
  }

  Future<void> pause() async {
    final dev = _activeDevice;
    if (dev == null) return;
    await _sendSoap(
      controlUrl: dev.avTransportControlUrl,
      serviceType: 'urn:schemas-upnp-org:service:AVTransport:1',
      action: 'Pause',
      bodyXml: '''
<u:Pause xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
  <InstanceID>0</InstanceID>
</u:Pause>''',
    );
    _isPlaying = false;
    notifyListeners();
  }

  Future<void> stop() async {
    final dev = _activeDevice;
    _pollTimer?.cancel();
    if (dev == null) return;
    try {
      await _sendSoap(
        controlUrl: dev.avTransportControlUrl,
        serviceType: 'urn:schemas-upnp-org:service:AVTransport:1',
        action: 'Stop',
        bodyXml: '''
<u:Stop xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
  <InstanceID>0</InstanceID>
</u:Stop>''',
      );
    } catch (_) {}
    _isPlaying = false;
    _activeDevice = null;
    _positionInfo = const CastPositionInfo(
      position: Duration.zero,
      duration: Duration.zero,
    );
    _statusMessage = '已断开投屏';
    notifyListeners();
  }

  Future<void> seek(Duration target) async {
    final dev = _activeDevice;
    if (dev == null) return;
    final formatted = formatDlnaDuration(target);
    await _sendSoap(
      controlUrl: dev.avTransportControlUrl,
      serviceType: 'urn:schemas-upnp-org:service:AVTransport:1',
      action: 'Seek',
      bodyXml: '''
<u:Seek xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
  <InstanceID>0</InstanceID>
  <Unit>REL_TIME</Unit>
  <Target>$formatted</Target>
</u:Seek>''',
    );
    _positionInfo = CastPositionInfo(
      position: target,
      duration: _positionInfo.duration,
    );
    notifyListeners();
  }

  Future<void> setVolume(int vol) async {
    final dev = _activeDevice;
    final url = dev?.renderingControlUrl;
    final clamped = vol.clamp(0, 100);
    _volume = clamped;
    notifyListeners();
    if (url == null) return;
    try {
      await _sendSoap(
        controlUrl: url,
        serviceType: 'urn:schemas-upnp-org:service:RenderingControl:1',
        action: 'SetVolume',
        bodyXml: '''
<u:SetVolume xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1">
  <InstanceID>0</InstanceID>
  <Channel>Master</Channel>
  <DesiredVolume>$clamped</DesiredVolume>
</u:SetVolume>''',
      );
    } catch (_) {}
  }

  void _startPositionPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      final dev = _activeDevice;
      if (dev == null) return;
      try {
        final raw = await _sendSoap(
          controlUrl: dev.avTransportControlUrl,
          serviceType: 'urn:schemas-upnp-org:service:AVTransport:1',
          action: 'GetPositionInfo',
          bodyXml: '''
<u:GetPositionInfo xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
  <InstanceID>0</InstanceID>
</u:GetPositionInfo>''',
        );
        final info = parsePositionInfoXml(raw);
        if (info != null) {
          _positionInfo = info;
          notifyListeners();
        }
      } catch (_) {}
    });
  }

  Future<String> _sendSoap({
    required String controlUrl,
    required String serviceType,
    required String action,
    required String bodyXml,
  }) async {
    final envelope = '''<?xml version="1.0" encoding="utf-8"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
  <s:Body>
    $bodyXml
  </s:Body>
</s:Envelope>''';

    final resp = await _dio.post<String>(
      controlUrl,
      data: envelope,
      options: Options(
        headers: {
          'Content-Type': 'text/xml; charset="utf-8"',
          'SOAPACTION': '"$serviceType#$action"',
        },
      ),
    );
    return resp.data ?? '';
  }

  static String? parseSsdpLocation(String rawResponse) {
    for (final line in rawResponse.split('\n')) {
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      final key = line.substring(0, idx).trim().toLowerCase();
      if (key == 'location') {
        final value = line.substring(idx + 1).trim();
        if (value.startsWith('http://') || value.startsWith('https://')) {
          return value;
        }
      }
    }
    return null;
  }

  static DlnaDevice? parseDeviceDescriptionXml(
    String locationUrl,
    String xmlText,
  ) {
    try {
      final doc = XmlDocument.parse(xmlText);
      final baseUri = Uri.parse(locationUrl);

      String? avControl;
      String? renderControl;

      for (final service in doc.findAllElements('service')) {
        final st = service.findElements('serviceType').firstOrNull?.innerText.trim() ?? '';
        final ctrl = service.findElements('controlURL').firstOrNull?.innerText.trim() ?? '';
        if (ctrl.isEmpty) continue;
        final resolved = baseUri.resolve(ctrl).toString();
        if (st.contains('AVTransport')) {
          avControl = resolved;
        } else if (st.contains('RenderingControl')) {
          renderControl = resolved;
        }
      }

      if (avControl == null) return null;

      final friendly =
          doc.findAllElements('friendlyName').firstOrNull?.innerText.trim() ??
              baseUri.host;
      final manufacturer =
          doc.findAllElements('manufacturer').firstOrNull?.innerText.trim() ??
              '';
      final udn =
          doc.findAllElements('UDN').firstOrNull?.innerText.trim() ?? locationUrl;

      return DlnaDevice(
        id: udn,
        name: friendly,
        manufacturer: manufacturer,
        locationUrl: locationUrl,
        avTransportControlUrl: avControl,
        renderingControlUrl: renderControl,
      );
    } catch (_) {
      return null;
    }
  }

  static CastPositionInfo? parsePositionInfoXml(String xmlText) {
    try {
      final doc = XmlDocument.parse(xmlText);
      final rel = doc.findAllElements('RelTime').firstOrNull?.innerText.trim();
      final dur = doc.findAllElements('TrackDuration').firstOrNull?.innerText.trim();
      if (rel == null && dur == null) return null;
      return CastPositionInfo(
        position: parseDlnaDuration(rel ?? '00:00:00'),
        duration: parseDlnaDuration(dur ?? '00:00:00'),
      );
    } catch (_) {
      return null;
    }
  }

  static String formatDlnaDuration(Duration d) {
    final totalSec = d.inSeconds.clamp(0, 359999);
    final h = (totalSec ~/ 3600).toString().padLeft(2, '0');
    final m = ((totalSec % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (totalSec % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  static Duration parseDlnaDuration(String raw) {
    final parts = raw.split(':');
    if (parts.length != 3) return Duration.zero;
    final h = int.tryParse(parts[0]) ?? 0;
    final m = int.tryParse(parts[1]) ?? 0;
    final s = int.tryParse(parts[2].split('.').first) ?? 0;
    return Duration(hours: h, minutes: m, seconds: s);
  }

  static String _buildDidlMetadata(String title, String url) {
    final safeTitle = _xmlEscape(title);
    final safeUrl = _xmlEscape(url);
    return '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">'
        '<item id="0" parentID="-1" restricted="1">'
        '<dc:title>$safeTitle</dc:title>'
        '<upnp:class>object.item.videoItem</upnp:class>'
        '<res protocolInfo="http-get:*:video/*:*">$safeUrl</res>'
        '</item></DIDL-Lite>';
  }

  static String _xmlEscape(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }
}
