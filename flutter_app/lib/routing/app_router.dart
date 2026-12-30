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

/// 卡片/chip 放大成目标页（重做版，2026-12-30 用户判上一版差）。
///
/// 上一版差在哪：480ms 太慢；克隆卡用 rect 拉伸重排版，内容被
/// Spacer 撑成空白大卡；目标页 50% 后才淡入，前半程只有一张
/// 空卡在涨；顶部 chip 切换时旧页还反向缩回、新页同时放大打架。
///
/// 重做按原站数值与手感（frontend/src/pages/Tools.tsx fly-card
/// 150ms + styles.css --ease cubic-bezier(0.32,0.72,0,1)，
/// panelIn 280ms）：卡片 340ms、chip 280ms 快速放大，不拖。
/// 目标页从第一帧就在放大中的圆角窗口里（ClipPath 裁剪，
/// 内容按最终版式、不拉伸不变形），克隆卡内容不缩放不重排、
/// 只在原位快速淡出，卡面随窗口扩大淡掉，目标页同步显现——
/// 是卡片本身长成页面，不是空白卡盖上去再换页。
/// 路由不透明关闭：窗口外仍看得见工具首页/上一工具页，
/// 返回时窗口缩回卡片原位，首页在外面等着，不闪底色。
/// chip 互切/切 tab 时旧页不反向缩回（suppressReverseShrink），
/// 静止垫在新窗口下面，新页长满即接管，不双向打架。
class CardExpandPageRoute extends PageRouteBuilder<void> {
  CardExpandPageRoute({
    super.settings,
    required this.data,
    required WidgetBuilder builder,
  }) : super(
         opaque: false,
         transitionDuration: Duration(milliseconds: data.fromChip ? 280 : 340),
         reverseTransitionDuration: Duration(
           milliseconds: data.fromChip ? 300 : 320,
         ),
         pageBuilder: (context, animation, secondaryAnimation) =>
             RepaintBoundary(child: builder(context)),
         transitionsBuilder: (context, animation, secondaryAnimation, child) {
           if (MediaQuery.disableAnimationsOf(context)) return child;
           return AnimatedBuilder(
             animation: Listenable.merge([animation, secondaryAnimation]),
             child: child,
             builder: (context, child) {
               const ease = Cubic(0.32, 0.72, 0, 1); // 原站 --ease
               final raw = animation.value.clamp(0.0, 1.0);
               final secondary = secondaryAnimation.value;
               // 被下一页覆盖（PDF/助手等 push 上来）：整页先淡出，
               // 不缩回、不与新页并排。
               if (secondary > 0) {
                 final out = ease.transform((secondary / .45).clamp(0.0, 1.0));
                 return Opacity(opacity: 1 - out, child: child);
               }
               // chip 互切/切 tab：旧页静止垫底，等新窗口长满接管，
               // 不反向缩回与新页放大打架。
               if (ToolExpandTransition.suppressReverseShrink &&
                   animation.status == AnimationStatus.reverse) {
                 return child!;
               }
               if (raw >= 1) return child!;
               final t = ease.transform(raw);
               final colors = Tokens.palette(context);
               final size = MediaQuery.sizeOf(context);
               final full = Offset.zero & size;
               final rect = Rect.lerp(data.source, full, t)!;
               final radius = (data.fromChip ? 18.0 : 28.0) * (1 - t);
               // 克隆卡面：10%–55% 淡掉，放大过程看得见，目标页
               // 同步透显、无空白期；内容淡得更快（前 35%），
               // 不拉伸、不重排。
               final surfaceOpacity =
                   1 - ease.transform(((raw - .10) / .45).clamp(0.0, 1.0));
               final contentOpacity =
                   1 - ease.transform((raw / .35).clamp(0.0, 1.0));
               final startColor = data.fromChip
                   ? Color.alphaBlend(colors.blueSoft, colors.bg)
                   : Color.alphaBlend(colors.card, colors.bg);
               return Stack(
                 fit: StackFit.expand,
                 children: [
                   // 目标页：最终版式，只被放大中的圆角窗口裁剪显现
                   ClipPath(
                     key: const ValueKey('tool-expand-clip'),
                     clipper: _ExpandClipper(rect, radius),
                     child: child,
                   ),
                   if (surfaceOpacity > 0)
                     Positioned.fromRect(
                       rect: rect,
                       child: IgnorePointer(
                         child: Opacity(
                           opacity: surfaceOpacity.clamp(0.0, 1.0),
                           child: Container(
                             key: const ValueKey('tool-expand-clone'),
                             decoration: BoxDecoration(
                               color: startColor,
                               border: Border.all(
                                 color: data.fromChip
                                     ? colors.blue
                                     : colors.line,
                                 width: data.fromChip ? 1.5 : 1,
                               ),
                               borderRadius: BorderRadius.circular(radius),
                               boxShadow: [
                                 BoxShadow(
                                   color: colors.cardShadow,
                                   offset: const Offset(0, 12),
                                   blurRadius: 32,
                                 ),
                               ],
                             ),
                             // 内容固定原卡尺寸锚在左上，不随窗口拉伸
                             child: OverflowBox(
                               alignment: Alignment.topLeft,
                               minWidth: data.source.width,
                               maxWidth: data.source.width,
                               minHeight: data.source.height,
                               maxHeight: data.source.height,
                               child: Opacity(
                                 opacity: contentOpacity.clamp(0.0, 1.0),
                                 child: data.fromChip
                                     ? _chipClone(data, colors)
                                     : _cardClone(data, colors),
                               ),
                             ),
                           ),
                         ),
                       ),
                     ),
                 ],
               );
             },
           );
         },
       );
  final ToolExpandTransition data;

  static Widget _chipClone(ToolExpandTransition data, GlassPalette colors) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(left: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            LineIcon(data.icon, size: 14, color: colors.blueDeep),
            const SizedBox(width: 6),
            Text(
              data.name,
              maxLines: 1,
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
      ),
    );
  }

  static Widget _cardClone(ToolExpandTransition data, GlassPalette colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(25, 31, 25, 27),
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
            maxLines: 2,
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
}

/// 放大窗口裁剪：目标页只在 rect 圆角矩形内可见，
/// rect 从卡片/chip 位置长到全屏，圆角同步收掉。
class _ExpandClipper extends CustomClipper<Path> {
  const _ExpandClipper(this.rect, this.radius);
  final Rect rect;
  final double radius;

  @override
  Path getClip(Size size) => Path()
    ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));

  @override
  bool shouldReclip(_ExpandClipper old) =>
      old.rect != rect || old.radius != radius;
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
    if (arguments is ToolExpandTransition && tools.contains(target)) {
      return CardExpandPageRoute(
        settings: settings,
        data: arguments,
        builder: page,
      );
    }
    return FadeThroughPageRoute(settings: settings, builder: page);
  }
}
