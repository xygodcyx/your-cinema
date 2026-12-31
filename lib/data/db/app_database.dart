import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../models/ad_filter_models.dart';
import '../models/chart_models.dart';
import '../models/community_models.dart';
import '../models/media_models.dart';
import '../models/platform_models.dart';
import '../models/source_models.dart';
import '../models/video_models.dart';

class AppDatabase {
  AppDatabase._();
  static final AppDatabase instance = AppDatabase._();

  static const _dbName = 'your_cinema.db';
  static const _dbVersion = 7;

  Database? _db;
  Future<Database>? _opening;
  String? _testingDbPath;

  @visibleForTesting
  Future<void> useTestingDatabasePath(String path) async {
    _opening = null;
    await _db?.close();
    _db = null;
    _testingDbPath = path;
  }

  @visibleForTesting
  Future<void> closeForTesting() async {
    _opening = null;
    await _db?.close();
    _db = null;
    _testingDbPath = null;
  }

  Future<Database> get database {
    final existing = _db;
    if (existing != null && existing.isOpen) return Future.value(existing);
    return _opening ??= _openDatabase().then((db) {
      _db = db;
      return db;
    }).whenComplete(() {
      _opening = null;
    });
  }

  Future<Database> _openDatabase() async {
    final String dbPath;
    if (_testingDbPath != null) {
      dbPath = _testingDbPath!;
    } else {
      final String dbDir;
      if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
        final supportDir = await getApplicationSupportDirectory();
        await supportDir.create(recursive: true);
        dbDir = supportDir.path;
      } else {
        dbDir = await getDatabasesPath();
      }
      dbPath = p.join(dbDir, _dbName);
    }
    return openDatabase(
      dbPath,
      version: _dbVersion,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
        if (dbPath != inMemoryDatabasePath) {
          await db.rawQuery('PRAGMA journal_mode = WAL');
        }
      },
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE videos (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        normalized_key TEXT NOT NULL UNIQUE,
        title TEXT NOT NULL,
        subtitle TEXT NOT NULL DEFAULT '',
        cover_url TEXT NOT NULL DEFAULT '',
        type_name TEXT NOT NULL DEFAULT '',
        year TEXT NOT NULL DEFAULT '',
        release_date TEXT NOT NULL DEFAULT '',
        area TEXT NOT NULL DEFAULT '',
        director TEXT NOT NULL DEFAULT '',
        actors TEXT NOT NULL DEFAULT '',
        remarks TEXT NOT NULL DEFAULT '',
        score TEXT NOT NULL DEFAULT '',
        douban_id TEXT NOT NULL DEFAULT '',
        tags TEXT NOT NULL DEFAULT '',
        summary TEXT NOT NULL DEFAULT '',
        primary_source_name TEXT NOT NULL DEFAULT '',
        in_library INTEGER NOT NULL DEFAULT 1,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX idx_videos_title ON videos(title)');
    await db.execute('CREATE INDEX idx_videos_updated ON videos(updated_at DESC)');
    await db.execute('CREATE INDEX idx_videos_douban ON videos(douban_id)');
    await db.execute('CREATE INDEX idx_videos_in_lib ON videos(in_library, updated_at DESC)');

    await db.execute('''
      CREATE TABLE video_sources (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        video_id INTEGER NOT NULL,
        source_id INTEGER,
        source_name TEXT NOT NULL,
        play_from TEXT NOT NULL,
        play_url_raw TEXT NOT NULL,
        down_url_raw TEXT NOT NULL DEFAULT '',
        remote_vod_id TEXT NOT NULL DEFAULT '',
        speed_latency_ms INTEGER,
        speed_kbps INTEGER,
        speed_grade TEXT NOT NULL DEFAULT '',
        speed_tested_at INTEGER,
        updated_at INTEGER NOT NULL,
        UNIQUE(video_id, source_name, play_from),
        FOREIGN KEY (video_id) REFERENCES videos(id) ON DELETE CASCADE
      )
    ''');
    await db.execute('CREATE INDEX idx_vs_video ON video_sources(video_id)');
    await db.execute('CREATE INDEX idx_vs_source ON video_sources(source_name)');

    await db.execute('''
      CREATE TABLE collect_sources (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        api_url TEXT NOT NULL UNIQUE,
        format TEXT NOT NULL DEFAULT 'auto',
        enabled INTEGER NOT NULL DEFAULT 1,
        priority INTEGER NOT NULL DEFAULT 5,
        latency_ms INTEGER,
        last_status TEXT NOT NULL DEFAULT '',
        last_sync_at INTEGER,
        created_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE chart_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        chart_key TEXT NOT NULL,
        rank INTEGER NOT NULL,
        douban_id TEXT NOT NULL DEFAULT '',
        title TEXT NOT NULL,
        cover_url TEXT NOT NULL DEFAULT '',
        score TEXT NOT NULL DEFAULT '',
        year TEXT NOT NULL DEFAULT '',
        release_date TEXT NOT NULL DEFAULT '',
        region TEXT NOT NULL DEFAULT '',
        genres TEXT NOT NULL DEFAULT '',
        director TEXT NOT NULL DEFAULT '',
        actors TEXT NOT NULL DEFAULT '',
        quote TEXT NOT NULL DEFAULT '',
        media_type TEXT NOT NULL DEFAULT 'movie',
        updated_at INTEGER NOT NULL,
        UNIQUE(chart_key, title)
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_chart_key_rank ON chart_items(chart_key, rank ASC)',
    );

    await db.execute('''
      CREATE TABLE watch_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        video_id INTEGER NOT NULL UNIQUE,
        video_title TEXT NOT NULL,
        cover_url TEXT NOT NULL DEFAULT '',
        source_name TEXT NOT NULL DEFAULT '',
        episode_index INTEGER NOT NULL DEFAULT 0,
        episode_title TEXT NOT NULL DEFAULT '',
        play_url TEXT NOT NULL DEFAULT '',
        position_ms INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        watched_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_watch_at ON watch_history(watched_at DESC)',
    );

    await db.execute('''
      CREATE TABLE favorites (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        unique_key TEXT NOT NULL UNIQUE,
        video_id INTEGER,
        douban_id TEXT NOT NULL DEFAULT '',
        title TEXT NOT NULL,
        cover_url TEXT NOT NULL DEFAULT '',
        score TEXT NOT NULL DEFAULT '',
        year TEXT NOT NULL DEFAULT '',
        director TEXT NOT NULL DEFAULT '',
        actors TEXT NOT NULL DEFAULT '',
        added_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE search_history (
        keyword TEXT PRIMARY KEY,
        searched_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE downloads (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        task_key TEXT NOT NULL UNIQUE,
        video_id INTEGER,
        video_title TEXT NOT NULL,
        cover_url TEXT NOT NULL DEFAULT '',
        episode_title TEXT NOT NULL,
        source_name TEXT NOT NULL,
        source_url TEXT NOT NULL,
        media_format TEXT NOT NULL DEFAULT 'mp4',
        local_path TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT 'queued',
        progress REAL NOT NULL DEFAULT 0,
        downloaded_bytes INTEGER NOT NULL DEFAULT 0,
        total_bytes INTEGER NOT NULL DEFAULT 0,
        completed_segments INTEGER NOT NULL DEFAULT 0,
        total_segments INTEGER NOT NULL DEFAULT 0,
        error_message TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_downloads_updated ON downloads(updated_at DESC)',
    );

    await _createPlatformTables(db);
    await _createCommunityTables(db);
    await _createSeriesSubscriptionTable(db);
    await _createHlsAdFilterTable(db);
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('ALTER TABLE video_sources ADD COLUMN speed_latency_ms INTEGER');
      await db.execute('ALTER TABLE video_sources ADD COLUMN speed_kbps INTEGER');
      await db.execute("ALTER TABLE video_sources ADD COLUMN speed_grade TEXT NOT NULL DEFAULT ''");
      await db.execute('ALTER TABLE video_sources ADD COLUMN speed_tested_at INTEGER');
      await _createPlatformTables(db);
    }
    if (oldVersion < 3) {
      await db.execute('ALTER TABLE videos ADD COLUMN in_library INTEGER NOT NULL DEFAULT 1');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_videos_in_lib ON videos(in_library, updated_at DESC)');
    }
    if (oldVersion < 4) {
      await _createCommunityTables(db);
    }
    if (oldVersion < 5) {
      await db.execute("ALTER TABLE video_comments ADD COLUMN kind TEXT NOT NULL DEFAULT 'short'");
      await db.execute("ALTER TABLE video_comments ADD COLUMN title TEXT NOT NULL DEFAULT ''");
      await db.execute("ALTER TABLE video_comments ADD COLUMN external_id TEXT NOT NULL DEFAULT ''");
    }
    if (oldVersion < 6) {
      await _createSeriesSubscriptionTable(db);
    }
    if (oldVersion < 7) {
      await _createHlsAdFilterTable(db);
    }
  }

  Future<void> _createHlsAdFilterTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS hls_ad_filter_rules (
        rule_key TEXT PRIMARY KEY,
        video_key TEXT NOT NULL,
        video_title TEXT NOT NULL DEFAULT '',
        source_key TEXT NOT NULL,
        source_name TEXT NOT NULL DEFAULT '',
        play_from TEXT NOT NULL DEFAULT '',
        episode_key TEXT NOT NULL DEFAULT '',
        episode_title TEXT NOT NULL DEFAULT '',
        media_url_key TEXT NOT NULL DEFAULT '',
        overrides_json TEXT NOT NULL DEFAULT '{}',
        segments_json TEXT NOT NULL DEFAULT '[]',
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_ad_rule_video_source ON hls_ad_filter_rules(video_key, source_key)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_ad_rule_media_url ON hls_ad_filter_rules(media_url_key)',
    );
  }

  Future<void> _createSeriesSubscriptionTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS series_subscriptions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        group_key TEXT NOT NULL UNIQUE,
        video_id INTEGER,
        video_title TEXT NOT NULL,
        cover_url TEXT NOT NULL DEFAULT '',
        source_name TEXT NOT NULL,
        play_from TEXT NOT NULL DEFAULT '',
        source_api_url TEXT NOT NULL DEFAULT '',
        remote_vod_id TEXT NOT NULL DEFAULT '',
        last_episode_count INTEGER NOT NULL DEFAULT 0,
        last_episode_title TEXT NOT NULL DEFAULT '',
        known_episode_titles TEXT NOT NULL DEFAULT '',
        remarks TEXT NOT NULL DEFAULT '',
        enabled INTEGER NOT NULL DEFAULT 1,
        completed INTEGER NOT NULL DEFAULT 0,
        last_checked_at INTEGER NOT NULL DEFAULT 0,
        last_updated_at INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_series_sub_updated ON series_subscriptions(last_updated_at DESC)',
    );
  }

  Future<void> _createCommunityTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS video_comments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        video_key TEXT NOT NULL,
        source TEXT NOT NULL,
        author TEXT NOT NULL,
        avatar_url TEXT NOT NULL DEFAULT '',
        rating_stars INTEGER NOT NULL DEFAULT 0,
        content TEXT NOT NULL,
        likes INTEGER NOT NULL DEFAULT 0,
        created_text TEXT NOT NULL DEFAULT '',
        kind TEXT NOT NULL DEFAULT 'short',
        title TEXT NOT NULL DEFAULT '',
        external_id TEXT NOT NULL DEFAULT '',
        fetched_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_vc_key_likes ON video_comments(video_key, likes DESC)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS danmaku_cache (
        cache_key TEXT PRIMARY KEY,
        video_key TEXT NOT NULL,
        episode_index INTEGER NOT NULL DEFAULT 0,
        total_count INTEGER NOT NULL DEFAULT 0,
        sources_summary TEXT NOT NULL DEFAULT '',
        payload BLOB NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_dm_video ON danmaku_cache(video_key)',
    );
  }

  Future<void> _createPlatformTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS platform_accounts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        platform TEXT NOT NULL,
        identifier TEXT NOT NULL,
        display_name TEXT NOT NULL DEFAULT '',
        token TEXT NOT NULL DEFAULT '',
        include_doing INTEGER NOT NULL DEFAULT 0,
        auto_sync INTEGER NOT NULL DEFAULT 1,
        enabled INTEGER NOT NULL DEFAULT 1,
        last_sync_at INTEGER,
        last_status TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        UNIQUE(platform, identifier)
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS platform_sync_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        account_id INTEGER NOT NULL,
        platform TEXT NOT NULL,
        external_id TEXT NOT NULL,
        title TEXT NOT NULL,
        original_title TEXT NOT NULL DEFAULT '',
        year TEXT NOT NULL DEFAULT '',
        release_date TEXT NOT NULL DEFAULT '',
        cover_url TEXT NOT NULL DEFAULT '',
        score TEXT NOT NULL DEFAULT '',
        director TEXT NOT NULL DEFAULT '',
        actors TEXT NOT NULL DEFAULT '',
        genres TEXT NOT NULL DEFAULT '',
        media_type TEXT NOT NULL DEFAULT 'movie',
        sync_status TEXT NOT NULL DEFAULT 'pending',
        matched_video_id INTEGER,
        fastest_source_name TEXT NOT NULL DEFAULT '',
        fastest_latency_ms INTEGER,
        fastest_speed_kbps INTEGER,
        added_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        UNIQUE(account_id, external_id),
        FOREIGN KEY (account_id) REFERENCES platform_accounts(id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_psi_updated ON platform_sync_items(updated_at DESC)',
    );
  }

  // ==================== Collect Sources ====================

  Future<void> ensureDefaultSourcesSeeded() async {
    final db = await database;
    // 以 api_url 唯一键增量补齐新增内置示例源，不覆盖用户已修改或停用的源
    final batch = db.batch();
    for (final src in PresetSources.defaults()) {
      batch.insert(
        'collect_sources',
        src.toMap(),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<List<CollectSource>> getCollectSources({bool onlyEnabled = false}) async {
    final db = await database;
    final rows = await db.query(
      'collect_sources',
      where: onlyEnabled ? 'enabled = 1' : null,
      orderBy: 'priority DESC, id ASC',
    );
    return rows.map(CollectSource.fromMap).toList();
  }

  Future<int> upsertCollectSource(CollectSource source) async {
    final db = await database;
    if (source.id != null) {
      await db.update(
        'collect_sources',
        source.toMap(),
        where: 'id = ?',
        whereArgs: [source.id],
      );
      return source.id!;
    }
    final existing = await db.query(
      'collect_sources',
      columns: ['id'],
      where: 'api_url = ?',
      whereArgs: [source.apiUrl],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      final id = existing.first['id'] as int;
      await db.update(
        'collect_sources',
        source.copyWith(id: id).toMap(),
        where: 'id = ?',
        whereArgs: [id],
      );
      return id;
    }
    return db.insert('collect_sources', source.toMap());
  }

  Future<void> updateCollectSourceStatus({
    required int id,
    int? latencyMs,
    String? lastStatus,
    int? lastSyncAt,
  }) async {
    final db = await database;
    final data = <String, Object?>{};
    if (latencyMs != null) data['latency_ms'] = latencyMs;
    if (lastStatus != null) data['last_status'] = lastStatus;
    if (lastSyncAt != null) data['last_sync_at'] = lastSyncAt;
    if (data.isEmpty) return;
    await db.update('collect_sources', data, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> toggleCollectSource(int id, bool enabled) async {
    final db = await database;
    await db.update(
      'collect_sources',
      {'enabled': enabled ? 1 : 0},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> deleteCollectSource(int id) async {
    final db = await database;
    await db.delete('collect_sources', where: 'id = ?', whereArgs: [id]);
  }

  // ==================== Videos & Sources (即搜即存) ====================

  static String _pickRicher(String incoming, String existing) {
    final a = incoming.trim();
    final b = existing.trim();
    if (a.isEmpty) return b;
    if (b.isEmpty) return a;
    if (a == '0.0' || a == '0') return b;
    if (b == '0.0' || b == '0') return a;
    return a.length >= b.length ? a : b;
  }

  Future<VideoItem> upsertVideoWithSources(
    VideoItem incoming,
    List<VideoSourceLine> lines, {
    bool? inLibrary,
  }) async {
    final db = await database;
    final key = incoming.normalizedKey.isNotEmpty
        ? incoming.normalizedKey
        : TextNormalizer.canonicalTitleKey(incoming.title);
    final now = DateTime.now().millisecondsSinceEpoch;

    final videoId = await db.transaction<int>((txn) async {
      final rows = await txn.query(
        'videos',
        where: 'normalized_key = ?',
        whereArgs: [key],
        limit: 1,
      );

      int vid;
      if (rows.isEmpty) {
        vid = await txn.insert(
          'videos',
          incoming
              .copyWith(
                normalizedKey: key,
                summary: HtmlCleaner.cleanSynopsis(incoming.summary),
                inLibrary: inLibrary ?? incoming.inLibrary,
                updatedAt: now,
              )
              .toMap(),
        );
      } else {
        final existing = VideoItem.fromMap(rows.first);
        vid = existing.id!;
        final nextInLib = inLibrary ?? (existing.inLibrary || incoming.inLibrary);
        final merged = VideoItem(
          id: vid,
          normalizedKey: key,
          title: existing.title.length <= incoming.title.length &&
                  existing.title.isNotEmpty
              ? existing.title
              : incoming.title,
          subtitle: _pickRicher(incoming.subtitle, existing.subtitle),
          coverUrl: incoming.coverUrl.isNotEmpty
              ? incoming.coverUrl
              : existing.coverUrl,
          typeName: _pickRicher(incoming.typeName, existing.typeName),
          year: _pickRicher(incoming.year, existing.year),
          releaseDate: _pickRicher(incoming.releaseDate, existing.releaseDate),
          area: _pickRicher(incoming.area, existing.area),
          director: _pickRicher(incoming.director, existing.director),
          actors: _pickRicher(incoming.actors, existing.actors),
          remarks: incoming.remarks.isNotEmpty
              ? incoming.remarks
              : existing.remarks,
          score: _pickRicher(incoming.score, existing.score),
          doubanId: _pickRicher(incoming.doubanId, existing.doubanId),
          tags: _pickRicher(incoming.tags, existing.tags),
          summary: HtmlCleaner.pickBetterSynopsis(
            incoming.summary,
            existing.summary,
          ),
          primarySourceName: incoming.primarySourceName.isNotEmpty
              ? incoming.primarySourceName
              : existing.primarySourceName,
          inLibrary: nextInLib,
          updatedAt: now,
        );
        await txn.update(
          'videos',
          merged.toMap(),
          where: 'id = ?',
          whereArgs: [vid],
        );
      }

      for (final line in lines) {
        if (line.playUrlRaw.trim().isEmpty) continue;
        await txn.insert(
          'video_sources',
          VideoSourceLine(
            videoId: vid,
            sourceId: line.sourceId,
            sourceName: line.sourceName,
            playFrom: line.playFrom,
            playUrlRaw: line.playUrlRaw,
            downUrlRaw: line.downUrlRaw,
            remoteVodId: line.remoteVodId,
            speedLatencyMs: line.speedLatencyMs,
            speedKbps: line.speedKbps,
            speedGrade: line.speedGrade,
            speedTestedAt: line.speedTestedAt,
            updatedAt: now,
          ).toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      return vid;
    });

    return (await getVideoById(videoId))!;
  }

  Future<void> upsertVideosBatch(
    List<(VideoItem, List<VideoSourceLine>)> items,
  ) async {
    if (items.isEmpty) return;
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;

    await db.transaction((txn) async {
      for (final (incoming, lines) in items) {
        final key = incoming.normalizedKey.isNotEmpty
            ? incoming.normalizedKey
            : TextNormalizer.canonicalTitleKey(incoming.title);
        if (key.isEmpty) continue;

        final rows = await txn.query(
          'videos',
          where: 'normalized_key = ?',
          whereArgs: [key],
          limit: 1,
        );

        int vid;
        if (rows.isEmpty) {
          vid = await txn.insert(
            'videos',
            incoming
                .copyWith(
                  normalizedKey: key,
                  summary: HtmlCleaner.cleanSynopsis(incoming.summary),
                  updatedAt: now,
                )
                .toMap(),
          );
        } else {
          final existing = VideoItem.fromMap(rows.first);
          vid = existing.id!;
          await txn.update(
            'videos',
            {
              'subtitle': _pickRicher(incoming.subtitle, existing.subtitle),
              'cover_url': incoming.coverUrl.isNotEmpty
                  ? incoming.coverUrl
                  : existing.coverUrl,
              'type_name': _pickRicher(incoming.typeName, existing.typeName),
              'year': _pickRicher(incoming.year, existing.year),
              'release_date':
                  _pickRicher(incoming.releaseDate, existing.releaseDate),
              'area': _pickRicher(incoming.area, existing.area),
              'director': _pickRicher(incoming.director, existing.director),
              'actors': _pickRicher(incoming.actors, existing.actors),
              'remarks': incoming.remarks.isNotEmpty
                  ? incoming.remarks
                  : existing.remarks,
              'score': _pickRicher(incoming.score, existing.score),
              'douban_id': _pickRicher(incoming.doubanId, existing.doubanId),
              'tags': _pickRicher(incoming.tags, existing.tags),
              'summary': HtmlCleaner.pickBetterSynopsis(
                incoming.summary,
                existing.summary,
              ),
              'updated_at': now,
            },
            where: 'id = ?',
            whereArgs: [vid],
          );
        }

        for (final line in lines) {
          if (line.playUrlRaw.trim().isEmpty) continue;
          await txn.insert(
            'video_sources',
            VideoSourceLine(
              videoId: vid,
              sourceId: line.sourceId,
              sourceName: line.sourceName,
              playFrom: line.playFrom,
              playUrlRaw: line.playUrlRaw,
              downUrlRaw: line.downUrlRaw,
              remoteVodId: line.remoteVodId,
              speedLatencyMs: line.speedLatencyMs,
              speedKbps: line.speedKbps,
              speedGrade: line.speedGrade,
              speedTestedAt: line.speedTestedAt,
              updatedAt: now,
            ).toMap(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      }
    });
  }

  Future<VideoItem?> getVideoById(int id) async {
    final db = await database;
    final rows = await db.query(
      'videos',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final srcRows = await db.query(
      'video_sources',
      where: 'video_id = ?',
      whereArgs: [id],
      orderBy: 'updated_at DESC, id ASC',
    );
    final lines = srcRows.map(VideoSourceLine.fromMap).toList()
      ..sort((a, b) => b.speedSortScore.compareTo(a.speedSortScore));
    return VideoItem.fromMap(rows.first, sources: lines);
  }

  Future<Set<String>> getLibraryNormalizedKeys() async {
    final db = await database;
    final rows = await db.query(
      'videos',
      columns: ['normalized_key'],
      where: 'in_library = 1',
    );
    return rows
        .map((r) => (r['normalized_key'] as String?) ?? '')
        .where((s) => s.isNotEmpty)
        .toSet();
  }

  Future<Set<String>> getAllCachedVideoKeys() async {
    final db = await database;
    final rows = await db.query('videos', columns: ['normalized_key']);
    return rows
        .map((r) => (r['normalized_key'] as String?) ?? '')
        .where((s) => s.isNotEmpty)
        .toSet();
  }

  Future<List<VideoItem>> getAllLocalVideosWithSources({int limit = 2000}) async {
    final db = await database;
    final rows = await db.query(
      'videos',
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return _attachSources(db, rows);
  }

  Future<List<ChartEntry>> getAllChartEntries() async {
    final db = await database;
    final rows = await db.query(
      'chart_items',
      orderBy: 'rank ASC',
    );
    return rows.map(ChartEntry.fromMap).toList();
  }

  Future<void> setVideoInLibrary(int videoId, bool inLibrary) async {
    final db = await database;
    await db.update(
      'videos',
      {
        'in_library': inLibrary ? 1 : 0,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [videoId],
    );
  }

  Future<void> updateVideoSourcesSpeed(
    int videoId,
    List<VideoSourceLine> testedLines,
  ) async {
    if (testedLines.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    for (final line in testedLines) {
      batch.update(
        'video_sources',
        {
          'speed_latency_ms': line.speedLatencyMs,
          'speed_kbps': line.speedKbps,
          'speed_grade': line.speedGrade,
          'speed_tested_at': line.speedTestedAt,
        },
        where: 'video_id = ? AND source_name = ? AND play_from = ?',
        whereArgs: [videoId, line.sourceName, line.playFrom],
      );
    }
    await batch.commit(noResult: true);
  }

  // ==================== Platform Watchlist Sync ====================

  Future<List<PlatformAccount>> getPlatformAccounts({
    bool onlyEnabled = false,
  }) async {
    final db = await database;
    final rows = await db.query(
      'platform_accounts',
      where: onlyEnabled ? 'enabled = 1' : null,
      orderBy: 'created_at DESC',
    );
    return rows.map(PlatformAccount.fromMap).toList();
  }

  Future<int> upsertPlatformAccount(PlatformAccount account) async {
    final db = await database;
    if (account.id != null) {
      await db.update(
        'platform_accounts',
        account.toMap(),
        where: 'id = ?',
        whereArgs: [account.id],
      );
      return account.id!;
    }
    final existing = await db.query(
      'platform_accounts',
      columns: ['id'],
      where: 'platform = ? AND identifier = ?',
      whereArgs: [account.platform.name, account.identifier],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      final id = existing.first['id'] as int;
      await db.update(
        'platform_accounts',
        account.copyWith(id: id).toMap(),
        where: 'id = ?',
        whereArgs: [id],
      );
      return id;
    }
    return db.insert('platform_accounts', account.toMap());
  }

  Future<void> deletePlatformAccount(int id) async {
    final db = await database;
    await db.delete('platform_accounts', where: 'id = ?', whereArgs: [id]);
  }

  Future<List<PlatformSyncItem>> getPlatformSyncItems({
    int? accountId,
    int limit = 120,
  }) async {
    final db = await database;
    final rows = await db.query(
      'platform_sync_items',
      where: accountId != null ? 'account_id = ?' : null,
      whereArgs: accountId != null ? [accountId] : null,
      orderBy: 'added_at DESC, updated_at DESC',
      limit: limit,
    );
    return rows.map(PlatformSyncItem.fromMap).toList();
  }

  Future<PlatformSyncItem?> getPlatformSyncItem(
    int accountId,
    String externalId,
  ) async {
    final db = await database;
    final rows = await db.query(
      'platform_sync_items',
      where: 'account_id = ? AND external_id = ?',
      whereArgs: [accountId, externalId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return PlatformSyncItem.fromMap(rows.first);
  }

  Future<int> upsertPlatformSyncItem(PlatformSyncItem item) async {
    final db = await database;
    final existing = await db.query(
      'platform_sync_items',
      columns: ['id'],
      where: 'account_id = ? AND external_id = ?',
      whereArgs: [item.accountId, item.externalId],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      final id = existing.first['id'] as int;
      await db.update(
        'platform_sync_items',
        item.copyWith(id: id).toMap(),
        where: 'id = ?',
        whereArgs: [id],
      );
      return id;
    }
    return db.insert('platform_sync_items', item.toMap());
  }

  Future<void> deletePlatformSyncItem(int id) async {
    final db = await database;
    await db.delete('platform_sync_items', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> deletePlatformSyncItemsNotIn(
    int accountId,
    Set<String> keepExternalIds,
  ) async {
    final db = await database;
    final rows = await db.query(
      'platform_sync_items',
      columns: ['id', 'external_id'],
      where: 'account_id = ?',
      whereArgs: [accountId],
    );
    final toDelete = <int>[];
    for (final row in rows) {
      final extId = (row['external_id'] as String?) ?? '';
      if (!keepExternalIds.contains(extId)) {
        final id = row['id'] as int?;
        if (id != null) toDelete.add(id);
      }
    }
    if (toDelete.isEmpty) return;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final id in toDelete) {
        batch.delete('platform_sync_items', where: 'id = ?', whereArgs: [id]);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> markPlatformSyncItemsReadyByTitle({
    required String title,
    required int videoId,
    required String sourceName,
    int? latencyMs,
    int? speedKbps,
  }) async {
    final targetKey = TextNormalizer.canonicalTitleKey(title);
    if (targetKey.isEmpty) return;
    final db = await database;
    final rows = await db.query(
      'platform_sync_items',
      where: 'sync_status != ?',
      whereArgs: [PlatformSyncItemStatus.ready.name],
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final row in rows) {
      final itemTitle = (row['title'] as String?) ?? '';
      if (TextNormalizer.canonicalTitleKey(itemTitle) != targetKey) continue;
      final id = row['id'] as int?;
      if (id == null) continue;
      await db.update(
        'platform_sync_items',
        {
          'sync_status': PlatformSyncItemStatus.ready.name,
          'matched_video_id': videoId,
          'fastest_source_name': sourceName,
          'fastest_latency_ms': latencyMs,
          'fastest_speed_kbps': speedKbps,
          'updated_at': now,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
    }
  }

  Future<VideoItem?> findVideoByTitleOrDouban({
    String? title,
    String? doubanId,
  }) async {
    final db = await database;
    if (doubanId != null && doubanId.isNotEmpty) {
      final rows = await db.query(
        'videos',
        where: 'douban_id = ?',
        whereArgs: [doubanId],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        return getVideoById(rows.first['id'] as int);
      }
    }
    if (title != null && title.isNotEmpty) {
      final key = TextNormalizer.canonicalTitleKey(title);
      final rows = await db.query(
        'videos',
        where: 'normalized_key = ? OR title = ?',
        whereArgs: [key, title],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        return getVideoById(rows.first['id'] as int);
      }
    }
    return null;
  }

  Future<List<VideoItem>> _attachSources(
    Database db,
    List<Map<String, Object?>> videoRows,
  ) async {
    if (videoRows.isEmpty) return const [];
    final ids = videoRows.map((r) => r['id'] as int).toList();
    final placeholders = List.filled(ids.length, '?').join(',');
    final srcRows = await db.query(
      'video_sources',
      where: 'video_id IN ($placeholders)',
      whereArgs: ids,
      orderBy: 'updated_at DESC, id ASC',
    );
    final grouped = <int, List<VideoSourceLine>>{};
    for (final row in srcRows) {
      final line = VideoSourceLine.fromMap(row);
      grouped.putIfAbsent(line.videoId, () => []).add(line);
    }
    for (final list in grouped.values) {
      list.sort((a, b) => b.speedSortScore.compareTo(a.speedSortScore));
    }
    return videoRows
        .map(
          (r) => VideoItem.fromMap(
            r,
            sources: grouped[r['id'] as int] ?? const [],
          ),
        )
        .toList();
  }

  Future<List<VideoItem>> searchLocalVideos(
    String query, {
    int limit = 80,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final db = await database;
    final norm = TextNormalizer.normalize(trimmed);
    final pattern = '%$trimmed%';
    final normPattern = '%$norm%';
    final rows = await db.query(
      'videos',
      where:
          'title LIKE ? OR subtitle LIKE ? OR normalized_key LIKE ? OR director LIKE ? OR actors LIKE ? OR tags LIKE ?',
      whereArgs: [
        pattern,
        pattern,
        normPattern,
        pattern,
        pattern,
        pattern,
      ],
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return _attachSources(db, rows);
  }

  Future<List<VideoItem>> getLibraryVideos({
    String? query,
    String? sourceName,
    int limit = 60,
    int offset = 0,
  }) async {
    final db = await database;
    if (sourceName != null && sourceName.isNotEmpty) {
      final args = <Object?>[sourceName];
      var where = 'v.in_library = 1 AND vs.source_name = ?';
      if (query != null && query.trim().isNotEmpty) {
        final ptn = '%${query.trim()}%';
        where += ' AND (v.title LIKE ? OR v.actors LIKE ? OR v.director LIKE ?)';
        args.addAll([ptn, ptn, ptn]);
      }
      args.addAll([limit, offset]);
      final rows = await db.rawQuery('''
        SELECT DISTINCT v.* FROM videos v
        INNER JOIN video_sources vs ON vs.video_id = v.id
        WHERE $where
        ORDER BY v.updated_at DESC
        LIMIT ? OFFSET ?
      ''', args);
      return _attachSources(db, rows);
    }

    if (query != null && query.trim().isNotEmpty) {
      final trimmed = query.trim();
      final norm = TextNormalizer.normalize(trimmed);
      final pattern = '%$trimmed%';
      final normPattern = '%$norm%';
      final rows = await db.query(
        'videos',
        where:
            'in_library = 1 AND (title LIKE ? OR subtitle LIKE ? OR normalized_key LIKE ? OR director LIKE ? OR actors LIKE ? OR tags LIKE ?)',
        whereArgs: [
          pattern,
          pattern,
          normPattern,
          pattern,
          pattern,
          pattern,
        ],
        orderBy: 'updated_at DESC',
        limit: limit,
      );
      return _attachSources(db, rows);
    }

    final rows = await db.query(
      'videos',
      where: 'in_library = 1',
      orderBy: 'updated_at DESC',
      limit: limit,
      offset: offset,
    );
    return _attachSources(db, rows);
  }

  Future<void> deleteVideo(int id) async {
    final db = await database;
    await db.delete('videos', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> clearVideosCache() async {
    final db = await database;
    await db.delete('video_sources');
    await db.delete('videos');
  }

  /// 清理历史遗留的动态数据缓存（榜单缓存、后台静默预采影片、非离线下载影片的评论与弹幕缓存），
  /// 完整保留用户手动入库影片、观影历史、追片订阅、想看同步与离线下载内容。
  Future<void> purgeLegacyDynamicCache() async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('chart_items');

      // 仅删除未入库且未被历史/下载/追片/想看引用的后台预采缓存影片（级联清理 video_sources）
      await txn.execute('''
        DELETE FROM videos
        WHERE in_library = 0
          AND id NOT IN (SELECT video_id FROM watch_history WHERE video_id IS NOT NULL)
          AND id NOT IN (SELECT video_id FROM downloads WHERE video_id IS NOT NULL)
          AND id NOT IN (SELECT video_id FROM series_subscriptions WHERE video_id IS NOT NULL)
          AND id NOT IN (SELECT matched_video_id FROM platform_sync_items WHERE matched_video_id IS NOT NULL)
      ''');

      final dlRows = await txn.rawQuery(
        'SELECT DISTINCT video_title FROM downloads',
      );
      if (dlRows.isEmpty) {
        await txn.delete('video_comments');
        await txn.delete('danmaku_cache');
      } else {
        final keepKeys = <String>{};
        for (final row in dlRows) {
          final rawTitle = (row['video_title'] as String?) ?? '';
          final stripped = rawTitle
              .replaceAll(RegExp(r'[（(][^）)]*[）)]'), '')
              .replaceAll(RegExp(r'\[[^\]]*\]'), '')
              .trim();
          final k1 = TextNormalizer.canonicalTitleKey(rawTitle);
          final k2 = TextNormalizer.canonicalTitleKey(stripped);
          if (k1.isNotEmpty) keepKeys.add(k1);
          if (k2.isNotEmpty) keepKeys.add(k2);
        }
        if (keepKeys.isEmpty) {
          await txn.delete('video_comments');
          await txn.delete('danmaku_cache');
        } else {
          final placeholders = List.filled(keepKeys.length, '?').join(',');
          final args = keepKeys.toList();
          await txn.delete(
            'video_comments',
            where: 'video_key NOT IN ($placeholders)',
            whereArgs: args,
          );
          await txn.delete(
            'danmaku_cache',
            where: 'video_key NOT IN ($placeholders)',
            whereArgs: args,
          );
        }
      }
    });
  }

  // ==================== Charts (权威榜单缓存) ====================

  Future<int> getChartItemCount([String? chartKey]) async {
    final db = await database;
    if (chartKey != null) {
      return Sqflite.firstIntValue(
            await db.rawQuery(
              'SELECT COUNT(*) FROM chart_items WHERE chart_key = ?',
              [chartKey],
            ),
          ) ??
          0;
    }
    return Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM chart_items'),
        ) ??
        0;
  }

  Future<List<ChartEntry>> getChartEntries(
    String chartKey, {
    int? limit,
  }) async {
    final db = await database;
    final rows = await db.query(
      'chart_items',
      where: 'chart_key = ?',
      whereArgs: [chartKey],
      orderBy: 'rank ASC',
      limit: limit,
    );
    return rows.map(ChartEntry.fromMap).toList();
  }

  Future<void> replaceChartEntries(
    String chartKey,
    List<ChartEntry> entries,
  ) async {
    if (entries.isEmpty) return;
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(
        'chart_items',
        where: 'chart_key = ?',
        whereArgs: [chartKey],
      );
      final batch = txn.batch();
      for (final entry in entries) {
        batch.insert(
          'chart_items',
          entry.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> seedChartsBatch(Map<String, List<ChartEntry>> allCharts) async {
    final db = await database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final entry in allCharts.entries) {
        for (final item in entry.value) {
          batch.insert(
            'chart_items',
            item.toMap(),
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
      }
      await batch.commit(noResult: true);
    });
  }

  // ==================== Watch History & Favorites ====================

  Future<void> upsertWatchHistory(WatchHistoryEntry entry) async {
    final db = await database;
    await db.insert(
      'watch_history',
      entry.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<WatchHistoryEntry?> getWatchHistoryForVideo(int videoId) async {
    final db = await database;
    final rows = await db.query(
      'watch_history',
      where: 'video_id = ?',
      whereArgs: [videoId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return WatchHistoryEntry.fromMap(rows.first);
  }

  Future<List<WatchHistoryEntry>> getWatchHistory({int limit = 50}) async {
    final db = await database;
    final rows = await db.query(
      'watch_history',
      orderBy: 'watched_at DESC',
      limit: limit,
    );
    return rows.map(WatchHistoryEntry.fromMap).toList();
  }

  Future<void> deleteWatchHistory(int videoId) async {
    final db = await database;
    await db.delete(
      'watch_history',
      where: 'video_id = ?',
      whereArgs: [videoId],
    );
  }

  Future<void> clearWatchHistory() async {
    final db = await database;
    await db.delete('watch_history');
  }

  Future<bool> isFavorite(String uniqueKey) async {
    final db = await database;
    final rows = await db.query(
      'favorites',
      columns: ['id'],
      where: 'unique_key = ?',
      whereArgs: [uniqueKey],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<bool> toggleFavorite(FavoriteEntry entry) async {
    final db = await database;
    final exists = await isFavorite(entry.uniqueKey);
    if (exists) {
      await db.delete(
        'favorites',
        where: 'unique_key = ?',
        whereArgs: [entry.uniqueKey],
      );
      return false;
    }
    await db.insert(
      'favorites',
      entry.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  Future<List<FavoriteEntry>> getFavorites() async {
    final db = await database;
    final rows = await db.query('favorites', orderBy: 'added_at DESC');
    return rows.map(FavoriteEntry.fromMap).toList();
  }

  // ==================== Search History ====================

  Future<void> addSearchHistory(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return;
    final db = await database;
    await db.insert(
      'search_history',
      {
        'keyword': trimmed,
        'searched_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<String>> getSearchHistory({int limit = 16}) async {
    final db = await database;
    final rows = await db.query(
      'search_history',
      orderBy: 'searched_at DESC',
      limit: limit,
    );
    return rows.map((r) => (r['keyword'] as String?) ?? '').toList();
  }

  Future<void> deleteSearchHistoryItem(String keyword) async {
    final db = await database;
    await db.delete(
      'search_history',
      where: 'keyword = ?',
      whereArgs: [keyword],
    );
  }

  Future<void> clearSearchHistory() async {
    final db = await database;
    await db.delete('search_history');
  }

  // ==================== Downloads ====================

  Future<void> upsertDownload(DownloadTask task) async {
    final db = await database;
    await db.insert(
      'downloads',
      task.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<DownloadTask>> getDownloads() async {
    final db = await database;
    final rows = await db.query('downloads', orderBy: 'updated_at DESC');
    return rows.map(DownloadTask.fromMap).toList();
  }

  Future<DownloadTask?> getDownloadByKey(String taskKey) async {
    final db = await database;
    final rows = await db.query(
      'downloads',
      where: 'task_key = ?',
      whereArgs: [taskKey],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return DownloadTask.fromMap(rows.first);
  }

  Future<void> deleteDownload(String taskKey) async {
    final db = await database;
    await db.delete(
      'downloads',
      where: 'task_key = ?',
      whereArgs: [taskKey],
    );
  }

  // ==================== Series Auto-Download Subscriptions ====================

  Future<List<SeriesAutoDownloadRule>> getSeriesSubscriptions({
    bool onlyEnabled = false,
  }) async {
    final db = await database;
    final rows = await db.query(
      'series_subscriptions',
      where: onlyEnabled ? 'enabled = 1 AND completed = 0' : null,
      orderBy: 'last_updated_at DESC, created_at DESC',
    );
    return rows.map(SeriesAutoDownloadRule.fromMap).toList();
  }

  Future<SeriesAutoDownloadRule?> getSeriesSubscriptionByGroupKey(
    String groupKey,
  ) async {
    final db = await database;
    final rows = await db.query(
      'series_subscriptions',
      where: 'group_key = ?',
      whereArgs: [groupKey],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return SeriesAutoDownloadRule.fromMap(rows.first);
  }

  Future<SeriesAutoDownloadRule> upsertSeriesSubscription(
    SeriesAutoDownloadRule rule,
  ) async {
    final db = await database;
    final existing = await db.query(
      'series_subscriptions',
      columns: ['id'],
      where: 'group_key = ?',
      whereArgs: [rule.groupKey],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      final id = existing.first['id'] as int;
      final updated = rule.copyWith(id: id);
      await db.update(
        'series_subscriptions',
        updated.toMap(),
        where: 'id = ?',
        whereArgs: [id],
      );
      return updated;
    }
    final id = await db.insert('series_subscriptions', rule.toMap());
    return rule.copyWith(id: id);
  }

  Future<void> deleteSeriesSubscription(String groupKey) async {
    final db = await database;
    await db.delete(
      'series_subscriptions',
      where: 'group_key = ?',
      whereArgs: [groupKey],
    );
  }

  // ==================== Public Comments & Merged Danmaku ====================

  Future<List<PublicComment>> getCachedComments(String videoKey) async {
    final db = await database;
    final rows = await db.query(
      'video_comments',
      where: 'video_key = ?',
      whereArgs: [videoKey],
      orderBy: 'likes DESC, id ASC',
    );
    return rows.map(PublicComment.fromMap).toList();
  }

  Future<void> replaceCachedComments(
    String videoKey,
    List<PublicComment> comments,
  ) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(
        'video_comments',
        where: 'video_key = ?',
        whereArgs: [videoKey],
      );
      final batch = txn.batch();
      for (final c in comments) {
        batch.insert('video_comments', c.toMap());
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> updateCachedCommentContent({
    required String videoKey,
    required String externalId,
    required String fullContent,
  }) async {
    if (externalId.isEmpty) return;
    final db = await database;
    await db.update(
      'video_comments',
      {'content': fullContent},
      where: 'video_key = ? AND external_id = ?',
      whereArgs: [videoKey, externalId],
    );
  }

  Future<DanmakuBundle?> getCachedDanmaku(String cacheKey) async {
    final db = await database;
    final rows = await db.query(
      'danmaku_cache',
      where: 'cache_key = ?',
      whereArgs: [cacheKey],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    final payload = row['payload'];
    if (payload is! Uint8List || payload.isEmpty) return null;
    final items = DanmakuItem.decodeCompressed(payload);
    final summary = (row['sources_summary'] as String?) ?? '';
    return DanmakuBundle(
      cacheKey: cacheKey,
      items: items,
      sourceCounts: DanmakuBundle.parseSourcesSummary(summary),
      updatedAt: (row['updated_at'] as int?) ?? 0,
    );
  }

  Future<void> saveCachedDanmaku({
    required String cacheKey,
    required String videoKey,
    required int episodeIndex,
    required DanmakuBundle bundle,
  }) async {
    final db = await database;
    final payload = DanmakuItem.encodeCompressed(bundle.items);
    await db.insert(
      'danmaku_cache',
      {
        'cache_key': cacheKey,
        'video_key': videoKey,
        'episode_index': episodeIndex,
        'total_count': bundle.totalCount,
        'sources_summary': bundle.sourcesSummary,
        'payload': payload,
        'updated_at': bundle.updatedAt,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<HlsAdFilterRule?> getHlsAdFilterRule(HlsAdRuleTarget target) async {
    final db = await database;
    final rk = target.ruleKey;
    if (rk.isNotEmpty) {
      final rows = await db.query(
        'hls_ad_filter_rules',
        where: 'rule_key = ?',
        whereArgs: [rk],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        return HlsAdFilterRule.fromMap(rows.first);
      }
    }
    final urlKey = target.mediaUrlKey;
    if (urlKey.isNotEmpty) {
      final normSourceName = target.sourceName.trim().toLowerCase();
      final rows = normSourceName.isNotEmpty
          ? await db.query(
              'hls_ad_filter_rules',
              where:
                  "media_url_key = ? AND (source_name = '' OR LOWER(source_name) = ?)",
              whereArgs: [urlKey, normSourceName],
              orderBy: 'updated_at DESC',
              limit: 1,
            )
          : await db.query(
              'hls_ad_filter_rules',
              where: 'media_url_key = ?',
              whereArgs: [urlKey],
              orderBy: 'updated_at DESC',
              limit: 1,
            );
      if (rows.isNotEmpty) {
        return HlsAdFilterRule.fromMap(rows.first);
      }
    }
    return null;
  }

  Future<Map<String, bool>> getHlsAdOverrides(HlsAdRuleTarget target) async {
    final rule = await getHlsAdFilterRule(target);
    return rule?.overrides ?? const {};
  }

  Future<void> saveHlsAdFilterRule({
    required HlsAdRuleTarget target,
    required Map<String, bool> overrides,
    required List<HlsSavedAdSegment> segments,
  }) async {
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final hasExplicitSource =
        target.sourceName.trim().isNotEmpty || target.playFrom.trim().isNotEmpty;

    var effectiveRuleKey = target.ruleKey;
    var effectiveVideoKey = target.videoKey;
    var effectiveVideoTitle = target.videoTitle;
    var effectiveSourceKey = target.sourceKey;
    var effectiveSourceName = target.sourceName;
    var effectivePlayFrom = target.playFrom;
    var effectiveEpisodeKey = target.episodeKey;
    var effectiveEpisodeTitle = target.episodeTitle;

    // 若本次调用缺少片源信息（如旧历史记录直连播放），但库里已有同 URL 的完整片源规则，则沿用该主键更新
    if (!hasExplicitSource && target.mediaUrlKey.isNotEmpty) {
      final existing = await db.query(
        'hls_ad_filter_rules',
        where: 'media_url_key = ?',
        whereArgs: [target.mediaUrlKey],
        orderBy: 'updated_at DESC',
        limit: 1,
      );
      if (existing.isNotEmpty) {
        final prev = HlsAdFilterRule.fromMap(existing.first);
        effectiveRuleKey = prev.ruleKey;
        effectiveVideoKey = prev.videoKey;
        effectiveVideoTitle = prev.videoTitle.isNotEmpty
            ? prev.videoTitle
            : effectiveVideoTitle;
        effectiveSourceKey = prev.sourceKey;
        effectiveSourceName = prev.sourceName;
        effectivePlayFrom = prev.playFrom;
        effectiveEpisodeKey = prev.episodeKey;
        effectiveEpisodeTitle = prev.episodeTitle.isNotEmpty
            ? prev.episodeTitle
            : effectiveEpisodeTitle;
      }
    }

    if (effectiveRuleKey.isEmpty) return;

    final rule = HlsAdFilterRule(
      ruleKey: effectiveRuleKey,
      videoKey: effectiveVideoKey,
      videoTitle: effectiveVideoTitle,
      sourceKey: effectiveSourceKey,
      sourceName: effectiveSourceName,
      playFrom: effectivePlayFrom,
      episodeKey: effectiveEpisodeKey,
      episodeTitle: effectiveEpisodeTitle,
      mediaUrlKey: target.mediaUrlKey,
      overrides: Map<String, bool>.unmodifiable(overrides),
      segments: List<HlsSavedAdSegment>.unmodifiable(segments),
      updatedAt: now,
    );

    await db.transaction((txn) async {
      // 若之前以无片源回退键存过同 URL 规则，升级为完整片源主键并清理旧回退行
      if (hasExplicitSource && target.mediaUrlKey.isNotEmpty) {
        await txn.delete(
          'hls_ad_filter_rules',
          where: "media_url_key = ? AND source_name = '' AND play_from = '' AND rule_key != ?",
          whereArgs: [target.mediaUrlKey, effectiveRuleKey],
        );
      }
      await txn.insert(
        'hls_ad_filter_rules',
        rule.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  Future<void> deleteHlsAdFilterRule(HlsAdRuleTarget target) async {
    final db = await database;
    final rk = target.ruleKey;
    if (rk.isNotEmpty) {
      await db.delete(
        'hls_ad_filter_rules',
        where: 'rule_key = ?',
        whereArgs: [rk],
      );
    }
  }

  Future<LibraryStats> getLibraryStats() async {
    final db = await database;
    final vCount = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM videos'),
        ) ??
        0;
    final sCount = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM video_sources'),
        ) ??
        0;
    final cCount = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM chart_items'),
        ) ??
        0;
    final dCount = Sqflite.firstIntValue(
          await db.rawQuery(
            "SELECT COUNT(*) FROM downloads WHERE status = 'completed'",
          ),
        ) ??
        0;
    return LibraryStats(
      videoCount: vCount,
      sourceLineCount: sCount,
      chartItemCount: cCount,
      downloadCount: dCount,
    );
  }
}
