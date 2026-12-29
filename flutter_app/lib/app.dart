import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'api/api_client.dart';
import 'api/http_api_client.dart';
import 'assistant/http_transport.dart';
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

/// 生产装配（集成线）：八仓储共用同一个 [CachedProfileSessionStore]；
/// 账号/统计/查漏共用同一个 [HttpApiClient]，助手走独立流式传输
/// 但共享同一会话快照。
/// - client 的 headersProvider 每次请求从 store 现读
///   x-profile-id/x-profile-token，登录/登出立刻生效不缓存旧头；
/// - 查漏走 client.request（同一传输、同一鉴权头）；
/// - 助手 profileId/headers 取 store 的同步快照（main 启动先
///   [prime] 预热），流式传输走平台真实实现（Web fetch
///   ReadableStream + abort，原生 dart:io）。
/// 新账号邮箱规格（邮箱+验证码登录、验邮注册、欢迎信、找回密码）
/// 现有后端不存在，HttpAuthRepository 对应方法如实 unavailable，
/// 不编假流程。站点密码门（need_site_password）暂无 UI，
/// 只以错误文案呈现，登记待做。
class ProductionWiring {
  ProductionWiring._({
    required this.store,
    required this.client,
    required this.authRepository,
    required this.profileRepository,
    required this.diagnosisRepository,
    required this.assistantRepository,
    required this.toolsRepository,
    required this.dictionaryRepository,
    required this.kbRepository,
    required this.briefingRepository,
  });

  final CachedProfileSessionStore store;
  final HttpApiClient client;
  final HttpAuthRepository authRepository;
  final HttpProfileRepository profileRepository;
  final HttpDiagnosisRepository diagnosisRepository;
  final HttpAssistantRepository assistantRepository;
  final HttpToolsRepository toolsRepository;
  final HttpDictionaryRepository dictionaryRepository;
  final HttpKbRepository kbRepository;
  final HttpBriefingRepository briefingRepository;

  /// 预热会话快照，让助手仓储同步回调一开始就拿到已登录账号。
  Future<void> prime() => store.refresh();

  LinverseApp app({String? initialRoute}) => LinverseApp(
    initialRoute: initialRoute,
    repository: authRepository,
    profileRepository: profileRepository,
    diagnosisRepository: diagnosisRepository,
    assistantRepository: assistantRepository,
    toolsRepository: toolsRepository,
    dictionaryRepository: dictionaryRepository,
    kbRepository: kbRepository,
    briefingRepository: briefingRepository,
  );
}

ProductionWiring createProductionWiring({
  ProfileSessionStore? sessionStore,
  HttpTransport? transport,
  AssistantHttpTransport? assistantTransport,
  ApiConfig config = const ApiConfig(),
}) {
  final store = CachedProfileSessionStore(
    sessionStore ?? createProfileSessionStore(),
  );
  final client = HttpApiClient(
    config: config,
    transport: transport,
    headersProvider: () => profileAuthHeaders(store),
  );
  // 助手仓储自己拼 `$baseUrl/api/ask`，base 不许带尾斜杠或 /api 后缀
  // （HttpApiClient 两种都容忍，这里归一到站点根）。
  final assistantBase = config.baseUrl
      .replaceFirst(RegExp(r'/+$'), '')
      .replaceFirst(RegExp(r'/api$'), '');
  return ProductionWiring._(
    store: store,
    client: client,
    authRepository: HttpAuthRepository(client, sessionStore: store),
    profileRepository: HttpProfileRepository(client, sessionStore: store),
    diagnosisRepository: HttpDiagnosisRepository(transport: client.request),
    assistantRepository: HttpAssistantRepository(
      transport: assistantTransport ?? createAssistantHttpTransport(),
      profileId: () => store.profileId,
      headers: () => store.authHeaders,
      baseUrl: assistantBase,
      // 会话/模型/存错题走同一 JSON 客户端与会话 store；
      // 收藏走本地存储（Web 与原站共用 localStorage 键）。
      client: client,
      sessionStore: store,
    ),
    toolsRepository: HttpToolsRepository(client, sessionStore: store),
    dictionaryRepository: HttpDictionaryRepository(
      client,
      sessionStore: store,
    ),
    kbRepository: HttpKbRepository(client),
    briefingRepository: HttpBriefingRepository(client),
  );
}

class LinverseApp extends StatefulWidget {
  /// 生产默认入口：八仓储接真实后端（共用 store/client）。
  /// 测试/预览仍可用默认构造注入假仓储或 Unavailable。
  factory LinverseApp.production({String? initialRoute}) {
    final wiring = createProductionWiring();
    // 工厂不能 await：先触发预热（本地读通常微任务级完成），
    // main 入口则 await prime() 后再 runApp，两条路都不漏。
    unawaited(wiring.prime().then((_) {}, onError: (_) {}));
    return wiring.app(initialRoute: initialRoute);
  }

  const LinverseApp({
    super.key,
    this.initialRoute,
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
  final String? initialRoute;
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
  late final String initialRoute;

  @override
  void initState() {
    super.initState();
    final uri = Uri.base;
    initialRoute =
        widget.initialRoute ??
        (kIsWeb
            ? uri.fragment.startsWith('/')
                  ? uri.fragment
                  : '${uri.path == '/index.html' ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}'
            : WidgetsBinding.instance.platformDispatcher.defaultRouteName);
    final theme = Uri.tryParse(initialRoute)?.queryParameters['forceTheme'];
    if (theme == 'dark' || theme == 'light') {
      preferences.setDark(theme == 'dark');
    }
  }

  @override
  void dispose() {
    model.dispose();
    preferences.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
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
        initialRoute: initialRoute,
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
