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
import '../pdf/pdf_page.dart';
import '../platform/platform_adapter.dart';
import '../profile/preferences.dart';
import '../profile/profile_page.dart';
import '../profile/repository.dart';
import '../shell/app_shell.dart';
import '../tools/book_page.dart';
import '../tools/tools_home.dart';
import '../theme/tokens.dart';
import '../tools/repository.dart';

AppTab parseTab(String? value) => switch (value) {
  'tools' || 'diagnosis' => AppTab.tools,
  'me' => AppTab.me,
  _ => AppTab.assistant,
};

/// 全站干净转场：旧页先淡出、新页后淡入上移 6px，不横移并排，
/// 避免两套玻璃背景同屏重叠撕裂。底色不透明，不闪黑白。
class FadeThroughPageRoute extends PageRouteBuilder<void> {
  FadeThroughPageRoute({super.settings, required WidgetBuilder builder})
    : super(
        opaque: true,
        transitionDuration: const Duration(milliseconds: 260),
        reverseTransitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (context, animation, secondaryAnimation) =>
            RepaintBoundary(child: builder(context)),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          if (MediaQuery.disableAnimationsOf(context)) return child;
          return AnimatedBuilder(
            animation: Listenable.merge([animation, secondaryAnimation]),
            child: child,
            builder: (context, child) {
              const ease = Cubic(0.32, 0.72, 0, 1);
              final secondary = secondaryAnimation.value;
              // 被新页覆盖/替换时先在前 45% 淡出；新页在 35% 后才淡入，
              // 中间只剩底色，任意时刻不同时明显看见两页内容。
              final outT = ease.transform((secondary / .45).clamp(0.0, 1.0));
              final inT = ease.transform(
                ((animation.value - .35) / .65).clamp(0.0, 1.0),
              );
              final opacity = secondary > 0 ? 1 - outT : inT;
              return Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(color: Tokens.palette(context).bg),
                  Opacity(
                    opacity: opacity.clamp(0.0, 1.0),
                    child: Transform.translate(
                      offset: Offset(0, secondary > 0 ? 0 : 6 * (1 - inT)),
                      child: Transform.scale(
                        scale: secondary > 0 ? 1 : .995 + .005 * inT,
                        child: child,
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      );
}

/// 瞬间切换路由：原站 tab/工具工作区是 display 显隐，没有路由
/// 转场——动效在页内（tabIn 250ms / panelIn 280ms / fly-card
/// 150ms）。旧页同帧消失、新页同帧出现，不淡出不覆盖。
class InstantPageRoute extends PageRouteBuilder<void> {
  InstantPageRoute({super.settings, required WidgetBuilder builder})
    : super(
        opaque: true,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (context, animation, secondaryAnimation) =>
            RepaintBoundary(child: builder(context)),
        transitionsBuilder: (context, animation, secondaryAnimation, child) =>
            child,
      );
}

abstract final class AppRouter {
  // /login、/register、/recover、/account 是正常邮箱账号系统；
  // 生产入口先过站点门，未登录时门后显示登录页（内嵌导航）。
  static const authPaths = {'/login', '/register', '/recover', '/account'};
  static const tools = {'mistakes', 'notes', 'dict', 'kb', 'diagnosis'};

  static bool isRecovery(String name) => _target(_uri(name)) == '/recover';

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
      // 独立收藏页是原站死代码（Favorites.tsx 未被 App.tsx 引用，
      // 个人中心只有 profile/settings/report）：view=favorites
      // 不可达，落回个人中心主页，不再渲染收藏页。
      'me' when const {'report', 'settings'}.contains(query['view']) =>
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
    final recent = arguments is List<String>
        ? arguments
        : arguments is ToolFlyTransition
        ? arguments.recentTitles
        : <String>[];
    final auth = identical(repository, const UnavailableAuthRepository())
        ? null
        : repository;
    final prefs = preferences ?? ProfilePreferences();
    final conversation = uri.queryParameters['conv']?.trim();
    Widget diagnosis(BuildContext context, ModelOption option) => DiagnosisPage(
      repository: diagnosisRepository,
      askModel: DiagnosisAskModel(
        providerId: option.id,
        storedModelName: option.name,
      ),
      onExplain: (topic) {
        // 不 pop 诊断页：结果状态留在导航栈下，助手页预填问题不自动发，
        // 返回仍是查漏结果（原站 tab 常驻显隐的等价行为）。
        Navigator.of(context)
            .pushNamed('/assistant', arguments: (topic: topic));
      },
      onOpenTextbook: (request) {
        final source = kbRepository;
        final book = source is KbPdfBookSource
            ? (source as KbPdfBookSource).pdfBook(request.book)
            : null;
        if (book == null) return;
        Navigator.of(context).push(
          FadeThroughPageRoute(
            builder: (_) => PdfPage(
              title: request.overlayTitle,
              book: book,
              initialPage: request.pdfPage,
              bookPage: request.bookPage,
              lastBookPage: request.lastBookPage,
            ),
          ),
        );
      },
    );
    Widget page(BuildContext context, String target) => switch (target) {
      '/login' => LoginPage(repository: repository),
      '/register' => RegisterPage(repository: repository),
      '/recover' => RecoverPage(repository: repository),
      '/account' => AccountPage(repository: repository),
      'dict' || 'kb' => Column(
        children: [
          SafeArea(bottom: false, child: ToolsWorkspaceBar(active: target)),
          Expanded(
            // panelIn 只动面板，顶栏 chip 栏不动（原站同款）
            child: ToolPanelIn(
              child: target == 'dict'
                  ? DictionaryPage(repository: dictionaryRepository)
                  : KbPage(repository: kbRepository, recentTitles: recent),
            ),
          ),
          Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.sizeOf(context).width < 1024 ? 64 : 0,
            ),
            child: const ToolsQuoteBar(),
          ),
        ],
      ),
      'mistakes' || 'notes' => BookPage(
        book: Book.values.byName(target),
        repository: toolsRepository,
        platform: platform,
      ),
      'settings' || 'report' => TabOverlay(
        tab: AppTab.me,
        meView: ShellMeView.values.byName(target),
        profileRepository: profileRepository,
        child: ProfilePage(
          view: target,
          desktop: MediaQuery.sizeOf(context).width >= 1024,
          preferences: prefs,
          authRepository: auth,
          repository: profileRepository,
        ),
      ),
      // 原站 brief-overlay 只盖聊天区，底部导航仍在（P-60 基线）；桌面无底栏
      'briefing' => TabOverlay(
        tab: AppTab.assistant,
        profileRepository: profileRepository,
        child: BriefingPage(
          repository: briefingRepository,
          platform: platform,
          initial: switch (settings.arguments) {
            final BriefingEntry entry => entry,
            _ => null,
          },
        ),
      ),
      'diagnosis' =>
        model == null
            ? diagnosis(context, builtInModels.options.first)
            : ValueListenableBuilder(
                valueListenable: model,
                builder: (context, option, child) => diagnosis(context, option),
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
    };
    // 工具工作区与主 tab：原站 display 显隐瞬间切换，动效在页内
    // （panelIn/fly-card/tabIn）；查漏卡片不飞（原站切 tab）。
    if (tools.contains(target)) {
      final fly = arguments is ToolFlyTransition && target != 'diagnosis'
          ? arguments
          : null;
      return InstantPageRoute(
        settings: settings,
        builder: (context) {
          final workspace = TabOverlay(
            tab: AppTab.tools,
            profileRepository: profileRepository,
            child: ToolsWorkspace(initial: target, builder: page),
          );
          return fly == null
              ? workspace
              : ToolFlyOverlay(data: fly, child: workspace);
        },
      );
    }
    if (const {'assistant', 'tools', 'me'}.contains(target) &&
        arguments is! AssistantFavorite) {
      return InstantPageRoute(
        settings: settings,
        builder: (context) => page(context, target),
      );
    }
    return FadeThroughPageRoute(
      settings: settings,
      builder: (context) => page(context, target),
    );
  }
}
