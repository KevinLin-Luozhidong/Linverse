import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'assistant/models.dart';
import 'assistant/repository.dart';
import 'auth/repository.dart';
import 'diagnosis/repository.dart';
import 'dictionary/repository.dart';
import 'kb/repository.dart';
import 'platform/platform_adapter.dart';
import 'routing/app_router.dart';
import 'theme/app_theme.dart';
import 'tools/repository.dart';

class LinverseApp extends StatefulWidget {
  const LinverseApp({
    super.key,
    this.repository = const UnavailableAuthRepository(),
    this.assistantRepository = const UnavailableAssistantRepository(),
    this.toolsRepository = const UnavailableToolsRepository(),
    this.dictionaryRepository = const UnavailableDictionaryRepository(),
    this.kbRepository = const UnavailableKbRepository(),
    this.diagnosisRepository = const UnavailableDiagnosisRepository(),
    this.platform = const PlatformAdapter(),
  });
  final AuthRepository repository;
  final AssistantRepository assistantRepository;
  final ToolsRepository toolsRepository;
  final DictionaryRepository dictionaryRepository;
  final KbRepository kbRepository;
  final DiagnosisRepository diagnosisRepository;
  final PlatformAdapter platform;

  @override
  State<LinverseApp> createState() => _LinverseAppState();
}

class _LinverseAppState extends State<LinverseApp> {
  final model = ValueNotifier(builtInModels.options.first);

  @override
  void dispose() {
    model.dispose();
    super.dispose();
  }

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
        model: model,
        diagnosisRepository: widget.diagnosisRepository,
        dictionaryRepository: widget.dictionaryRepository,
        kbRepository: widget.kbRepository,
        repository: widget.repository,
        toolsRepository: widget.toolsRepository,
        assistantRepository: widget.assistantRepository,
        platform: widget.platform,
      ),
      onGenerateRoute: (settings) => AppRouter.generate(
        settings,
        model: model,
        diagnosisRepository: widget.diagnosisRepository,
        dictionaryRepository: widget.dictionaryRepository,
        kbRepository: widget.kbRepository,
        repository: widget.repository,
        toolsRepository: widget.toolsRepository,
        assistantRepository: widget.assistantRepository,
        platform: widget.platform,
      ),
    );
  }
}
