import '../platform/local_storage.dart';
import '../platform/local_storage_file.dart';
import 'repository.dart';

// 原生端文件持久化：键名与 Web 版一致（数据会话 linverse.profileId /
// linverse.profileToken.<id>；正常账号会话 linverse.accountId /
// linverse.accountToken.<username>），与设置、收藏共用同一份 JSON
// 文件存储。没有完整会话就是未登录，不再认领/恢复。
// 文件名保留 _memory 是条件导入接线（repository.dart 默认分支指这里）。
ProfileSessionStore createStore({
  LocalStorage? storage,
  bool account = false,
}) => _FileStore(storage ?? sharedFileLocalStorage(), account: account);

class _FileStore implements ProfileSessionStore {
  _FileStore(this._storage, {required this.account});

  final LocalStorage _storage;
  final bool account;
  String get _key => account ? 'linverse.accountId' : 'linverse.profileId';
  String _tokenKey(String id) =>
      account ? 'linverse.accountToken.$id' : 'linverse.profileToken.$id';

  String? get _storedId {
    final id = _storage.read(_key);
    if (id == null || id.isEmpty) return null;
    if (!account && !RegExp(r'^[0-9]+$').hasMatch(id)) return null;
    return id;
  }

  @override
  Future<ProfileSession?> read() async {
    final id = _storedId;
    if (id == null) return null;
    final token = _storage.read(_tokenKey(id));
    if (token == null || token.isEmpty) return null;
    return (profileId: id, token: token);
  }

  @override
  Future<void> write(String profileId, String token) async {
    _storage.write(_tokenKey(profileId), token);
    _storage.write(_key, profileId);
  }

  @override
  Future<void> clear() async {
    final id = _storedId;
    if (id != null) _storage.remove(_tokenKey(id));
    _storage.remove(_key);
  }
}
