import 'dart:convert';

import '../platform/local_storage.dart';

/// 设置页本机数据：逐项移植原站 frontend/src/api.ts 的 localStorage 逻辑
/// （账号索引 / AI Key 与模型名按账号隔离 / 旧全局 Key 待迁移 /
/// 自定义名推断 / 模型选择 / 缓存统计与清理），键名与原站完全一致，
/// Web 版与原站共用同一批键。

class LocalProfile {
  const LocalProfile({required this.id, required this.name, this.avatarUrl});

  final String id;
  final String name;
  final String? avatarUrl;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    if (avatarUrl != null) 'avatar_url': avatarUrl,
  };
}

class SettingsLocal {
  SettingsLocal(this.storage);

  final LocalStorage storage;

  static const profileIndexKey = 'linverse.profileIndex';
  static const profileIdKey = 'linverse.profileId';
  static const _modelByProfile = 'linverse.modelByProfile';
  static const _aiKeysByProfile = 'linverse.aiKeysByProfile';
  static const _aiModelsByProfile = 'linverse.aiModelsByProfile';
  static const _modelManualByProfile = 'linverse.modelManualByProfile';
  static const _profileScopedAdopted = 'linverse.profileScopedAdopted';
  static const _aiKeys = 'linverse.aiKeys';
  static const _aiKey = 'linverse.aiKey';
  static const _aiModels = 'linverse.aiModels';
  static const _customNameKey = 'linverse.customName';
  static const _customModelOrigin = 'linverse.aiModels.customOrigin';
  static const ownerTokenKey = 'linverse.ownerToken';

  // ---- 账号 ID / 凭证（原站 getPid/setPid/clearPid、getProfileToken 等）----

  String? get profileId {
    final id = storage.read(profileIdKey);
    return id != null && id.isNotEmpty ? id : null;
  }

  void setProfileId(String id) => storage.write(profileIdKey, id);

  void clearProfileId() => storage.remove(profileIdKey);

  String profileToken(String id) =>
      storage.read('linverse.profileToken.$id') ?? '';

  void setProfileToken(String token, String id) {
    if (token.isNotEmpty) {
      storage.write('linverse.profileToken.$id', token);
    } else {
      storage.remove('linverse.profileToken.$id');
    }
  }

  /// 原站 clearProfileAuth：清全部账号凭证 + 账号索引。
  void clearProfileAuth() {
    for (final key in storage.keys) {
      if (key == 'linverse.profileToken' ||
          key.startsWith('linverse.profileToken.') ||
          key == profileIndexKey) {
        storage.remove(key);
      }
    }
  }

  // ---- 账号索引（原站 readProfileIndex/rememberProfiles/removeProfileFromDevice）----

  List<LocalProfile> cachedProfiles() {
    try {
      final value = jsonDecode(storage.read(profileIndexKey) ?? '[]');
      if (value is! List) return const [];
      return [
        for (final p in value)
          if (p is Map && p['id'] != null && p['name'] is String)
            LocalProfile(
              id: '${p['id']}',
              name: p['name'] as String,
              avatarUrl: p['avatar_url'] is String
                  ? p['avatar_url'] as String
                  : null,
            ),
      ];
    } catch (_) {
      return const [];
    }
  }

  void rememberProfiles(Iterable<LocalProfile> profiles) {
    final known = {for (final p in cachedProfiles()) p.id: p};
    for (final p in profiles) {
      known[p.id] = p;
    }
    storage.write(
      profileIndexKey,
      jsonEncode([for (final p in known.values) p.toJson()]),
    );
  }

  /// 原站 listProfiles 的本地合并：后端只回当前账号，与索引合并去重。
  List<LocalProfile> mergeProfiles(List<LocalProfile> current) {
    rememberProfiles(current);
    return cachedProfiles();
  }

  /// 只从本设备移除：清索引与本机凭证，不发服务端请求。
  void removeProfileFromDevice(String id) {
    final known = cachedProfiles().where((p) => p.id != id).toList();
    storage.write(
      profileIndexKey,
      jsonEncode([for (final p in known) p.toJson()]),
    );
    setProfileToken('', id);
  }

  // ---- JSON map 读写（原站 readJsonMap/writeJsonMap）----

  Map<String, dynamic> _readMap(String key) {
    try {
      final value = jsonDecode(storage.read(key) ?? '{}');
      return value is Map<String, dynamic> ? value : {};
    } catch (_) {
      return {};
    }
  }

  void _writeMap(String key, Map<String, dynamic> map) {
    storage.write(key, jsonEncode(map));
  }

  Map<String, String> _stringMap(Object? value) => value is Map
      ? {
          for (final e in value.entries)
            if (e.value is String) '${e.key}': e.value as String,
        }
      : {};

  // ---- 旧全局表一次性认领（原站 adoptLegacyOnce）----

  void _adoptLegacyOnce() {
    try {
      if (storage.read(_profileScopedAdopted) != null) return;
      final pid = profileId;
      if (pid == null) return;
      final keys = _migrateLegacyKey();
      final models = _stringMap(_readMap(_aiModels));
      final globalModel = storage.read('linverse.model');
      if (keys.isNotEmpty) {
        final all = _readMap(_aiKeysByProfile);
        if (all[pid] == null) {
          all[pid] = keys;
          _writeMap(_aiKeysByProfile, all);
        }
      }
      if (models.isNotEmpty) {
        final all = _readMap(_aiModelsByProfile);
        if (all[pid] == null) {
          all[pid] = models;
          _writeMap(_aiModelsByProfile, all);
        }
      }
      if (globalModel != null && globalModel.isNotEmpty) {
        final all = _readMap(_modelByProfile);
        if (all[pid] == null) {
          all[pid] = globalModel;
          _writeMap(_modelByProfile, all);
        }
      }
      storage.write(_profileScopedAdopted, '1');
    } catch (_) {}
  }

  // ---- 当前选中供应商（原站 getCurrentModel/setCurrentModel/clearStoredModel）----

  String currentModel(String? pid) {
    _adoptLegacyOnce();
    final id = pid ?? profileId;
    final map = _readMap(_modelByProfile);
    final stored = (id != null ? map[id] as String? : null) ?? 'gpt';
    return stored == 'workers' ? 'gpt' : stored;
  }

  void setCurrentModel(String model, String? pid, {bool manual = false}) {
    final id = pid ?? profileId;
    if (id == null) return;
    final map = _readMap(_modelByProfile);
    map[id] = model;
    _writeMap(_modelByProfile, map);
    if (manual) {
      final manualMap = _readMap(_modelManualByProfile);
      manualMap[id] = model;
      _writeMap(_modelManualByProfile, manualMap);
    }
  }

  /// 清理界面偏好缓存用：清掉当前账号的模型选择（含手动记录）。
  void clearStoredModel(String? pid) {
    final id = pid ?? profileId;
    if (id == null) return;
    final map = _readMap(_modelByProfile)..remove(id);
    _writeMap(_modelByProfile, map);
    final manualMap = _readMap(_modelManualByProfile)..remove(id);
    _writeMap(_modelManualByProfile, manualMap);
  }

  // ---- AI Key（原站 getAiKey/setAiKey/getLegacyKeyMap，只存本机）----

  Map<String, String> _readAiKeys() => _stringMap(_readMap(_aiKeys));

  /// 旧版单 Key 迁移：按当时选的模型归位进旧全局表。
  Map<String, String> _migrateLegacyKey() {
    final map = _readAiKeys();
    if (map.isNotEmpty) return map;
    final legacy = storage.read(_aiKey);
    if (legacy == null || legacy.isEmpty) return map;
    final model = storage.read('linverse.model') ?? 'custom';
    map[model] = legacy;
    storage.write(_aiKeys, jsonEncode(map));
    storage.remove(_aiKey);
    return map;
  }

  String aiKey(String provider, String? pid) {
    _adoptLegacyOnce();
    final id = pid ?? profileId;
    if (id == null) return '';
    return _stringMap(_readMap(_aiKeysByProfile)[id])[provider] ?? '';
  }

  Map<String, String> aiKeyMap(String? pid) {
    _adoptLegacyOnce();
    final id = pid ?? profileId;
    if (id == null) return const {};
    return _stringMap(_readMap(_aiKeysByProfile)[id]);
  }

  /// 旧全局 Key 表（待迁移数据，只读）：不自动启用、不删除。
  Map<String, String> legacyKeyMap() => {..._migrateLegacyKey()};

  void setAiKey(String key, String provider, String? pid) {
    _adoptLegacyOnce();
    final id = pid ?? profileId;
    if (id == null) return;
    final all = _readMap(_aiKeysByProfile);
    final map = _stringMap(all[id]);
    if (key.isNotEmpty) {
      map[provider] = key;
    } else {
      map.remove(provider);
    }
    all[id] = map;
    _writeMap(_aiKeysByProfile, all);
  }

  // ---- 自定义栏名字（原站 deriveCustomName/getCustomName/setCustomName）----

  static String deriveCustomName([String endpoint = '']) {
    if (endpoint.contains('bigmodel.cn')) return '智谱';
    if (endpoint.contains('localhost') || endpoint.contains('127.0.0.1')) {
      return '本地';
    }
    if (endpoint.contains('siliconflow')) return '硅基流动';
    if (endpoint.contains('deepseek')) return 'DeepSeek';
    if (endpoint.contains('openai')) return 'OpenAI';
    if (endpoint.contains('googleapis')) return 'Gemini';
    return '自定义';
  }

  String customName([String endpoint = '']) {
    final stored = storage.read(_customNameKey) ?? '';
    return stored.isNotEmpty ? stored : deriveCustomName(endpoint);
  }

  void setCustomName(String name) {
    if (name.trim().isNotEmpty) {
      storage.write(_customNameKey, name.trim());
    } else {
      storage.remove(_customNameKey); // 清空 = 恢复按接口地址推断
    }
  }

  // ---- 各供应商模型名（原站 getAiModel/setAiModel/seedCustomModel）----

  static const _modelPrefills = {
    'deepseek': 'deepseek-flash',
    'gemini': 'gemini-2.0-flash',
    'openai': 'gpt-4o-mini',
    'custom': '',
  };

  static String? _modelFamily(String name) {
    final lower = name.toLowerCase();
    if (lower.startsWith('glm-')) return 'custom';
    if (lower.startsWith('deepseek-')) return 'deepseek';
    if (lower.startsWith('gemini-')) return 'gemini';
    if (RegExp(r'^(gpt-|chatgpt-|o1|o3|o4)(-|$)').hasMatch(lower)) {
      return 'openai';
    }
    return null;
  }

  String aiModel(String provider, String? pid) {
    final id = pid ?? profileId;
    final all = _readMap(_aiModelsByProfile);
    final map = _stringMap(id != null ? all[id] : null);
    final stored = map[provider];
    if (stored != null && stored.isNotEmpty) {
      // 别家模型名串到本供应商名下是脏数据，读到清掉回建议值（原站自愈）。
      if (provider != 'custom') {
        final family = _modelFamily(stored);
        if (family != null && family != provider) {
          map.remove(provider);
          if (id != null) {
            all[id] = map;
            _writeMap(_aiModelsByProfile, all);
          }
          return _modelPrefills[provider] ?? '';
        }
      }
      return stored;
    }
    return _modelPrefills[provider] ?? '';
  }

  void setAiModel(String name, String provider, String? pid) {
    final id = pid ?? profileId;
    if (id == null) return;
    final all = _readMap(_aiModelsByProfile);
    final map = _stringMap(all[id]);
    if (name.isNotEmpty) {
      map[provider] = name;
    } else {
      map.remove(provider);
    }
    all[id] = map;
    _writeMap(_aiModelsByProfile, all);
  }

  static String customModelOriginKey(String? pid, String? endpoint) =>
      '${pid ?? ''}|${(endpoint ?? '').trim().replaceAll(RegExp(r'/+$'), '')}';

  String get customModelOrigin => storage.read(_customModelOrigin) ?? '';

  void setCustomModelOrigin(String value) {
    if (value.isNotEmpty) {
      storage.write(_customModelOrigin, value);
    } else {
      storage.remove(_customModelOrigin);
    }
  }

  /// 自定义模型名按「账号 + 接口地址」播种，身份变了按后端重播。
  void seedCustomModel(String? pid, String? aiModel, String? aiEndpoint) {
    final key = customModelOriginKey(pid, aiEndpoint);
    if (customModelOrigin == key) return;
    setAiModel(aiModel ?? '', 'custom', pid);
    setCustomModelOrigin(key);
  }

  /// 有效模型名（原站 effectiveModelName）：深度思考开时 OpenAI 切 o3、
  /// Gemini 切 gemini-2.5-flash，已是推理模型不切。
  String effectiveModelName(String provider, String? pid, bool deepThink) {
    final base = aiModel(provider, pid);
    if (!deepThink || base.isEmpty) return base;
    if (provider == 'openai' && !RegExp(r'^(o1|o3|o4)(-|$)').hasMatch(base)) {
      return 'o3';
    }
    if (provider == 'gemini' && !RegExp(r'gemini-(2\.5|3)').hasMatch(base)) {
      return 'gemini-2.5-flash';
    }
    return base;
  }

  bool get deepThink => storage.read('linverse.deepThink') == '1';

  // ---- 所有者会话（原站 getOwnerToken/setOwnerToken/clearOwnerToken）----

  String get ownerToken => storage.read(ownerTokenKey) ?? '';

  void setOwnerToken(String token) {
    if (token.isNotEmpty) {
      storage.write(ownerTokenKey, token);
    } else {
      storage.remove(ownerTokenKey);
    }
  }

  // ---- 存储空间（原站 cacheMB / clearCache）----

  /// 本地缓存占用（MB，一位小数）：全部键名+值长度之和，与原站同口径。
  String cacheMB() {
    var bytes = 0;
    for (final key in storage.keys) {
      bytes += key.length + (storage.read(key) ?? '').length;
    }
    return (bytes / 1024 / 1024).toStringAsFixed(1);
  }

  /// 清理只清界面偏好等临时缓存，账号/Key 不受影响（原站 clearCache）。
  void clearCache(String? pid) {
    storage.remove('linverse.deepThink');
    storage.remove('linverse.model');
    clearStoredModel(pid);
  }
}
