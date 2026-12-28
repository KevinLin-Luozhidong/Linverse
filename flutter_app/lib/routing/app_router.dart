import 'package:flutter/material.dart';

import '../assistant/models.dart';
import '../assistant/repository.dart';
import '../auth/account_page.dart';
import '../auth/login_page.dart';
import '../auth/recover_page.dart';
import '../auth/register_page.dart';
import '../auth/repository.dart';
import '../briefing/briefing_page.dart';
import '../briefing/repository.dart';
import '../diagnosis/diagnosis_page.dart';
import '../diagnosis/repository.dart';
import '../dictionary/repository.dart';
import '../kb/repository.dart';
import '../platform/platform_adapter.dart';
import '../profile/preferences.dart';
import '../profile/repository.dart';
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
      '/briefing' ||
      '/tools' ||
      '/me' ||
      '/diagnosis' => uri.path.substring(1),
      _ => null,
    };
  }

  static List<Route<dynamic>> initialRoutes(
    String name, {
    BriefingRepository briefingRepository =
        const UnavailableBriefingRepository(),
    ProfileRepository profileRepository = const UnavailableProfileRepository(),
    ProfilePreferences? preferences,
    ValueNotifier<ModelOption>? model,
    DiagnosisRepository diagnosisRepository =
        const UnavailableDiagnosisRepository(),
    DictionaryRepository dictionaryRepository =
        const UnavailableDictionaryRepository(),
    KbRepository kbRepository = const UnavailableKbRepository(),
    ToolsRepository toolsRepository = const UnavailableToolsRepository(),
    AuthRepository repository = const UnavailableAuthRepository(),
    AssistantRepository assistantRepository =
        const UnavailableAssistantRepository(),
    PlatformAdapter platform = const PlatformAdapter(),
  }) => [
    for (final route in [
      if (_target(name) == 'diagnosis') '/?tab=tools',
      if (_target(name) == 'briefing') '/assistant',
      name,
    ])
      generate(
        RouteSettings(name: route),
        briefingRepository: briefingRepository,
        profileRepository: profileRepository,
        preferences: preferences,
        model: model,
        diagnosisRepository: diagnosisRepository,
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
    BriefingRepository briefingRepository =
        const UnavailableBriefingRepository(),
    ProfileRepository profileRepository = const UnavailableProfileRepository(),
    ProfilePreferences? preferences,
    ValueNotifier<ModelOption>? model,
    DiagnosisRepository diagnosisRepository =
        const UnavailableDiagnosisRepository(),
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
    Widget diagnosis(BuildContext context, String name) => DiagnosisPage(
      repository: diagnosisRepository,
      modelName: name,
      onExplain: (topic) {
        final navigator = Navigator.of(context);
        navigator.pop();
        navigator.pushReplacementNamed('/assistant', arguments: (topic: topic));
      },
    );
    return MaterialPageRoute<void>(
      settings: settings,
      builder: (context) => switch (target) {
        '/login' => LoginPage(repository: repository),
        '/register' => RegisterPage(repository: repository),
        '/recover' => RecoverPage(repository: repository),
        '/account' => AccountPage(repository: repository),
        'briefing' => BriefingPage(
          repository: briefingRepository,
          platform: platform,
          initial: switch (settings.arguments) {
            final BriefingEntry entry => entry,
            _ => null,
          },
        ),
        'diagnosis' =>
          model == null
              ? diagnosis(context, builtInModels.options.first.name)
              : ValueListenableBuilder(
                  valueListenable: model,
                  builder: (context, option, child) =>
                      diagnosis(context, option.name),
                ),
        _ => AppShell(
          briefingRepository: briefingRepository,
          tab: parseTab(target),
          authRepository:
              identical(repository, const UnavailableAuthRepository())
              ? null
              : repository,
          profileRepository: profileRepository,
          preferences: preferences,
          dictionaryRepository: dictionaryRepository,
          kbRepository: kbRepository,
          toolsRepository: toolsRepository,
          model: model,
          explanationTopic: switch (settings.arguments) {
            (topic: final String topic) => topic,
            _ => null,
          },
          assistantRepository: assistantRepository,
          platform: platform,
        ),
      },
    );
  }
}
