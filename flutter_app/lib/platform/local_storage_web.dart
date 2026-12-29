import 'package:web/web.dart' as web;

import 'local_storage.dart';

LocalStorage createStore() => _WebStore();

/// 与原站共用同一 localStorage（同一批 `linverse.*` 键）。
class _WebStore implements LocalStorage {
  web.Storage get _storage => web.window.localStorage;

  @override
  String? read(String key) {
    try {
      return _storage.getItem(key);
    } catch (_) {
      return null;
    }
  }

  @override
  void write(String key, String value) {
    try {
      _storage.setItem(key, value);
    } catch (_) {
      // 原站 writeJsonMap 同款：存不下（配额满等）静默，不挡界面。
    }
  }

  @override
  void remove(String key) {
    try {
      _storage.removeItem(key);
    } catch (_) {}
  }

  @override
  List<String> get keys {
    try {
      return [
        for (var i = 0; i < _storage.length; i++)
          if (_storage.key(i) case final String key) key,
      ];
    } catch (_) {
      return const [];
    }
  }
}
