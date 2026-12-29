import 'package:web/web.dart' as web;

import 'local_store.dart';

LocalStore createStore() => _WebStore();

/// 与原站共用同一 localStorage 键（收藏/自定义模型名），
/// 切换域名前两站同源时数据互通。
class _WebStore implements LocalStore {
  @override
  Future<String?> read(String key) async =>
      web.window.localStorage.getItem(key);

  @override
  Future<void> write(String key, String value) async {
    web.window.localStorage.setItem(key, value);
  }
}
