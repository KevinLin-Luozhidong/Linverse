import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'assistant/repository.dart';
import 'auth/repository.dart';
import 'platform/platform_adapter.dart';
import 'routing/app_router.dart';
import 'theme/app_theme.dart';

class LinverseApp extends StatelessWidget {
  const LinverseApp({
    super.key,
    this.repository = const UnavailableAuthRepository(),
    this.assistantRepository = const UnavailableAssistantRepository(),
    this.platform = const PlatformAdapter(),
  });
  final AuthRepository repository;
  final AssistantRepository assistantRepository;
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
        repository: repository,
        assistantRepository: assistantRepository,
        platform: platform,
      ),
      onGenerateRoute: (settings) => AppRouter.generate(
        settings,
        repository: repository,
        assistantRepository: assistantRepository,
        platform: platform,
      ),
    );
  }
}
