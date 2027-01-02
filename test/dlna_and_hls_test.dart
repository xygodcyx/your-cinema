import 'package:flutter_test/flutter_test.dart';
import 'package:your_cinema/data/models/media_models.dart';
import 'package:your_cinema/services/dlna_cast_service.dart';
import 'package:your_cinema/services/download_manager.dart';

void main() {
  group('DLNA UPnP parsing & formatting', () {
    test('parseSsdpLocation extracts LOCATION header case-insensitively', () {
      const resp = 'HTTP/1.1 200 OK\r\n'
          'CACHE-CONTROL: max-age=1800\r\n'
          'LOCATION: http://192.168.1.50:49152/description.xml\r\n'
          'ST: urn:schemas-upnp-org:service:AVTransport:1\r\n';
      expect(
        DlnaCastService.parseSsdpLocation(resp),
        'http://192.168.1.50:49152/description.xml',
      );
    });

    test('parseDeviceDescriptionXml resolves AVTransport & RenderingControl', () {
      const xml = '''
      <?xml version="1.0"?>
      <root xmlns="urn:schemas-upnp-org:device-1-0">
        <device>
          <friendlyName>客厅电视</friendlyName>
          <manufacturer>Xiaomi</manufacturer>
          <UDN>uuid:tv-001</UDN>
          <serviceList>
            <service>
              <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
              <controlURL>/upnp/control/AVTransport1</controlURL>
            </service>
            <service>
              <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
              <controlURL>/upnp/control/RenderingControl1</controlURL>
            </service>
          </serviceList>
        </device>
      </root>''';
      final dev = DlnaCastService.parseDeviceDescriptionXml(
        'http://192.168.1.50:49152/desc.xml',
        xml,
      );
      expect(dev, isNotNull);
      expect(dev!.name, '客厅电视');
      expect(
        dev.avTransportControlUrl,
        'http://192.168.1.50:49152/upnp/control/AVTransport1',
      );
      expect(
        dev.renderingControlUrl,
        'http://192.168.1.50:49152/upnp/control/RenderingControl1',
      );
    });

    test('DLNA duration format & parse roundtrip', () {
      const d = Duration(hours: 1, minutes: 23, seconds: 45);
      final formatted = DlnaCastService.formatDlnaDuration(d);
      expect(formatted, '01:23:45');
      expect(DlnaCastService.parseDlnaDuration(formatted), d);
    });
  });

  group('HLS playlist parser & offline rewriter', () {
    test('detects master playlist and picks highest bandwidth variant', () {
      const master = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360
low/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2800000,RESOLUTION=1920x1080
high/index.m3u8
''';
      final parsed = HlsPlaylistParser.parse(
        master,
        Uri.parse('https://cdn.example.com/movie/master.m3u8'),
      );
      expect(parsed.isMaster, isTrue);
      expect(
        parsed.bestVariantUrl,
        'https://cdn.example.com/movie/high/index.m3u8',
      );
    });

    test('parses media segments, AES key, and rewrites to local filenames', () {
      const media = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-KEY:METHOD=AES-128,URI="enc.key"
#EXTINF:5.0,
0001.ts
#EXTINF:5.0,
0002.ts
#EXT-X-ENDLIST
''';
      final base = Uri.parse('https://cdn.example.com/hls/index.m3u8');
      final parsed = HlsPlaylistParser.parse(media, base);
      expect(parsed.isMaster, isFalse);
      expect(parsed.segmentUrls.length, 2);
      expect(parsed.keyUrls, {'https://cdn.example.com/hls/enc.key'});

      final rewritten = HlsPlaylistParser.rewriteToLocal(
        lines: parsed.mediaLines,
        baseUri: base,
        segmentFileMap: {
          'https://cdn.example.com/hls/0001.ts': 'seg_00000.ts',
          'https://cdn.example.com/hls/0002.ts': 'seg_00001.ts',
        },
        keyFileMap: {
          'https://cdn.example.com/hls/enc.key': 'key_0.bin',
        },
      );
      expect(rewritten, contains('URI="key_0.bin"'));
      expect(rewritten, contains('seg_00000.ts'));
      expect(rewritten, contains('seg_00001.ts'));
    });
  });

  group('Download grouping & natural episode sorting', () {
    DownloadTask mkTask(
      String key,
      String title,
      String ep,
      String source,
      DownloadStatus status,
      double progress,
      int updatedAt, {
      int? createdAt,
    }) {
      return DownloadTask(
        taskKey: key,
        videoTitle: title,
        episodeTitle: ep,
        sourceName: source,
        sourceUrl: 'https://cdn.example/$key.m3u8',
        mediaFormat: 'hls',
        localPath: '/tmp/$key/index.m3u8',
        status: status,
        progress: progress,
        createdAt: createdAt ?? updatedAt,
        updatedAt: updatedAt,
      );
    }

    test('merges same video episodes into one group sorted naturally by episode number', () {
      final groups = DownloadManager.groupTasks([
        mkTask('k10', '美顺与长生', '第10集', '红牛资源', DownloadStatus.queued, 0.0, 100, createdAt: 100),
        mkTask('k2', '美顺与长生', '第2集', '红牛资源', DownloadStatus.downloading, 0.5, 500, createdAt: 100),
        mkTask('k1', '美顺与长生', '第1集', '红牛资源', DownloadStatus.completed, 1.0, 300, createdAt: 100),
        mkTask('k8', '美顺与长生', '第8集', '红牛资源', DownloadStatus.queued, 0.0, 200, createdAt: 100),
        mkTask('m1', '沙丘3', '正片', '金鹰资源', DownloadStatus.completed, 1.0, 400, createdAt: 50),
      ]);

      expect(groups.length, 2);
      // 美顺与长生首次添加时间 100 晚于沙丘3 的 50，排第一
      expect(groups.first.videoTitle, '美顺与长生');
      expect(groups.first.sourceName, '红牛资源');
      expect(
        groups.first.tasks.map((e) => e.episodeTitle).toList(),
        equals(['第1集', '第2集', '第8集', '第10集']),
      );
      expect(groups.first.completedCount, 1);
      expect(groups.first.overallProgress, closeTo(1.5 / 4.0, 0.001));
      expect(groups.last.videoTitle, '沙丘3');
    });

    test('卡片顺序固定按首次添加时间，新集更新或下载进度变化不会重排', () {
      final groups = DownloadManager.groupTasks([
        mkTask('a1', '长连载', '第1集', '红牛资源', DownloadStatus.completed, 1.0, 100, createdAt: 100),
        // 新下载的续集更新时间远晚于其他影片，但整组仍按首次添加时间 100 排序
        mkTask('a2', '长连载', '第2集', '红牛资源', DownloadStatus.downloading, 0.5, 900, createdAt: 900),
        mkTask('b1', '新番', '第1集', '金鹰资源', DownloadStatus.completed, 1.0, 300, createdAt: 300),
      ]);

      expect(groups.map((g) => g.videoTitle).toList(), ['新番', '长连载']);
      expect(groups.last.firstAddedAt, 100);
      // 追片续更只追加新集，不替换已下载的旧集
      expect(
        groups.last.tasks.map((e) => e.episodeTitle).toList(),
        equals(['第1集', '第2集']),
      );
    });
  });
}
