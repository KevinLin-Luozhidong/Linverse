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
import '../dictionary/dictionary_page.dart';
import '../dictionary/repository.dart';
import '../kb/kb_page.dart';
import '../kb/repository.dart';
import '../platform/platform_adapter.dart';
import '../profile/preferences.dart';
import '../profile/profile_page.dart';
import '../profile/repository.dart';
import '../shell/app_shell.dart';
import '../tools/book_page.dart';
import '../tools/tools_home.dart';
import '../tools/repository.dart';

AppTab parseTab(String? value) => switch (value) {
  'tools' || 'diagnosis' => AppTab.tools,
  'me' => AppTab.me,
  _ => AppTab.assistant,
};

abstract final class AppRouter {
  static const authPaths = {'/login', '/register', '/recover', '/account'};
  static const tools = {'mistakes', 'notes', 'dict', 'kb', 'diagnosis'};

  static Uri _uri(String? name) {
    final uri = Uri.tryParse(name ?? '/');
    if (uri == null || uri.hasScheme || uri.hasAuthority) return Uri();
    if (uri.fragment.startsWith('/') && !uri.fragment.startsWith('//')) {
      return Uri.tryParse(uri.fragment) ?? Uri();
    }
    return uri;
  }

  static String _target(Uri uri) {
    final query = uri.queryParameters;
    final tab = switch (uri.path) {
      '' || '/' => query['tab'] ?? 'assistant',
      final path when authPaths.contains(path) => path,
      '/assistant' ||
      '/briefing' ||
      '/tools' ||
      '/me' ||
      '/diagnosis' => uri.path.substring(1),
      _ => '',
    };
    return switch (tab) {
      'tools' when tools.contains(query['tool']) => query['tool']!,
      'me'
          when const {
            'report',
            'settings',
            'favorites',
          }.contains(query['view']) =>
        query['view']!,
      'assistant' when query['brief'] == '1' => 'briefing',
      'assistant' || 'tools' || 'me' || 'diagnosis' => tab,
      _ when uri.path == '/briefing' || authPaths.contains(uri.path) => tab,
      _ => '',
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
  }) {
    final uri = _uri(name);
    final target = _target(uri);
    final recent = <String>[];
    final prefs = preferences ?? ProfilePreferences();
    return [
      for (final route in [
        if (tools.contains(target)) '/?tab=tools',
        if (target == 'briefing')
          Uri(
            path: '/assistant',
            queryParameters: {
              if (uri.queryParameters['conv'] case final id?) 'conv': id,
            },
          ).toString(),
        if (target == 'settings' || target == 'report' || target == '/account')
          '/me',
        if (target == '/register' || target == '/recover') '/login',
        name,
      ])
        generate(
          RouteSettings(
            name: route,
            arguments: tools.contains(target) ? recent : null,
          ),
          briefingRepository: briefingRepository,
          profileRepository: profileRepository,
          preferences: prefs,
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
  }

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
    final uri = _uri(settings.name);
    final target = _target(uri);
    final arguments = settings.arguments;
    final recent = arguments is List<String> ? arguments : <String>[];
    final auth = identical(repository, const UnavailableAuthRepository())
        ? null
        : repository;
    final prefs = preferences ?? ProfilePreferences();
    final conversation = uri.queryParameters['conv']?.trim();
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
        'dict' || 'kb' => TabOverlay(
          tab: AppTab.tools,
          child: Column(
            children: [
              SafeArea(bottom: false, child: ToolsWorkspaceBar(active: target)),
              Expanded(
                child: target == 'dict'
                    ? DictionaryPage(repository: dictionaryRepository)
                    : KbPage(repository: kbRepository, recentTitles: recent),
              ),
              Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.sizeOf(context).width < 1024 ? 64 : 0,
                ),
                child: const ToolsQuoteBar(),
              ),
            ],
          ),
        ),
        'mistakes' || 'notes' => TabOverlay(
          tab: AppTab.tools,
          child: BookPage(
            book: Book.values.byName(target),
            repository: toolsRepository,
            platform: platform,
          ),
        ),
        'settings' || 'report' || 'favorites' => TabOverlay(
          tab: AppTab.me,
          child: ProfilePage(
            view: target,
            desktop: false,
            preferences: prefs,
            authRepository: auth,
            repository: profileRepository,
          ),
        ),
        // 原站 brief-overlay 只盖聊天区，底部导航仍在（P-60 基线）；桌面无底栏
        'briefing' => TabOverlay(
          tab: AppTab.assistant,
          child: BriefingPage(
            repository: briefingRepository,
            platform: platform,
            initial: switch (settings.arguments) {
              final BriefingEntry entry => entry,
              _ => null,
            },
          ),
        ),
        'diagnosis' => TabOverlay(
          tab: AppTab.tools,
          child: model == null
              ? diagnosis(context, builtInModels.options.first.name)
              : ValueListenableBuilder(
                  valueListenable: model,
                  builder: (context, option, child) =>
                      diagnosis(context, option.name),
                ),
        ),
        _ => AppShell(
          briefingRepository: briefingRepository,
          tab: parseTab(target),
          authRepository: auth,
          profileRepository: profileRepository,
          preferences: prefs,
          recentTitles: recent,
          initialItem: target != 'assistant'
              ? null
              : arguments is AssistantFavorite
              ? arguments
              : conversation != null && conversation.isNotEmpty
              ? ConversationSummary(conversation, '')
              : null,
          model: model,
          explanationTopic: switch (settings.arguments) {
            (topic: final String topic) => topic,
            _ => null,
          },
          assistantRepository: assistantRepository,
          toolsRepository: toolsRepository,
          platform: platform,
        ),
      },
    );
  }
}
