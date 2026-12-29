import '../platform/local_storage.dart';
import '../platform/local_storage_file.dart';
import 'repository.dart';

// 原生端文件持久化：与原站/Web 版同键 linverse.sitePwSet
// （'1' 设过访问密码，'0' 没设过），冷启动直接按缓存放行/弹门，
// 不必等后端。文件名保留 _memory 是条件导入接线
// （site_gate.dart 默认分支指这里）。
SiteGateCache createSiteGateCache([LocalStorage? storage]) =>
    _FileSiteGateCache(storage ?? sharedFileLocalStorage());

class _FileSiteGateCache implements SiteGateCache {
  _FileSiteGateCache(this._storage);

  static const _key = 'linverse.sitePwSet';

  final LocalStorage _storage;

  @override
  Future<bool?> readPasswordSet() async => switch (_storage.read(_key)) {
    '1' => true,
    '0' => false,
    _ => null,
  };

  @override
  Future<void> writePasswordSet(bool passwordSet) async {
    _storage.write(_key, passwordSet ? '1' : '0');
  }
}
