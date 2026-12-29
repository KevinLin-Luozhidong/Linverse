import '../platform/local_storage.dart';
import '../platform/local_storage_file.dart';
import 'repository.dart';

// 原生端文件持久化：与原站/Web 版同键名（linverse.profileId、
// linverse.profileToken.<id>），与设置、收藏共用同一份 JSON 文件
// 存储，关应用不丢、冷启动免重新认领。原生端没有 cookie 兜底
// （Web 版 linverse_pid 双存），只存文件这一份。
// 凭证为明文落应用私有目录（与原站 localStorage 同级）；
// 要进系统钥匙串/Keystore 仍需安全存储插件，登记残留。
// 文件名保留 _memory 是条件导入接线（repository.dart 默认分支指这里）。
ProfileSessionStore createStore([LocalStorage? storage]) =>
    _FileStore(storage ?? sharedFileLocalStorage());

class _FileStore implements ProfileSessionStore {
  _FileStore(this._storage);

  static const _key = 'linverse.profileId';
  String _tokenKey(String id) => 'linverse.profileToken.$id';

  final LocalStorage _storage;

  @override
  Future<ProfileSession?> read() async {
    final id = await rememberedProfileId();
    if (id == null) return null;
    final token = await profileToken(id);
    if (token == null) return null;
    return (profileId: id, token: token);
  }

  @override
  Future<void> write(String profileId, String token) async {
    await writeProfileToken(profileId, token);
    await rememberProfileId(profileId);
  }

  @override
  Future<void> clear() async {
    final id = await rememberedProfileId();
    if (id != null) await writeProfileToken(id, '');
    await clearRememberedProfileId();
  }

  @override
  Future<String?> rememberedProfileId() async {
    final id = _storage.read(_key);
    if (id != null && RegExp(r'^[0-9]+$').hasMatch(id)) return id;
    return null;
  }

  @override
  Future<void> rememberProfileId(String profileId) async {
    _storage.write(_key, profileId);
  }

  @override
  Future<void> clearRememberedProfileId() async {
    _storage.remove(_key);
  }

  @override
  Future<String?> profileToken(String profileId) async {
    final token = _storage.read(_tokenKey(profileId));
    return token == null || token.isEmpty ? null : token;
  }

  @override
  Future<void> writeProfileToken(String profileId, String token) async {
    if (token.isEmpty) {
      _storage.remove(_tokenKey(profileId));
    } else {
      _storage.write(_tokenKey(profileId), token);
    }
  }
}
