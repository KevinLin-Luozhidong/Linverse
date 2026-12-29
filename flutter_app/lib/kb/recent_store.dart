import 'recent_store_stub.dart'
    if (dart.library.js_interop) 'recent_store_web.dart'
    as platform;

/// 最近阅读持久化（原站 Kb.tsx localStorage `linverse.kb.recent`，
/// 只存书名 JSON 数组、最多 6 本、新的排前面，不分账号）。
/// Web 直接读写同一键，与原站共享记录、刷新保留；
/// 原生端文件持久化，与设置、会话共用同一份 JSON 文件存储。
abstract interface class KbRecentStore {
  Future<List<String>> load();
  Future<void> save(List<String> titles);
}

KbRecentStore createKbRecentStore() => platform.createStore();
