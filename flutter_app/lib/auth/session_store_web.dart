import 'package:web/web.dart' as web;

import 'repository.dart';

ProfileSessionStore createStore() => _WebStore();

/// 与原站 api.ts 同键名同存储：账号 ID 双存 localStorage + cookie
/// （linverse.profileId / linverse_pid，cookie 10 年），凭证按账号
/// 分键 linverse.profileToken.<id>。原站与新站同源时互相认得。
class _WebStore implements ProfileSessionStore {
  static const _key = 'linverse.profileId';
  static const _cookie = 'linverse_pid';
  String _tokenKey(String id) => 'linverse.profileToken.$id';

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
    final storage = web.window.localStorage;
    final id = storage.getItem(_key);
    if (id != null && RegExp(r'^[0-9]+$').hasMatch(id)) return id;
    // localStorage 没了，试试 cookie（原站 getPid 同款兜底）
    final match = RegExp('(?:^|; )$_cookie=([^;]*)')
        .firstMatch(web.document.cookie);
    if (match != null) {
      final fromCookie = Uri.decodeComponent(match.group(1)!);
      if (RegExp(r'^[0-9]+$').hasMatch(fromCookie)) {
        storage.setItem(_key, fromCookie);
        return fromCookie;
      }
    }
    return null;
  }

  @override
  Future<void> rememberProfileId(String profileId) async {
    web.window.localStorage.setItem(_key, profileId);
    web.document.cookie =
        '$_cookie=${Uri.encodeComponent(profileId)}; '
        'max-age=315360000; path=/; SameSite=Lax';
  }

  @override
  Future<void> clearRememberedProfileId() async {
    web.window.localStorage.removeItem(_key);
    web.document.cookie = '$_cookie=; max-age=0; path=/';
  }

  @override
  Future<String?> profileToken(String profileId) async {
    final token = web.window.localStorage.getItem(_tokenKey(profileId));
    return token == null || token.isEmpty ? null : token;
  }

  @override
  Future<void> writeProfileToken(String profileId, String token) async {
    final storage = web.window.localStorage;
    if (token.isEmpty) {
      storage.removeItem(_tokenKey(profileId));
    } else {
      storage.setItem(_tokenKey(profileId), token);
    }
  }
}
