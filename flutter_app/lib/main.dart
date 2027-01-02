import 'dart:async';

import 'package:flutter/material.dart';

import 'app.dart';
import 'theme/deferred_fonts.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final wiring = createProductionWiring();
  // 预热会话快照：助手仓储的 profileId/headers 是同步回调，
  // 先把已保存的登录态读进缓存再开界面。读失败不挡启动，
  // 后续每次请求 headersProvider 还会现读。
  try {
    await wiring.prime();
  } catch (error) {
    debugPrint('会话预热失败，后续请求将现读 store: $error');
  }
  runApp(wiring.app());
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(DeferredFonts().load());
  });
}
