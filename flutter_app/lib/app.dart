import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'assistant/repository.dart';
import 'auth/repository.dart';
import 'dictionary/repository.dart';
import 'kb/repository.dart';
import 'platform/platform_adapter.dart';
import 'routing/app_router.dart';
import 'theme/app_theme.dart';
import 'tools/repository.dart';

class LinverseApp extends StatelessWidget {
  const LinverseApp({
    super.key,
    this.repository = const UnavailableAuthRepository(),
    this.assistantRepository = const UnavailableAssistantRepository(),
    this.toolsRepository = const UnavailableToolsRepository(),
    this.dictionaryRepository = const UnavailableDictionaryRepository(),
    this.kbRepository = const UnavailableKbRepository(),
    this.platform = const PlatformAdapter(),
  });
  final AuthRepository repository;
  final AssistantRepository assistantRepository;
  final ToolsRepository toolsRepository;
  final DictionaryRepository dictionaryRepository;
  final KbRepository kbRepository;
  final PlatformAdapter platform;

  @override
  Widget build(BuildContext context) {
    final uri = kIsWeb ? Uri.base : Uri();
    final path = AppRouter.authPaths.contains(uri.path) ? uri.path : null;
    return MaterialApp(
      title: 'Linverse',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.system,
      initialRoute:
          path ??
          (uri.query.isEmpty || uri.fragment.startsWith('/')
              ? null
              : '/?${uri.query}'),
      onGenerateInitialRoutes: (name) => AppRouter.initialRoutes(
        name,
        dictionaryRepository: dictionaryRepository,
        kbRepository: kbRepository,
        repository: repository,
        toolsRepository: toolsRepository,
        assistantRepository: assistantRepository,
        platform: platform,
      ),
      onGenerateRoute: (settings) => AppRouter.generate(
        settings,
        dictionaryRepository: dictionaryRepository,
        kbRepository: kbRepository,
        repository: repository,
        toolsRepository: toolsRepository,
        assistantRepository: assistantRepository,
        platform: platform,
      ),
    );
  }
}
