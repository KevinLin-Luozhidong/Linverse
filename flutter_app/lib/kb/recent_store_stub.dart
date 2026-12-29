import 'dart:convert';

import '../platform/local_storage.dart';
import '../platform/local_storage_file.dart';
import 'recent_store.dart';

/// 原生端文件持久化：与原站/Web 版同键 `linverse.kb.recent`
/// （JSON 书名数组），与设置、会话共用同一份 JSON 文件存储，
/// 关应用不丢。文件名保留 _stub 是条件导入接线
/// （recent_store.dart 默认分支指这里）。
class _FileStore implements KbRecentStore {
  _FileStore(this._storage);

  static const _key = 'linverse.kb.recent';

  final LocalStorage _storage;

  @override
  Future<List<String>> load() async {
    try {
      final raw = jsonDecode(_storage.read(_key) ?? '[]');
      if (raw is! List) return const [];
      return [
        for (final item in raw)
          if (item is String) item,
      ];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<void> save(List<String> titles) async {
    _storage.write(_key, jsonEncode(titles));
  }
}

KbRecentStore createStore([LocalStorage? storage]) =>
    _FileStore(storage ?? sharedFileLocalStorage());
