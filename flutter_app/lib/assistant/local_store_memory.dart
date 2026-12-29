import '../platform/local_storage.dart';
import '../platform/local_storage_file.dart';
import 'local_store.dart';

// 原生端文件持久化：收藏（linverse.favs.<profileId>）/自定义模型名
// （linverse.customName）与设置、会话共用同一份 JSON 文件存储，
// 键名与原站/Web 版一致，关应用不丢。文件名保留 _memory 是
// 条件导入接线（local_store.dart 默认分支指这里）。
LocalStore createStore([LocalStorage? storage]) =>
    _FileStore(storage ?? sharedFileLocalStorage());

class _FileStore implements LocalStore {
  _FileStore(this._storage);

  final LocalStorage _storage;

  @override
  Future<String?> read(String key) async => _storage.read(key);

  @override
  Future<void> write(String key, String value) async {
    _storage.write(key, value);
  }
}
