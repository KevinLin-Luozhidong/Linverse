import 'package:web/web.dart' as web;

import 'repository.dart';

ProfileSessionStore createStore({bool account = false}) =>
    _WebStore(account: account);

/// 本机会话存储（Web localStorage）。
/// - 数据会话（account=false）：旧键名 linverse.profileId +
///   linverse.profileToken.<id>，兼容已有登录态；cookie 双存 ID
///   只是同源兜底，没有完整会话就按未登录处理，不再认领/恢复。
/// - 正常邮箱账号会话（account=true）：独立键名
///   linverse.accountId + linverse.accountToken.<username>，
///   不与数据会话互相覆盖。
class _WebStore implements ProfileSessionStore {
  _WebStore({required this.account});

  final bool account;
  String get _key => account ? 'linverse.accountId' : 'linverse.profileId';
  String _tokenKey(String id) =>
      account ? 'linverse.accountToken.$id' : 'linverse.profileToken.$id';
  static const _cookie = 'linverse_pid';

  String? get _storedId {
    final id = web.window.localStorage.getItem(_key);
    if (id == null || id.isEmpty) return null;
    if (!account && !RegExp(r'^[0-9]+$').hasMatch(id)) return null;
    return id;
  }

  @override
  Future<ProfileSession?> read() async {
    var id = _storedId;
    if (id == null && !account) {
      // localStorage 没了，试试 cookie 兜底（只认 ID 还不够，
      // 还要有对应 token 才算有会话）。
      final match = RegExp('(?:^|; )$_cookie=([^;]*)')
          .firstMatch(web.document.cookie);
      if (match != null) {
        final fromCookie = Uri.decodeComponent(match.group(1)!);
        if (RegExp(r'^[0-9]+$').hasMatch(fromCookie)) {
          web.window.localStorage.setItem(_key, fromCookie);
          id = fromCookie;
        }
      }
    }
    if (id == null) return null;
    final token = web.window.localStorage.getItem(_tokenKey(id));
    if (token == null || token.isEmpty) return null;
    return (profileId: id, token: token);
  }

  @override
  Future<void> write(String profileId, String token) async {
    final storage = web.window.localStorage;
    storage.setItem(_tokenKey(profileId), token);
    storage.setItem(_key, profileId);
    if (!account) {
      web.document.cookie =
          '$_cookie=${Uri.encodeComponent(profileId)}; '
          'max-age=315360000; path=/; SameSite=Lax';
    }
  }

  @override
  Future<void> clear() async {
    final storage = web.window.localStorage;
    final id = _storedId;
    if (id != null) storage.removeItem(_tokenKey(id));
    storage.removeItem(_key);
    if (!account) {
      web.document.cookie = '$_cookie=; max-age=0; path=/';
    }
  }
}
