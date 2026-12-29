import 'local_storage_memory.dart'
    if (dart.library.js_interop) 'local_storage_web.dart'
    as platform;

/// 本地键值存储（原站 localStorage 的完整对应层：同步读写删 + 枚举）。
///
/// Web 版直接读写浏览器 localStorage，与原站共用同一批
/// `linverse.*` 键（账号索引、AI Key/模型名、自定义名等），
/// 两站同源时数据互通。原生端文件持久化（dart:io JSON 文件，
/// 见 local_storage_file.dart 的目录选择与保留性说明）。
abstract interface class LocalStorage {
  String? read(String key);
  void write(String key, String value);
  void remove(String key);
  List<String> get keys;
}

class InMemoryLocalStorage implements LocalStorage {
  InMemoryLocalStorage([Map<String, String>? seed]) : values = {...?seed};

  final Map<String, String> values;

  @override
  String? read(String key) => values[key];

  @override
  void write(String key, String value) {
    values[key] = value;
  }

  @override
  void remove(String key) {
    values.remove(key);
  }

  @override
  List<String> get keys => values.keys.toList();
}

LocalStorage createLocalStorage() => platform.createStore();
