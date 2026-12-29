import 'package:web/web.dart' as web;

import 'repository.dart';

ProfileSessionStore createStore() => _WebStore();

class _WebStore implements ProfileSessionStore {
  static const _key = 'linverse.profileId';
  String _tokenKey(String id) => 'linverse.profileToken.$id';

  @override
  Future<ProfileSession?> read() async {
    final storage = web.window.localStorage;
    final id = storage.getItem(_key);
    if (id == null || !RegExp(r'^[0-9]+$').hasMatch(id)) return null;
    final token = storage.getItem(_tokenKey(id));
    if (token == null || token.isEmpty) return null;
    return (profileId: id, token: token);
  }

  @override
  Future<void> write(String profileId, String token) async {
    web.window.localStorage
      ..setItem(_tokenKey(profileId), token)
      ..setItem(_key, profileId);
  }

  @override
  Future<void> clear() async {
    final storage = web.window.localStorage;
    final id = storage.getItem(_key);
    if (id != null) storage.removeItem(_tokenKey(id));
    storage.removeItem(_key);
  }
}
