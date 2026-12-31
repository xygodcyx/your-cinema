class CollectSource {
  const CollectSource({
    this.id,
    required this.name,
    required this.apiUrl,
    this.format = 'auto',
    this.enabled = true,
    this.priority = 5,
    this.latencyMs,
    this.lastStatus = '',
    this.lastSyncAt,
    required this.createdAt,
  });

  final int? id;
  final String name;
  final String apiUrl;
  final String format; // auto | json | xml
  final bool enabled;
  final int priority;
  final int? latencyMs;
  final String lastStatus;
  final int? lastSyncAt;
  final int createdAt;

  CollectSource copyWith({
    int? id,
    String? name,
    String? apiUrl,
    String? format,
    bool? enabled,
    int? priority,
    int? latencyMs,
    String? lastStatus,
    int? lastSyncAt,
    int? createdAt,
  }) {
    return CollectSource(
      id: id ?? this.id,
      name: name ?? this.name,
      apiUrl: apiUrl ?? this.apiUrl,
      format: format ?? this.format,
      enabled: enabled ?? this.enabled,
      priority: priority ?? this.priority,
      latencyMs: latencyMs ?? this.latencyMs,
      lastStatus: lastStatus ?? this.lastStatus,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'name': name,
        'api_url': apiUrl,
        'format': format,
        'enabled': enabled ? 1 : 0,
        'priority': priority,
        'latency_ms': latencyMs,
        'last_status': lastStatus,
        'last_sync_at': lastSyncAt,
        'created_at': createdAt,
      };

  Map<String, Object?> toExportJson() => {
        'name': name,
        'apiUrl': apiUrl,
        'format': format,
        'enabled': enabled,
        'priority': priority,
      };

  factory CollectSource.fromMap(Map<String, Object?> map) {
    return CollectSource(
      id: map['id'] as int?,
      name: (map['name'] as String?) ?? '',
      apiUrl: (map['api_url'] as String?) ?? '',
      format: (map['format'] as String?) ?? 'auto',
      enabled: ((map['enabled'] as int?) ?? 1) == 1,
      priority: (map['priority'] as int?) ?? 5,
      latencyMs: map['latency_ms'] as int?,
      lastStatus: (map['last_status'] as String?) ?? '',
      lastSyncAt: map['last_sync_at'] as int?,
      createdAt: (map['created_at'] as int?) ?? 0,
    );
  }

  factory CollectSource.fromImportJson(Map<String, dynamic> json) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final url = (json['apiUrl'] ?? json['api_url'] ?? json['url'] ?? '')
        .toString()
        .trim();
    final name = (json['name'] ?? json['title'] ?? url).toString().trim();
    return CollectSource(
      name: name,
      apiUrl: url,
      format: (json['format'] ?? 'auto').toString(),
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      priority: int.tryParse((json['priority'] ?? 5).toString()) ?? 5,
      createdAt: now,
    );
  }
}

/// 16 个经实测可访问的公开示例源（用户可随时编辑、停用、删除或导入自定义源）
class PresetSources {
  static List<CollectSource> defaults() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return [
      CollectSource(
        name: '暴风资源',
        apiUrl: 'https://bfzyapi.com/api.php/provide/vod/',
        priority: 10,
        createdAt: now,
      ),
      CollectSource(
        name: '速播资源',
        apiUrl: 'https://subocaiji.com/api.php/provide/vod/',
        priority: 10,
        createdAt: now,
      ),
      CollectSource(
        name: '极速资源',
        apiUrl: 'https://jszyapi.com/api.php/provide/vod/',
        priority: 10,
        createdAt: now,
      ),
      CollectSource(
        name: '如意资源',
        apiUrl: 'https://cj.rycjapi.com/api.php/provide/vod/',
        priority: 9,
        createdAt: now,
      ),
      CollectSource(
        name: '最大资源',
        apiUrl: 'https://api.zuidapi.com/api.php/provide/vod/',
        priority: 9,
        createdAt: now,
      ),
      CollectSource(
        name: '量子资源',
        apiUrl: 'https://cj.lziapi.com/api.php/provide/vod/',
        priority: 9,
        createdAt: now,
      ),
      CollectSource(
        name: '非凡资源',
        apiUrl: 'https://cj.ffzyapi.com/api.php/provide/vod/',
        priority: 9,
        createdAt: now,
      ),
      CollectSource(
        name: '爱坤资源',
        apiUrl: 'https://ikunzyapi.com/api.php/provide/vod/',
        priority: 8,
        createdAt: now,
      ),
      CollectSource(
        name: '虎牙资源',
        apiUrl: 'https://www.huyaapi.com/api.php/provide/vod/',
        priority: 8,
        createdAt: now,
      ),
      CollectSource(
        name: '豪华资源',
        apiUrl: 'https://hhzyapi.com/api.php/provide/vod/',
        priority: 8,
        createdAt: now,
      ),
      CollectSource(
        name: '金鹰资源',
        apiUrl: 'https://jyzyapi.com/api.php/provide/vod/',
        priority: 8,
        createdAt: now,
      ),
      CollectSource(
        name: '光速资源',
        apiUrl: 'https://api.guangsuapi.com/api.php/provide/vod/',
        priority: 8,
        createdAt: now,
      ),
      CollectSource(
        name: '红牛资源',
        apiUrl: 'https://www.hongniuzy2.com/api.php/provide/vod/from/hnm3u8/',
        priority: 7,
        createdAt: now,
      ),
      CollectSource(
        name: '百度资源',
        apiUrl: 'https://api.apibdzy.com/api.php/provide/vod/',
        priority: 7,
        createdAt: now,
      ),
      CollectSource(
        name: '魔都动漫',
        apiUrl: 'https://www.mdzyapi.com/api.php/provide/vod/',
        priority: 7,
        createdAt: now,
      ),
      CollectSource(
        name: '360 资源',
        apiUrl: 'https://360zy.com/api.php/provide/vod/',
        priority: 6,
        createdAt: now,
      ),
    ];
  }
}
