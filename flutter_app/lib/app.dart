import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'assistant/models.dart';
import 'assistant/repository.dart';
import 'auth/repository.dart';
import 'briefing/repository.dart';
import 'diagnosis/repository.dart';
import 'dictionary/repository.dart';
import 'kb/repository.dart';
import 'platform/platform_adapter.dart';
import 'profile/preferences.dart';
import 'profile/repository.dart';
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
    this.briefingRepository = const UnavailableBriefingRepository(),
    this.diagnosisRepository = const UnavailableDiagnosisRepository(),
    this.profileRepository = const UnavailableProfileRepository(),
    this.platform = const PlatformAdapter(),
  });
  final AuthRepository repository;
  final AssistantRepository assistantRepository;
  final ToolsRepository toolsRepository;
  final DictionaryRepository dictionaryRepository;
  final KbRepository kbRepository;
  final BriefingRepository briefingRepository;
  final DiagnosisRepository diagnosisRepository;
  final ProfileRepository profileRepository;
  final PlatformAdapter platform;

  @override
  State<LinverseApp> createState() => _LinverseAppState();
}

class _LinverseAppState extends State<LinverseApp> {
  final model = ValueNotifier(builtInModels.options.first);
  final preferences = ProfilePreferences();

  @override
  void dispose() {
    model.dispose();
    preferences.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final uri = kIsWeb ? Uri.base : Uri();
    final path = AppRouter.authPaths.contains(uri.path) ? uri.path : null;
    return ListenableBuilder(
      listenable: preferences,
      builder: (context, child) => MaterialApp(
        title: 'Linverse',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: preferences.mode,
        builder: (context, child) => preferences.size == FontSize.standard
            ? child!
            : MediaQuery.withClampedTextScaling(
                minScaleFactor: preferences.size.scale,
                child: child!,
              ),
        initialRoute:
            path ??
            (uri.query.isEmpty || uri.fragment.startsWith('/')
                ? null
                : '/?${uri.query}'),
        onGenerateInitialRoutes: (name) => AppRouter.initialRoutes(
          name,
          briefingRepository: widget.briefingRepository,
          profileRepository: widget.profileRepository,
          preferences: preferences,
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
          briefingRepository: widget.briefingRepository,
          profileRepository: widget.profileRepository,
          preferences: preferences,
          model: model,
          diagnosisRepository: widget.diagnosisRepository,
          dictionaryRepository: widget.dictionaryRepository,
          kbRepository: widget.kbRepository,
          repository: widget.repository,
          toolsRepository: widget.toolsRepository,
          assistantRepository: widget.assistantRepository,
          platform: widget.platform,
        ),
      ),
    );
  }
}
