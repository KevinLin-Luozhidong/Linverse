import 'dart:async';
import 'dart:convert';

import 'package:flutter/cupertino.dart'
    show
        CupertinoDesktopTextSelectionToolbarButton,
        CupertinoTextSelectionToolbarButton;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import 'api/api_client.dart';
import 'api/http_api_client.dart';
import 'api/http_transport_stub.dart'
    if (dart.library.io) 'api/http_transport_io.dart'
    if (dart.library.js_interop) 'api/http_transport_web.dart'
    as http_platform;
import 'assistant/http_transport.dart';
import 'assistant/account_model.dart';
import 'assistant/repository.dart';
import 'auth/email_repository.dart';
import 'auth/login_page.dart';
import 'auth/recover_page.dart';
import 'auth/register_page.dart';
import 'auth/repository.dart';
import 'auth/session_controller.dart';
import 'briefing/repository.dart';
import 'diagnosis/repository.dart';
import 'dictionary/repository.dart';
import 'kb/repository.dart';
import 'platform/local_storage.dart';
import 'platform/platform_adapter.dart';
import 'profile/preferences.dart';
import 'profile/repository.dart';
import 'profile/settings_local.dart';
import 'routing/app_router.dart';
import 'theme/app_theme.dart';
import 'tools/repository.dart';

/// 生产装配（集成线）：仓储共用同一个数据会话
/// [CachedProfileSessionStore] 与同一个 [HttpApiClient]，助手走
/// 独立流式传输但共享同一会话快照。
/// - 正常账号系统走邮箱账号仓储（登录/注册/邮箱找回密码），
///   会话独立键名；登录成功后由 [ProvisioningAuthRepository]
///   按邮箱用户 ID 绑定数据会话。
/// - 启动先校验数据会话；没有可用数据会话就显示正常登录页，
///   不再有账号 ID 恢复/认领入口。
/// - client 的 headersProvider 每次请求从 store 现读数据会话头，
///   登录/登出立刻生效；任一请求回 401 need_profile_auth
///   都结束当前登录会话。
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
    required this.session,
  });

  final CachedProfileSessionStore store;
  final HttpApiClient client;
  final AuthRepository authRepository;
  final SessionController session;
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
    session: session,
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
  ProfileSessionStore? accountSessionStore,
  HttpTransport? transport,
  AssistantHttpTransport? assistantTransport,
  ApiConfig config = const ApiConfig(),
}) {
  final store = CachedProfileSessionStore(
    sessionStore ?? createProfileSessionStore(),
  );
  late final SessionController session;
  final local = sessionStore == null ? createLocalStorage() : InMemoryLocalStorage();
  late final EmailAuthRepository email;
  Future<void> expire(String? token) async {
    if (token != null && token == store.session?.token) await email.endSession();
  }
  final client = HttpApiClient(
    config: config,
    transport: _SessionExpiryTransport(
      transport ?? http_platform.createTransport(),
      expire,
    ),
    headersProvider: () async {
      final headers = await profileAuthHeaders(store);
      final ownerToken = SettingsLocal(local).ownerToken;
      return {
        ...headers,
        if (ownerToken.isNotEmpty) 'x-owner-token': ownerToken,
      };
    },
  );
  final dataRepository = HttpAuthRepository(client, sessionStore: store);
  email = EmailAuthRepository(
    client,
    sessionStore: accountSessionStore ?? createAccountSessionStore(),
    migrationStorage: local,
    onSessionEnded: () async {
      await store.clear();
      SettingsLocal(local).setOwnerToken('');
      session.showLogin();
    },
  );
  session = SessionController(
    dataRepository,
    onInvalidSession: email.endSession,
    validateAccount: () async {
      await email.stageLegacyProfile(store);
      final data = await store.read();
      final account = await email.sessionStore.read();
      if (account == null) {
        if (data != null && data.token.startsWith('email:')) await store.clear();
        return false;
      }
      if (await email.currentAccount() == null) return false;
      if (data == null || data.token != 'email:${account.token}') {
        await email.bindDataProfile(store);
      }
      return await email.sessionStore.read() == account;
    },
  );
  final authRepository = ProvisioningAuthRepository(email, dataStore: store);
  // 助手仓储自己拼 `$baseUrl/api/ask`，base 不许带尾斜杠或 /api 后缀
  // （HttpApiClient 两种都容忍，这里归一到站点根）。
  final assistantBase = config.baseUrl
      .replaceFirst(RegExp(r'/+$'), '')
      .replaceFirst(RegExp(r'/api$'), '');
  return ProductionWiring._(
    store: store,
    client: client,
    authRepository: authRepository,
    session: session,
    profileRepository: HttpProfileRepository(client, sessionStore: store, onClearSession: email.endSession),
    diagnosisRepository: HttpDiagnosisRepository(transport: client.request),
    assistantRepository: HttpAssistantRepository(
      transport: assistantTransport ?? createAssistantHttpTransport(),
      profileId: () => store.profileId,
      headers: () => store.authHeaders,
      baseUrl: assistantBase,
      aiKeyFor: (provider) =>
          SettingsLocal(createLocalStorage()).aiKey(provider, store.profileId),
      modelNameFor: (provider) =>
          SettingsLocal(createLocalStorage())
              .aiModel(provider, store.profileId),
      searchKey: () =>
          SettingsLocal(createLocalStorage()).aiKey('custom', store.profileId),
      onSessionExpired: expire,
      // 会话/模型/存错题走同一 JSON 客户端与会话 store；
      // 收藏走本地存储（Web 与原站共用 localStorage 键）。
      client: client,
      sessionStore: store,
    ),
    toolsRepository: HttpToolsRepository(client, sessionStore: store),
    dictionaryRepository: HttpDictionaryRepository(client, sessionStore: store),
    kbRepository: HttpKbRepository(client),
    briefingRepository: HttpBriefingRepository(client),
  );
}

/// 401 need_profile_auth 拦截：共用 client 的请求都在这一层过，
/// 失效时结束邮箱会话，响应照原样返回给调用方。
class _SessionExpiryTransport implements DownloadTransport {
  _SessionExpiryTransport(this.inner, this.onSessionExpired);

  final HttpTransport inner;
  final Future<void> Function(String?) onSessionExpired;

  @override
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
    DownloadProgress? onProgress,
  }) async {
    final transport = inner;
    final response = onProgress != null && transport is DownloadTransport
        ? await transport.send(
            method: method,
            uri: uri,
            headers: headers,
            body: body,
            bodyBytes: bodyBytes,
            onProgress: onProgress,
          )
        : await inner.send(
            method: method,
            uri: uri,
            headers: headers,
            body: body,
            bodyBytes: bodyBytes,
          );
    if (response.statusCode == 401) {
      try {
        final data = jsonDecode(response.body);
        if (data is Map && data['error'] == 'need_profile_auth') {
          await onSessionExpired(headers['x-profile-token']);
        }
      } on FormatException {
        // 非 JSON 响应交给调用方按原错误处理。
      }
    }
    return response;
  }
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
    this.localStorage,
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
    this.session,
  });
  final AuthRepository repository;

  /// 生产装配的会话控制器；null 时不做会话拦截，供测试/预览直达。
  final SessionController? session;
  final LocalStorage? localStorage;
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

/// 记下当前路由名：会话校验/切账号重挂载 Navigator 时回到原地，
/// 对应原站 App 组件常驻、tab 状态不因未登录屏切换丢失。
class _RouteTracker extends NavigatorObserver {
  String? lastRoute;

  void _record(Route<dynamic>? route) {
    final name = route?.settings.name;
    if (name != null && name.isNotEmpty) lastRoute = name;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _record(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _record(newRoute);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _record(previousRoute);
}

class _LinverseAppState extends State<LinverseApp> {
  late final local = SettingsLocal(widget.localStorage ?? createLocalStorage());
  late final model = AccountModel(local);
  int settingsGeneration = 0;
  String? loadedProfile;
  final preferences = ProfilePreferences();
  final routeTracker = _RouteTracker();
  final _authNavKey = GlobalKey<NavigatorState>();
  late String initialRoute;
  bool _recoverAtLogin = false;
  String _selectedText = '';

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
      preferences.forcedTheme = theme;
      preferences.setDark(theme == 'dark');
    }
    preferences.onModelSaved = (pid, endpoint) {
      if (mounted && model.profileId == pid) {
        model.revision++;
        model.restore(pid, endpoint);
      }
    };
    final pid = widget.session?.profileId ?? local.profileId;
    _restore(pid);
    _loadAccount();
    widget.session?.addListener(_onSessionChanged);
    widget.session?.start();
  }

  void _onSessionChanged() {
    if (!mounted) return;
    final session = widget.session!;
    if (session.needsLogin && AppRouter.isRecovery(initialRoute)) {
      _recoverAtLogin = true;
      initialRoute = '/';
    } else if (!session.needsLogin && !session.checkingSession) {
      _recoverAtLogin = false;
    }
    _loadAccount();
    setState(() {});
  }

  void _restore(String? pid) {
    model.restore(pid);
    final cached = pid == null ? const <String, String>{} : local.appearance(pid);
    preferences.applyAppearance(cached['fontSize'] ?? 'medium', cached['theme'] ?? 'system');
  }

  Future<void> _loadAccount() async {
    final source = widget.profileRepository;
    if (source is! SettingsRepository) return;
    final session = widget.session;
    if (session != null && (session.checkingSession || session.needsLogin)) {
      settingsGeneration++;
      loadedProfile = null;
      if (session.needsLogin) _restore(null);
      return;
    }
    if (loadedProfile != null && loadedProfile == session?.profileId) return;
    final generation = ++settingsGeneration;
    final revision = model.revision;
    bool stale() => !mounted || generation != settingsGeneration;
    try {
      final settings = source as SettingsRepository;
      final pid = session?.profileId ?? await settings.currentProfileId();
      if (stale() || pid == null) return;
      loadedProfile = pid;
      if (model.profileId != pid) _restore(pid);
      final appearance = preferences.appearanceRevision;
      final data = await settings.loadSettings(pid);
      if (stale()) return;
      if (preferences.appearanceRevision == appearance) {
        final size = data.fontSize ?? 'medium';
        final theme = data.theme ?? 'system';
        local.cacheAppearance(pid, size, theme);
        preferences.applyAppearance(size, theme);
      }
      if (model.revision != revision) return;
      local.seedCustomModel(pid, data.aiModel, data.aiEndpoint);
      if (!local.hasManualModelChoice(pid)) {
        final provider = data.aiProvider ?? '';
        final fallback = provider.isEmpty || provider == 'demo' ||
            (provider == 'custom' && local.aiKey('custom', pid).isEmpty);
        local.setCurrentModel(fallback ? 'gpt' : provider, pid);
      }
      model.restore(pid, data.aiEndpoint ?? '');
    } catch (_) {
      if (!stale()) loadedProfile = null;
    }
  }

  @override
  void dispose() {
    widget.session?.removeListener(_onSessionChanged);
    model.dispose();
    preferences.dispose();
    super.dispose();
  }

  /// 会话屏优先于主界面：校验中 > 未登录登录页 > 主界面。
  /// 未登录屏内嵌一个小导航，登录/注册/邮箱找回密码三页互通，
  /// 登录成功回调会话控制器重新校验后进主界面。
  Widget? _authScreen() {
    final session = widget.session;
    if (session == null) return null;
    if (session.checkingSession) return const SessionLoadingScreen();
    if (!session.needsLogin) return null;
    return Navigator(
        key: _authNavKey,
        initialRoute: _recoverAtLogin ? '/recover' : '/login',
        onGenerateRoute: (settings) => FadeThroughPageRoute(
          settings: settings,
          builder: (context) => switch (settings.name) {
            '/register' => RegisterPage(
              repository: widget.repository,
              onAuthenticated: session.refreshAfterLogin,
            ),
            '/recover' => RecoverPage(repository: widget.repository),
            _ => LoginPage(
              repository: widget.repository,
              onLoggedIn: session.refreshAfterLogin,
            ),
          },
        ),
      );
  }

  Widget _selectionMenu(BuildContext context, SelectableRegionState region) {
    final actions = <String, VoidCallback?>{
      for (final item in region.contextMenuButtonItems)
        if (item.kind == ContextMenuButtonKind.copy)
          '复制': item.onPressed
        else if (item.kind == ContextMenuButtonKind.selectAll)
          '全选': item.onPressed,
      '分享': () async {
        final text = _selectedText;
        region.hideToolbar();
        region.clearSelection();
        if (text.isEmpty) return;
        try {
          await widget.platform.shareText(text);
        } catch (_) {
          await Clipboard.setData(ClipboardData(text: text));
        }
      },
    };
    final theme = Theme.of(context);
    Widget button(int index, MapEntry<String, VoidCallback?> action) {
      final label = Text(action.key, style: theme.textTheme.bodyMedium);
      return switch (theme.platform) {
        TargetPlatform.iOS => CupertinoTextSelectionToolbarButton(
          onPressed: action.value,
          child: label,
        ),
        TargetPlatform.macOS => CupertinoDesktopTextSelectionToolbarButton(
          onPressed: action.value,
          child: label,
        ),
        TargetPlatform.android ||
        TargetPlatform.fuchsia => TextSelectionToolbarTextButton(
          padding: TextSelectionToolbarTextButton.getPadding(
            index,
            actions.length,
          ),
          onPressed: action.value,
          child: label,
        ),
        TargetPlatform.windows ||
        TargetPlatform.linux => DesktopTextSelectionToolbarButton(
          onPressed: action.value,
          child: label,
        ),
      };
    }

    return AdaptiveTextSelectionToolbar(
      anchors: region.contextMenuAnchors,
      children: [
        for (final (index, action) in actions.entries.indexed)
          button(index, action),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: preferences,
      builder: (context, child) => MaterialApp(
        // 会话校验/切账号后按账号重挂载主界面（原站 tabview key 带
        // profileId，账号变了各页重新拉数据）；未登录屏内状态保留。
        key: ValueKey(switch (widget.session) {
          null => 'app',
          final session when session.checkingSession || session.needsLogin =>
            'auth',
          final session => 'app-${session.profileId}',
        }),
        title: 'Linverse',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: preferences.mode,
        navigatorObservers: [routeTracker],
        builder: (context, child) {
          // 会话屏替换 Navigator（主界面不挂载、不发请求），但输入框
          // 选区需要 Overlay 祖先，单独给会话屏套一层 Overlay。
          final authScreen = _authScreen();
          final session = widget.session;
          final content = authScreen == null
              ? child!
              : Overlay(
                  // Overlay 只认首次 initialEntries，会话状态变了靠
                  // key 重挂载换屏；同一屏内状态保留。
                  key: ValueKey(
                    'auth-${session!.needsLogin}-${session.checkingSession}',
                  ),
                  initialEntries: [
                    OverlayEntry(builder: (context) => authScreen),
                  ],
                );
          final selectable = Overlay.wrap(
            child: SelectionArea(
              onSelectionChanged: (selection) =>
                  _selectedText = selection?.plainText ?? '',
              contextMenuBuilder: _selectionMenu,
              child: content,
            ),
          );
          // 连续字号 scale（滑杆 0.85–1.3，三档为快捷点）实时生效；
          // 标准 1.0 时不套 MediaQuery，保留系统字号缩放。
          return preferences.fontScale == FontSize.standard.scale
              ? selectable
              : MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    textScaler: TextScaler.linear(preferences.fontScale),
                  ),
                  child: selectable,
                );
        },
        initialRoute: routeTracker.lastRoute ?? initialRoute,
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
