import 'dart:convert';

import 'package:web/web.dart' as web;

import 'recent_store.dart';

/// 与原站共用 localStorage 键 `linverse.kb.recent`（JSON 书名数组），
/// 读写失败按原站 loadRecent/recordRecent 的 try/catch 吞掉。
class _WebStore implements KbRecentStore {
  static const _key = 'linverse.kb.recent';

  @override
  Future<List<String>> load() async {
    try {
      final raw = jsonDecode(web.window.localStorage.getItem(_key) ?? '[]');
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
    try {
      web.window.localStorage.setItem(_key, jsonEncode(titles));
    } catch (_) {
      // 原站 recordRecent 写失败时保留内存态，不报错
    }
  }
}

KbRecentStore createStore() => _WebStore();
