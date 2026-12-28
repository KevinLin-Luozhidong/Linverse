import 'package:flutter/material.dart';

import '../assistant/repository.dart';
import '../auth/account_page.dart';
import '../auth/login_page.dart';
import '../auth/recover_page.dart';
import '../auth/register_page.dart';
import '../auth/repository.dart';
import '../dictionary/repository.dart';
import '../kb/repository.dart';
import '../platform/platform_adapter.dart';
import '../shell/app_shell.dart';
import '../tools/repository.dart';

AppTab parseTab(String? value) => switch (value) {
  'tools' || 'diagnosis' => AppTab.tools,
  'me' => AppTab.me,
  _ => AppTab.assistant,
};

abstract final class AppRouter {
  static const authPaths = {'/login', '/register', '/recover', '/account'};
  static String? _target(String? name) {
    final uri = Uri.tryParse(name ?? '/');
    if (uri == null || uri.hasScheme || uri.hasAuthority) {
      return null;
    }
    return switch (uri.path) {
      '' || '/' => switch (uri.queryParameters['tab']) {
        'tools' || 'me' || 'diagnosis' => uri.queryParameters['tab'],
        _ => null,
      },
      final path when authPaths.contains(path) => path,
      '/assistant' ||
      '/tools' ||
      '/me' ||
      '/diagnosis' => uri.path.substring(1),
      _ => null,
    };
  }

  static List<Route<dynamic>> initialRoutes(
    String name, {
    DictionaryRepository dictionaryRepository =
        const UnavailableDictionaryRepository(),
    KbRepository kbRepository = const UnavailableKbRepository(),
    ToolsRepository toolsRepository = const UnavailableToolsRepository(),
    AuthRepository repository = const UnavailableAuthRepository(),
    AssistantRepository assistantRepository =
        const UnavailableAssistantRepository(),
    PlatformAdapter platform = const PlatformAdapter(),
  }) => [
    for (final route in [if (_target(name) == 'diagnosis') '/?tab=tools', name])
      generate(
        RouteSettings(name: route),
        dictionaryRepository: dictionaryRepository,
        kbRepository: kbRepository,
        toolsRepository: toolsRepository,
        repository: repository,
        assistantRepository: assistantRepository,
        platform: platform,
      ),
  ];

  static Route<void> generate(
    RouteSettings settings, {
    DictionaryRepository dictionaryRepository =
        const UnavailableDictionaryRepository(),
    KbRepository kbRepository = const UnavailableKbRepository(),
    ToolsRepository toolsRepository = const UnavailableToolsRepository(),
    AuthRepository repository = const UnavailableAuthRepository(),
    AssistantRepository assistantRepository =
        const UnavailableAssistantRepository(),
    PlatformAdapter platform = const PlatformAdapter(),
  }) {
    final target = _target(settings.name);
    return MaterialPageRoute<void>(
      settings: settings,
      builder: (context) => switch (target) {
        '/login' => LoginPage(repository: repository),
        '/register' => RegisterPage(repository: repository),
        '/recover' => RecoverPage(repository: repository),
        '/account' => AccountPage(repository: repository),
        _ => AppShell(
          tab: parseTab(target),
          dictionaryRepository: dictionaryRepository,
          kbRepository: kbRepository,
          toolsRepository: toolsRepository,
          diagnosis: target == 'diagnosis',
          assistantRepository: assistantRepository,
          platform: platform,
        ),
      },
    );
  }
}
