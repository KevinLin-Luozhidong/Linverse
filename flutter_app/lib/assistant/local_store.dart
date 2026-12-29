import 'local_store_memory.dart'
    if (dart.library.js_interop) 'local_store_web.dart'
    as platform;

/// 本地键值存储（原站 localStorage 的 Flutter 对应层）。
///
/// 收藏（`linverse.favs.<profileId>`）与自定义模型名
/// （`linverse.customName`）在原站都是纯前端 localStorage、
/// 按账号隔离、不用走后端（frontend/src/favs.ts、api.ts
/// getCustomName）。Web 版直接读写同一批键，与原站共享数据；
/// 原生端文件持久化，与设置、会话共用同一份 JSON 文件存储。
abstract interface class LocalStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

class InMemoryLocalStore implements LocalStore {
  InMemoryLocalStore([Map<String, String>? seed]) : values = {...?seed};

  final Map<String, String> values;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

LocalStore createLocalStore() => platform.createStore();
