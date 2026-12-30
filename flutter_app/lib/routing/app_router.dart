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
import '../theme/glass.dart' show GlassBlur;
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

/// 卡片/chip 渐渐放大成整页（2026-12-30 用户令；此前三版教训：
/// 480ms 空卡拉伸、340ms 裁剪窗口+原站 ease 前冲、原站 fly-card
/// 缩小飞入，用户都要的是「渐渐放大感」）。
///
/// 做法：窗口 rect 从卡片/chip 原位慢慢长满全屏，目标页内容
/// 本身同步缩放长大（scale 从卡宽/屏宽 → 1），不是静态内容被
/// 窗口揭开——眼睛能一路追着它长。450ms（chip 400ms、返回 380ms；
/// 950ms 动画对了、700/600ms 用户仍嫌慢），曲线 Cubic(0.3,0,0.7,1)
/// 接近匀速慢起慢收，全程看得见在长。
///
/// 错位乱码修（2026-12-31 用户录屏）：①目标页不套 RepaintBoundary
/// ——边界缓存 1x 栅格再被 transform 缩放，文字整段发糊像乱码；
/// 去掉后每帧按缩放尺寸重绘矢量文字，保持清晰。②克隆卡内容与
/// 卡面分开淡：内容 0–18% 先淡完，卡面保持不透明盖住目标页，
/// 18–48% 才淡卡面——任何一帧都不会有克隆文字和页面文字重叠
/// 双影。③克隆内容随窗口同比例放大，不再钉在左上角与长大的
/// 卡面错位。
///
/// 防卡：转场期间暂停全站玻璃 BackdropFilter 模糊（每帧重采样
/// 整页是卡顿主因），克隆卡无大阴影模糊。
/// 返回反向缩回卡片原位；chip 互切旧页静止垫底不打架。
class CardExpandPageRoute extends PageRouteBuilder<void> {
  CardExpandPageRoute({
    super.settings,
    required this.data,
    required WidgetBuilder builder,
  }) : super(
         opaque: false,
         transitionDuration: Duration(milliseconds: data.fromChip ? 400 : 450),
         reverseTransitionDuration: const Duration(milliseconds: 380),
         // 不套 RepaintBoundary：缓存栅格被缩放会糊字（错位乱码感）。
         pageBuilder: (context, animation, secondaryAnimation) =>
             builder(context),
         transitionsBuilder: (context, animation, secondaryAnimation, child) =>
             child,
       );

  final ToolExpandTransition data;
  bool _counted = false;

  void _begin() {
    if (_counted) return;
    _counted = true;
    ToolExpandTransition.activeCount++;
    GlassBlur.suspend();
  }

  void _end() {
    if (!_counted) return;
    _counted = false;
    ToolExpandTransition.activeCount--;
    GlassBlur.resume();
  }

  @override
  void install() {
    super.install();
    _begin();
    animation!.addStatusListener((status) {
      switch (status) {
        case AnimationStatus.forward:
        case AnimationStatus.reverse:
          _begin();
        case AnimationStatus.completed:
        case AnimationStatus.dismissed:
          _end();
      }
    });
  }

  @override
  void dispose() {
    _end();
    super.dispose();
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return AnimatedBuilder(
      animation: Listenable.merge([animation, secondaryAnimation]),
      child: child,
      builder: (context, child) => LayoutBuilder(
        builder: (context, constraints) {
          final raw = animation.value.clamp(0.0, 1.0);
          // 被下一页覆盖 / chip 互切的旧页：静止垫底不叠动画。
          // 全程保持同一棵树（Stack>窗口>缩放>页），长满后也不
          // 换结构——换结构会让整页状态重建（滚动/草稿全丢、
          // 结束瞬间跳一下），是此前卡顿跳动来源之一。
          final settled =
              raw >= 1 ||
              secondaryAnimation.value > 0 ||
              (animation.status == AnimationStatus.reverse &&
                  identical(ToolExpandTransition.suppressReverseRoute, this));
          const ease = Cubic(0.3, 0, 0.7, 1); // 接近匀速慢放，渐渐长
          final t = settled ? 1.0 : ease.transform(raw);
          final colors = Tokens.palette(context);
          final size = constraints.biggest;
          final full = Offset.zero & size;
          final rect = Rect.lerp(data.source, full, t)!;
          final radius = (data.fromChip ? 18.0 : 28.0) * (1 - t);
          // 内容缩放：与窗口同速长大，窗口宽恒等于缩放后页宽。
          final scale = rect.width / size.width;
          // 克隆内容 0–18% 先淡完（此间卡面不透明，目标页文字不
          // 透出）；卡面 18–48% 再淡。两段不重叠，杜绝双影乱码。
          final surfaceAlpha = settled
              ? 0.0
              : 1 - ease.transform(((raw - .18) / .3).clamp(0.0, 1.0));
          final contentAlpha = 1 - (raw / .18).clamp(0.0, 1.0);
          // 克隆内容随窗口同比例长大，与卡面不错位。
          final cloneScale = rect.width / data.source.width;
          final startColor = data.fromChip
              ? Color.alphaBlend(colors.blueSoft, colors.bg)
              : Color.alphaBlend(colors.card, colors.bg);
          return Stack(
            fit: StackFit.expand,
            children: [
              // 首页在窗口外微微压暗，突出正在长大的卡。
              IgnorePointer(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: .10 * t),
                ),
              ),
              Positioned.fromRect(
                rect: rect,
                child: IgnorePointer(
                  ignoring: !settled,
                  child: ClipRRect(
                    key: const ValueKey('tool-expand-window'),
                    borderRadius: BorderRadius.circular(radius),
                    child: OverflowBox(
                      alignment: Alignment.topLeft,
                      minWidth: size.width,
                      maxWidth: size.width,
                      minHeight: size.height,
                      maxHeight: size.height,
                      child: Transform(
                        alignment: Alignment.topLeft,
                        transform: Matrix4.diagonal3Values(scale, scale, 1),
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
              if (surfaceAlpha > 0)
                Positioned.fromRect(
                  rect: rect,
                  child: IgnorePointer(
                    child: Container(
                      key: const ValueKey('tool-expand-clone'),
                      decoration: BoxDecoration(
                        color: startColor.withValues(alpha: surfaceAlpha),
                        border: Border.all(
                          color: (data.fromChip ? colors.blue : colors.line)
                              .withValues(alpha: surfaceAlpha),
                          width: data.fromChip ? 1.5 : 1,
                        ),
                        borderRadius: BorderRadius.circular(radius),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(radius),
                        child: OverflowBox(
                          alignment: Alignment.topLeft,
                          minWidth: data.source.width,
                          maxWidth: data.source.width,
                          minHeight: data.source.height,
                          maxHeight: data.source.height,
                          child: contentAlpha <= 0
                              ? null
                              : Transform(
                                  alignment: Alignment.topLeft,
                                  transform: Matrix4.diagonal3Values(
                                    cloneScale,
                                    cloneScale,
                                    1,
                                  ),
                                  child: Opacity(
                                    opacity: contentAlpha,
                                    child: data.fromChip
                                        ? _chipClone(colors)
                                        : _cardClone(colors),
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _chipClone(GlassPalette colors) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 7, 14, 7),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        LineIcon(data.icon, size: 14, color: colors.blueDeep),
        const SizedBox(width: 6),
        Text(
          data.name,
          maxLines: 1,
          softWrap: false,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: colors.blueDeep,
            height: 1.2,
            decoration: TextDecoration.none,
            fontFamily: 'NotoSansSC',
          ),
        ),
      ],
    ),
  );

  Widget _cardClone(GlassPalette colors) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 30, 24, 26),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: data.gradient,
            ),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Center(
            child: LineIcon(data.icon, size: 30, color: Colors.white),
          ),
        ),
        const Spacer(),
        Padding(
          padding: const EdgeInsets.only(top: 24, bottom: 8),
          child: Text(
            data.name,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: colors.ink,
              height: 1.2,
              decoration: TextDecoration.none,
              fontFamily: 'NotoSansSC',
            ),
          ),
        ),
        Text(
          data.desc,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14,
            color: colors.ink2,
            height: 1.7,
            decoration: TextDecoration.none,
            fontFamily: 'NotoSansSC',
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 18),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                data.count,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: colors.blueDeep,
                  decoration: TextDecoration.none,
                  fontFamily: 'NotoSansSC',
                ),
              ),
              const SizedBox(width: 4),
              LineIcon(LineIconName.chev, size: 16, color: colors.blueDeep),
            ],
          ),
        ),
      ],
    ),
  );
}

abstract final class AppRouter {
  // /login、/register、/recover、/account 是正常邮箱账号系统；
  // 生产入口先过站点门，未登录时门后显示登录页（内嵌导航）。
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
        : arguments is ToolExpandTransition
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
    Widget page(BuildContext context) => switch (target) {
      '/login' => LoginPage(repository: repository),
      '/register' => RegisterPage(repository: repository),
      '/recover' => RecoverPage(repository: repository),
      '/account' => AccountPage(repository: repository),
      'dict' || 'kb' => TabOverlay(
        tab: AppTab.tools,
        profileRepository: profileRepository,
        child: Column(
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
      ),
      'mistakes' || 'notes' => TabOverlay(
        tab: AppTab.tools,
        profileRepository: profileRepository,
        child: BookPage(
          book: Book.values.byName(target),
          repository: toolsRepository,
          platform: platform,
        ),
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
      'diagnosis' => TabOverlay(
        tab: AppTab.tools,
        profileRepository: profileRepository,
        child: model == null
            ? diagnosis(context, builtInModels.options.first)
            : ValueListenableBuilder(
                valueListenable: model,
                builder: (context, option, child) => diagnosis(context, option),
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
    };
    // 工具工作区：点卡/chip 渐渐放大成整页（用户令）；深链直达
    // 无来源位置时瞬间切换，页内 panelIn 入场。
    if (tools.contains(target)) {
      if (arguments is ToolExpandTransition) {
        return CardExpandPageRoute(
          settings: settings,
          data: arguments,
          builder: page,
        );
      }
      return InstantPageRoute(settings: settings, builder: page);
    }
    if (const {'assistant', 'tools', 'me'}.contains(target) &&
        arguments is! AssistantFavorite) {
      return InstantPageRoute(settings: settings, builder: page);
    }
    return FadeThroughPageRoute(settings: settings, builder: page);
  }
}
