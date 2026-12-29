import 'package:web/web.dart' as web;

import 'repository.dart';

SiteGateCache createSiteGateCache() => _WebSiteGateCache();

/// 原站 App.tsx 的 linverse.sitePwSet：'1' 设过访问密码，'0' 没设过。
class _WebSiteGateCache implements SiteGateCache {
  static const _key = 'linverse.sitePwSet';

  @override
  Future<bool?> readPasswordSet() async =>
      switch (web.window.localStorage.getItem(_key)) {
        '1' => true,
        '0' => false,
        _ => null,
      };

  @override
  Future<void> writePasswordSet(bool passwordSet) async {
    web.window.localStorage.setItem(_key, passwordSet ? '1' : '0');
  }
}
