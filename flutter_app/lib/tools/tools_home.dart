import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api/api_client.dart' show ApiError;
import '../platform/local_storage.dart';
import '../theme/glass.dart';
import '../theme/glow_follow.dart';
import '../theme/tokens.dart';

/// 学习工具三页共用的原站数值（frontend/src/styles.css 逐项抄）。
/// --ease: cubic-bezier(0.32, 0.72, 0, 1)
const toolsEase = Cubic(0.32, 0.72, 0, 1);

extension ToolsPalette on GlassPalette {
  bool get isDark => bg == Tokens.dark.bg;

  /// --blue-soft / --blue-soft2（深浅两套，styles.css :root）
  Color get blueSoft => isDark
      ? const Color.fromRGBO(91, 155, 255, .14)
      : const Color.fromRGBO(59, 130, 246, .12);
  Color get blueSoft2 => isDark
      ? const Color.fromRGBO(91, 155, 255, .26)
      : const Color.fromRGBO(59, 130, 246, .20);

  /// --g3-bg（sheet 浮层底）
  Color get sheetBg => isDark
      ? const Color.fromRGBO(16, 27, 49, .72)
      : const Color.fromRGBO(255, 255, 255, .78);
}

/// 内容区限宽：平板 720、桌面 1180、宽屏 1480（styles.css 响应式段）。
double toolsContentMax(double width) => switch (width) {
  >= 1440 => 1480,
  >= 1024 => 1180,
  >= 768 => 720,
  _ => double.infinity,
};

/// 背景光晕层（body::before 加强版数值已在 Tokens.glows / glowLayers）。
class ToolsBackdrop extends StatelessWidget {
  const ToolsBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [const GlassBackground(), child],
    );
  }
}

/// 按下缩放（原站各元素 :active 的 scale 与 transition 时长逐个抄）。
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.scale,
    required this.onTap,
    required this.child,
    this.duration = const Duration(milliseconds: 150),
    this.enabled = true,
    this.semanticLabel,
  });
  final double scale;
  final VoidCallback? onTap;
  final Widget child;
  final Duration duration;
  final bool enabled;
  final String? semanticLabel;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool down = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.enabled && widget.onTap != null;
    return Semantics(
      button: true,
      label: widget.semanticLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: active ? widget.onTap : null,
        onTapDown: active ? (_) => setState(() => down = true) : null,
        onTapUp: active ? (_) => setState(() => down = false) : null,
        onTapCancel: active ? () => setState(() => down = false) : null,
        child: AnimatedScale(
          scale: down ? widget.scale : 1,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : widget.duration,
          curve: toolsEase,
          child: widget.child,
        ),
      ),
    );
  }
}

/// 原站线条图标（components.tsx PATHS，24 视图、描边、圆头）。
enum LineIconName {
  notebook,
  edit,
  dict,
  book,
  target,
  chev,
  back,
  check,
  plus,
  search,
  archive,
  pin,
  camera,
  image,
  card,
  grid,
  x,
  sparkle,
}

class LineIcon extends StatelessWidget {
  const LineIcon(
    this.name, {
    super.key,
    this.size = 22,
    this.color,
    this.strokeWidth = 2,
  });
  final LineIconName name;
  final double size;
  final Color? color;
  final double strokeWidth;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _LineIconPainter(
      name,
      color ?? DefaultTextStyle.of(context).style.color ?? Colors.black,
      strokeWidth,
    ),
  );
}

class _LineIconPainter extends CustomPainter {
  _LineIconPainter(this.name, this.color, this.strokeWidth);
  final LineIconName name;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    canvas.scale(s);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      // vector-effect: non-scaling-stroke，描边按屏幕像素算
      ..strokeWidth = strokeWidth / s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    void line(double x1, double y1, double x2, double y2) =>
        canvas.drawLine(Offset(x1, y1), Offset(x2, y2), paint);
    void path(List<Offset> pts, {bool close = false}) {
      final p = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (final pt in pts.skip(1)) {
        p.lineTo(pt.dx, pt.dy);
      }
      if (close) p.close();
      canvas.drawPath(p, paint);
    }

    void rrect(double x, double y, double w, double h, double r) =>
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, y, w, h),
            Radius.circular(r),
          ),
          paint,
        );
    void circle(double cx, double cy, double r, {bool fill = false}) => canvas
        .drawCircle(Offset(cx, cy), r, fill ? (Paint()..color = color) : paint);

    switch (name) {
      case LineIconName.notebook:
        rrect(6, 4, 12, 17, 2);
        path(const [Offset(9.6, 12.4), Offset(11.5, 14.3), Offset(14.9, 10.4)]);
      case LineIconName.edit:
        path(const [
          Offset(4, 20),
          Offset(8, 20),
          Offset(19, 9),
          Offset(15, 5),
          Offset(4, 16),
        ], close: true);
        line(13.5, 6.5, 17.5, 10.5);
      case LineIconName.dict:
        final p = Path()
          ..moveTo(12, 6.5)
          ..cubicTo(10, 5, 7, 4.5, 4, 4.5)
          ..lineTo(4, 18.5)
          ..cubicTo(7, 18.5, 10, 19, 12, 20.5)
          ..cubicTo(14, 19, 17, 18.5, 20, 18.5)
          ..lineTo(20, 4.5)
          ..cubicTo(17, 4.5, 14, 5, 12, 6.5);
        canvas.drawPath(p, paint);
        line(12, 6.5, 12, 20.5);
      case LineIconName.book:
        final p = Path()
          ..moveTo(5, 20.5)
          ..lineTo(5, 5.5)
          ..arcToPoint(const Offset(6.5, 4), radius: const Radius.circular(1.5))
          ..lineTo(19, 4)
          ..lineTo(19, 19)
          ..lineTo(6.5, 19)
          ..arcToPoint(
            const Offset(5, 20.5),
            radius: const Radius.circular(1.5),
            clockwise: false,
          );
        canvas.drawPath(p, paint);
        final p2 = Path()
          ..moveTo(5, 18.5)
          ..arcToPoint(
            const Offset(6.5, 17),
            radius: const Radius.circular(1.5),
          )
          ..lineTo(19, 17);
        canvas.drawPath(p2, paint);
      case LineIconName.target:
        circle(12, 12, 8.5);
        circle(12, 12, 5);
        circle(12, 12, 1.5, fill: true);
      case LineIconName.chev:
        path(const [Offset(9, 6), Offset(15, 12), Offset(9, 18)]);
      case LineIconName.back:
        path(const [Offset(14.5, 5.5), Offset(8, 12), Offset(14.5, 18.5)]);
      case LineIconName.check:
        path(const [Offset(5, 12.5), Offset(9.5, 17), Offset(19, 7.5)]);
      case LineIconName.plus:
        line(12, 5, 12, 19);
        line(5, 12, 19, 12);
      case LineIconName.search:
        circle(11, 11, 6.5);
        line(20, 20, 16.2, 16.2);
      case LineIconName.archive:
        rrect(3, 4, 18, 5, 1);
        path(const [
          Offset(5, 9),
          Offset(5, 19),
          Offset(6, 20),
          Offset(18, 20),
          Offset(19, 19),
          Offset(19, 9),
        ]);
        line(10, 13, 14, 13);
      case LineIconName.pin:
        path(const [
          Offset(9, 4),
          Offset(15, 4),
          Offset(14, 11),
          Offset(17, 14),
          Offset(17, 16),
          Offset(7, 16),
          Offset(7, 14),
          Offset(10, 11),
        ], close: true);
        line(12, 16, 12, 21);
      case LineIconName.camera:
        path(const [
          Offset(4, 8),
          Offset(7, 8),
          Offset(9, 5.5),
          Offset(15, 5.5),
          Offset(17, 8),
          Offset(20, 8),
          Offset(21, 9),
          Offset(21, 18),
          Offset(20, 19),
          Offset(4, 19),
          Offset(3, 18),
          Offset(3, 9),
        ], close: true);
        circle(12, 13, 3.2);
      case LineIconName.image:
        rrect(3, 5, 18, 14, 2);
        circle(9, 10, 1.6);
        path(const [
          Offset(5, 18),
          Offset(10, 13),
          Offset(13, 16),
          Offset(16, 13),
          Offset(19, 16),
        ]);
      case LineIconName.card:
        rrect(3, 6, 18, 13, 2);
        line(3, 10.5, 21, 10.5);
      case LineIconName.grid:
        rrect(4, 4, 7, 7, 1.5);
        rrect(13, 4, 7, 7, 1.5);
        rrect(4, 13, 7, 7, 1.5);
        rrect(13, 13, 7, 7, 1.5);
      case LineIconName.x:
        line(6, 6, 18, 18);
        line(18, 6, 6, 18);
      case LineIconName.sparkle:
        line(12, 3, 12, 7);
        line(12, 17, 12, 21);
        line(3, 12, 7, 12);
        line(17, 12, 21, 12);
        line(6, 6, 8.5, 8.5);
        line(15.5, 15.5, 18, 18);
        line(18, 6, 15.5, 8.5);
        line(8.5, 15.5, 6, 18);
    }
  }

  @override
  bool shouldRepaint(_LineIconPainter old) =>
      old.name != name || old.color != color || old.strokeWidth != strokeWidth;
}

/// .mini-chip：1.5px 边、r18、padding 7/14/7/12、13/600、按下 .94。
class MiniChip extends StatelessWidget {
  const MiniChip({
    super.key,
    required this.label,
    this.icon,
    this.iconSize = 14,
    this.active = false,
    required this.onTap,
  });
  final String label;
  final LineIconName? icon;
  final double iconSize;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final fg = active ? colors.blueDeep : colors.ink2;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 200);
    return Pressable(
      scale: .94,
      onTap: onTap,
      // 原站 .mini-chip transition 只含 transform/border-color/color：
      // 底色瞬间切换，边框与字色 200ms 过渡。
      child: Container(
        decoration: BoxDecoration(
          color: active ? colors.blueSoft : colors.card,
          borderRadius: BorderRadius.circular(18),
        ),
        child: AnimatedContainer(
          duration: duration,
          curve: toolsEase,
          padding: const EdgeInsets.fromLTRB(12, 7, 14, 7),
          decoration: BoxDecoration(
            border: Border.all(
              color: active ? colors.blue : colors.edge,
              width: 1.5,
            ),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: fg),
                  duration: duration,
                  curve: toolsEase,
                  builder: (_, color, _) =>
                      LineIcon(icon!, size: iconSize, color: color),
                ),
                const SizedBox(width: 6),
              ],
              AnimatedDefaultTextStyle(
                duration: duration,
                curve: toolsEase,
                style: TextStyle(
                  fontFamily: DefaultTextStyle.of(context).style.fontFamily,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: fg,
                  height: 1.2,
                ),
                child: Text(label),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// .icon-btn：40 圆、按下 .88 + blue-soft 底。
class ToolsIconButton extends StatelessWidget {
  const ToolsIconButton({
    super.key,
    required this.icon,
    this.size = 22,
    required this.onTap,
    this.label,
    this.color,
  });
  final LineIconName icon;
  final double size;
  final VoidCallback onTap;
  final String? label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Pressable(
      scale: .88,
      onTap: onTap,
      semanticLabel: label,
      child: SizedBox.square(
        dimension: 40,
        child: Center(
          child: LineIcon(icon, size: size, color: color ?? colors.ink),
        ),
      ),
    );
  }
}

/// .spin：26 圆环、3px 边、.8s 线性旋转。
class ToolsSpin extends StatefulWidget {
  const ToolsSpin({super.key, this.size = 26, this.strokeWidth = 3});
  final double size;
  final double strokeWidth;

  @override
  State<ToolsSpin> createState() => _ToolsSpinState();
}

class _ToolsSpinState extends State<ToolsSpin>
    with SingleTickerProviderStateMixin {
  late final controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  )..repeat();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Semantics(
      label: '加载中',
      child: RotationTransition(
        turns: controller,
        child: CustomPaint(
          size: Size.square(widget.size),
          painter: _SpinPainter(
            colors.blueSoft2,
            colors.blue,
            widget.strokeWidth,
          ),
        ),
      ),
    );
  }
}

class _SpinPainter extends CustomPainter {
  _SpinPainter(this.track, this.head, this.width);
  final Color track;
  final Color head;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final inset = width / 2;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    canvas.drawCircle(
      rect.center,
      size.width / 2 - inset,
      paint..color = track,
    );
    // border-top-color: --blue，旋转时顶部弧段
    canvas.drawArc(
      rect.deflate(inset),
      -math.pi / 2,
      math.pi / 2,
      false,
      paint..color = head,
    );
  }

  @override
  bool shouldRepaint(_SpinPainter old) =>
      old.track != track || old.head != head || old.width != width;
}

/// .empty：padding 56/24、64 圆图标、14 字 ink3。
class ToolsEmpty extends StatelessWidget {
  const ToolsEmpty({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 56),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: colors.blueSoft,
              shape: BoxShape.circle,
            ),
            child: Center(
              child: LineIcon(
                LineIconName.sparkle,
                size: 30,
                color: colors.blue,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: colors.ink3),
            ),
          ),
        ],
      ),
    );
  }
}

/// .toast：深色药丸，bottom = tab-h(64) + 28，2 秒消失，toastIn .25s。
class ToolsToast extends StatelessWidget {
  const ToolsToast({super.key, required this.message});
  final String? message;

  @override
  Widget build(BuildContext context) {
    if (message == null || message!.isEmpty) return const SizedBox.shrink();
    return Positioned(
      left: 0,
      right: 0,
      bottom: 92,
      child: Center(
        child: TweenAnimationBuilder<double>(
          key: ValueKey(message),
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 250),
          curve: toolsEase,
          builder: (context, t, child) => Opacity(
            opacity: t,
            child: Transform.translate(
              offset: Offset(0, 10 * (1 - t)),
              child: child,
            ),
          ),
          child: Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * .9,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            decoration: BoxDecoration(
              color: const Color.fromRGBO(15, 27, 45, .92),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              message!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}

/// 每日一句（components.tsx DailyQuote）：按日期取一句，点一下随机换。
const _quotes = [
  '今天多问一个为什么，明天就少一个盲点',
  '把每次出错变成下一次的得分点',
  '慢一点没关系，方向对了就好',
  '你背的每一个单词，都在为未来铺路',
  '错题本越厚，考场上越稳',
  '自律的人，连运气都更好',
  '今天的汗水，是明天的底气',
  '不要和别人比，和昨天的自己比',
  '把大目标拆成小步骤，每天完成一个',
  '复习不是重复，是升级',
  '课堂的 45 分钟，值得你 100% 的专注',
  '坚持的第 21 天，会感谢第 1 天的你',
  '难题都是纸老虎，拆开了一只一只打',
  '笔记是写给未来自己的信',
  '早起的半小时，是偷来的成长时间',
  '不懂就问，不丢人；不懂装懂，才可惜',
  '把"再学五分钟"变成习惯',
  '错一次是成长，错两次是选择',
  '你的努力，时间都看得见',
  '把手机放下，把未来拿起来',
  '每一个高手，都曾是新手',
  '学习是场马拉松，配速比冲刺重要',
  '今天搞懂的，明天就不会再错',
  '星光不问赶路人，时光不负有心人',
];

class DailyQuote extends StatefulWidget {
  const DailyQuote({super.key, this.localStorage});

  /// 本机键值存储；为空时用平台实现（Web 与原站共用 localStorage）。
  final LocalStorage? localStorage;

  @override
  State<DailyQuote> createState() => _DailyQuoteState();
}

/// JS Date.toDateString() 同格式（原站 linverse.quote 的 date 字段，
/// 如 'Tue Dec 29 2026'），Web 版与原站共用同一键时互认当天选择。
String _jsDateString(DateTime d) {
  const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${weekdays[d.weekday - 1]} ${months[d.month - 1]} ${d.day} ${d.year}';
}

class _DailyQuoteState extends State<DailyQuote> {
  late final LocalStorage _storage =
      widget.localStorage ?? createLocalStorage();

  // 原站 components.tsx DailyQuote：先读 localStorage linverse.quote
  // 记住的当天选择（date 是今天才用），没有才按日期取一句。
  late int idx = _initialIndex();

  int _initialIndex() {
    try {
      final saved = _storage.read('linverse.quote');
      if (saved != null) {
        final decoded = jsonDecode(saved);
        if (decoded is Map &&
            decoded['date'] == _jsDateString(DateTime.now()) &&
            decoded['i'] is num) {
          return (decoded['i'] as num).toInt() % _quotes.length;
        }
      }
    } catch (_) {}
    return DateTime.now().day % _quotes.length;
  }

  void refresh() {
    var n = math.Random().nextInt(_quotes.length);
    if (n == idx) n = (n + 1) % _quotes.length;
    setState(() => idx = n);
    // 记住当天选择（原站 refresh 写 linverse.quote）
    try {
      _storage.write(
        'linverse.quote',
        jsonEncode({'date': _jsDateString(DateTime.now()), 'i': n}),
      );
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Pressable(
      scale: .97,
      onTap: refresh,
      semanticLabel: '换一句',
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
        child: Text(
          _quotes[idx],
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 14, color: colors.ink2, height: 1.6),
        ),
      ),
    );
  }
}

/// .tools-quote-fixed：顶边线 + G1 玻璃底 + padding-bottom 6。
class ToolsQuoteBar extends StatelessWidget {
  const ToolsQuoteBar({super.key, this.localStorage});

  /// 本机键值存储（透传给 DailyQuote）；为空时用平台实现。
  final LocalStorage? localStorage;

  @override
  Widget build(BuildContext context) => DefaultTextStyle.merge(
    style: const TextStyle(
      fontFamily: 'NotoSansSC',
      decoration: TextDecoration.none,
    ),
    child: _build(context),
  );

  Widget _build(BuildContext context) {
    return GlassBar(
      topBorder: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 1, bottom: 6),
        child: DailyQuote(localStorage: localStorage),
      ),
    );
  }
}

/// msgIn：opacity 0 + translateY(6px) 入场。
class MsgIn extends StatelessWidget {
  const MsgIn({
    super.key,
    required this.child,
    this.duration = const Duration(milliseconds: 250),
  });
  final Widget child;
  final Duration duration;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: duration,
    curve: toolsEase,
    builder: (context, t, child) => Opacity(
      opacity: t,
      child: Transform.translate(offset: Offset(0, 6 * (1 - t)), child: child),
    ),
    child: child,
  );
}

/// 工具统计（原站 getStats 的三个计数）；null = 还没加载到，
/// 卡片计数按原站显示「点开开始」。
typedef ToolsStats = ({int mistakeCount, int noteCount, int wordCount});

class _Tool {
  const _Tool(this.id, this.name, this.desc, this.icon, this.gradient);
  final String id;
  final String name;
  final String desc;
  final LineIconName icon;
  final List<Color> gradient;
}

// Tools.tsx TOOLS 原样：名称 / 描述 / 图标 / 渐变类
const _tools = [
  _Tool('mistakes', '错题本', '拍照收录错题，错因和正确答案可留白，按科目整理', LineIconName.notebook, [
    Color(0xff3b82f6),
    Color(0xff60a5fa),
  ]),
  _Tool('notes', '笔记本', '课堂重点随手记，支持插图、标签和置顶', LineIconName.edit, [
    Color(0xff22c55e),
    Color(0xff4ade80),
  ]),
  _Tool('dict', '词典', '查词背词一条龙，生词本按记忆曲线复习', LineIconName.dict, [
    Color(0xfff59e0b),
    Color(0xfffbbf24),
  ]),
  _Tool('kb', '知识库', '查课本的数据来源，哪几本书、多少知识块', LineIconName.book, [
    Color(0xff8b5cf6),
    Color(0xffa78bfa),
  ]),
  _Tool('diagnosis', '查漏补缺', '12 道题摸清薄弱点，错题直接指回教材哪一页', LineIconName.target, [
    Color(0xfff43f5e),
    Color(0xfffb7185),
  ]),
];

/// 原站 fly-card 转场数据（Tools.tsx pick + styles.css .fly-card，
/// 2026-12-30 逐帧校对原站后按原样复刻，取代此前的卡片放大版）：
/// 点卡片那一帧工作区立刻出现（顶栏 chip 已高亮、面板 panelIn
/// 280ms 从右 28px 滑入淡入），克隆卡停在原位两帧后 150ms
/// 缩小飞进左上角对应 chip（translate + scaleX/scaleY 不等比，
/// transform-origin 左上），飞到即移除。不是卡片放大成页。
class ToolFlyTransition {
  const ToolFlyTransition({
    required this.source,
    required this.id,
    required this.name,
    required this.desc,
    required this.icon,
    required this.gradient,
    required this.count,
    this.recentTitles = const [],
  });
  final Rect source;
  final String id;
  final String name;
  final String desc;
  final LineIconName icon;
  final List<Color> gradient;
  final String count;
  final List<String> recentTitles;
}

/// panelIn（styles.css .tool-panel-in）：280ms --ease，
/// opacity 0 + translateX(28px) → 正常。点卡进工作区、顶部
/// chip 互切、点当前 chip 都重播这一条；顶栏本身不动。
class ToolPanelIn extends StatefulWidget {
  const ToolPanelIn({super.key, this.tick = 0, required this.child});

  /// tick 变化重播动画（点当前 chip），子页不重挂、滚动保留。
  final int tick;
  final Widget child;

  @override
  State<ToolPanelIn> createState() => _ToolPanelInState();
}

class _ToolPanelInState extends State<ToolPanelIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
  );
  late final Animation<double> _animation = CurvedAnimation(
    parent: _controller,
    curve: toolsEase,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tick = _ToolSlot.of(context)?.tick ?? 0;
    if (_tick != tick) _controller.forward(from: 0);
    _tick = tick;
  }

  int? _tick;

  @override
  void didUpdateWidget(ToolPanelIn oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tick != oldWidget.tick) _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return widget.child;
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) => Opacity(
        opacity: _animation.value,
        child: Transform.translate(
          offset: Offset(28 * (1 - _animation.value), 0),
          child: child,
        ),
      ),
      child: widget.child,
    );
  }
}

/// 工作区顶栏 chip 的全局位置登记：fly-card 挂载后量目标 chip
/// 位置（原站 useLayoutEffect 里 chipRefs 量 rect）。
abstract final class ToolChipRegistry {
  static final _keys = <String, GlobalKey>{};
  static void register(String id, GlobalKey key) => _keys[id] = key;
  static void unregister(String id, GlobalKey key) {
    if (_keys[id] == key) _keys.remove(id);
  }

  static Rect? rectOf(String id) {
    final key = _keys[id];
    return key == null ? null : _globalRect(key);
  }
}

/// fly-card 克隆卡：fixed 定位在原卡片位置，量到 chip 后下一帧
/// 开始 150ms 缩小飞入，结束移除；220ms 兜底清理（原站同款）。
class ToolFlyOverlay extends StatefulWidget {
  const ToolFlyOverlay({super.key, required this.data, required this.child});
  final ToolFlyTransition data;
  final Widget child;

  @override
  State<ToolFlyOverlay> createState() => _ToolFlyOverlayState();
}

class _ToolFlyOverlayState extends State<ToolFlyOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 150),
  );
  bool _visible = true;
  Rect? _target;
  Timer? _cleanup;

  @override
  void initState() {
    super.initState();
    _cleanup = Timer(const Duration(milliseconds: 220), _remove);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_visible) return;
      if (MediaQuery.disableAnimationsOf(context)) return _remove();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_visible) return;
        _target = ToolChipRegistry.rectOf(widget.data.id);
        if (_target == null) return _remove();
      });
      _controller.addListener(() {
        if (_controller.value == 1) _remove();
      });
      _controller.forward();
    });
  }

  void _remove() {
    _cleanup?.cancel();
    if (mounted && _visible) setState(() => _visible = false);
  }

  @override
  void dispose() {
    _cleanup?.cancel();
    _controller.dispose();
    super.dispose();
  }

  Widget _clone() {
    final data = widget.data;
    final colors = Tokens.palette(context);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final t = toolsEase.transform(_controller.value);
        final target = _target ?? data.source;
        final dx = (target.left - data.source.left) * t;
        final dy = (target.top - data.source.top) * t;
        final sx = 1 + (target.width / data.source.width - 1) * t;
        final sy = 1 + (target.height / data.source.height - 1) * t;
        return Positioned(
          left: data.source.left,
          top: data.source.top,
          width: data.source.width,
          height: data.source.height,
          child: IgnorePointer(
            child: Transform(
              alignment: Alignment.topLeft,
              transform: Matrix4.identity()
                ..translateByDouble(dx, dy, 0, 1)
                ..scaleByDouble(sx, sy, 1, 1),
              child: child,
            ),
          ),
        );
      },
      child: Container(
        key: const ValueKey('tool-fly-card'),
        padding: const EdgeInsets.fromLTRB(24, 30, 24, 26),
        decoration: BoxDecoration(
          color: colors.card,
          border: Border.all(color: colors.line),
          borderRadius: BorderRadius.circular(28),
        ),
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
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      widget.child,
      if (_visible && !MediaQuery.disableAnimationsOf(context)) _clone(),
    ],
  );
}

Rect? _globalRect(GlobalKey key) {
  final box = key.currentContext?.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// 学习工具首页：横向滑动大卡片 + 指示点 + 底部每日一句（Tools.tsx）。
class ToolsHome extends StatefulWidget {
  const ToolsHome({
    super.key,
    required this.recentTitles,
    this.stats,
    this.statsLoader,
  });
  final List<String> recentTitles;

  /// 计数来源；未加载到时为 null，按原站未加载态显示「点开开始」。
  final ToolsStats? stats;

  /// 生产接线：原站 getStats 三计数，加载失败保持未加载态不编数。
  final Future<ToolsStats> Function()? statsLoader;

  @override
  State<ToolsHome> createState() => _ToolsHomeState();
}

class _ToolsHomeState extends State<ToolsHome> {
  final scroll = ScrollController();
  int dotIdx = 0;
  ToolsStats? loadedStats;
  final _cardKeys = {for (final t in _tools) t.id: GlobalKey()};
  String? toast;
  Timer? toastTimer;

  @override
  void initState() {
    super.initState();
    // 原站首次加载失败 toast 后端 message（Tools.tsx getStats catch）
    _loadStats(reportError: true);
  }

  Future<void> _loadStats({required bool reportError}) async {
    final loader = widget.statsLoader;
    if (loader == null || widget.stats != null) return;
    try {
      final stats = await loader();
      if (mounted) setState(() => loadedStats = stats);
    } catch (e) {
      // 返回首页重拉失败原站静默（.catch(() => {}))，保留旧数字
      if (reportError && mounted) {
        showToast(e is ApiError ? e.displayMessage : '加载失败');
      }
    }
  }

  void showToast(String message) {
    toastTimer?.cancel();
    setState(() => toast = message);
    toastTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => toast = null);
    });
  }

  @override
  void dispose() {
    toastTimer?.cancel();
    scroll.dispose();
    super.dispose();
  }

  String countText(String id) {
    final stats = widget.stats ?? loadedStats;
    if (stats == null) return '点开开始';
    return switch (id) {
      'mistakes' => '${stats.mistakeCount} 道错题',
      'notes' => '${stats.noteCount} 篇笔记',
      'dict' => '${stats.wordCount} 个生词',
      'diagnosis' => '12 题摸底',
      _ => '点开查看',
    };
  }

  Future<void> open(_Tool tool) async {
    final rect =
        tool.id == 'diagnosis' || MediaQuery.disableAnimationsOf(context)
        ? null
        : _globalRect(_cardKeys[tool.id]!);
    await Navigator.of(context).pushNamed(
      '/?tab=tools&tool=${tool.id}',
      arguments: rect == null
          ? (tool.id == 'kb' ? widget.recentTitles : null)
          : ToolFlyTransition(
              source: rect,
              id: tool.id,
              name: tool.name,
              desc: tool.desc,
              icon: tool.icon,
              gradient: tool.gradient,
              count: countText(tool.id),
              recentTitles: widget.recentTitles,
            ),
    );
    // 从工具工作区返回首页时重拉统计：错题/笔记/生词增减即时刷新
    // （原站 active 变 null 的 effect），失败静默保留旧数字。
    if (mounted) await _loadStats(reportError: false);
  }

  Widget slide(_Tool tool, {required double minHeight}) {
    final colors = Tokens.palette(context);
    return KeyedSubtree(
      key: _cardKeys[tool.id],
      child: Pressable(
        scale: .96,
        duration: const Duration(milliseconds: 180),
        onTap: () => open(tool),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: minHeight),
          child: GlowFollow(
            borderRadius: BorderRadius.circular(28),
            child: GlassSurface(
              tier: GlassTier.g2,
              edgeLight: true,
              borderRadius: BorderRadius.circular(28),
              padding:
                  const EdgeInsets.fromLTRB(24, 30, 24, 26) +
                  const EdgeInsets.all(1),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  // .sq-icon 64x64 r20 渐变 + 白色线条图标 30，margin-bottom: auto
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: tool.gradient,
                      ),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Center(
                      child: LineIcon(tool.icon, size: 30, color: Colors.white),
                    ),
                  ),
                  const Spacer(),
                  Padding(
                    padding: const EdgeInsets.only(top: 24, bottom: 8),
                    child: Text(
                      tool.name,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: colors.ink,
                        height: 1.2,
                      ),
                    ),
                  ),
                  Text(
                    tool.desc,
                    style: TextStyle(
                      fontSize: 14,
                      color: colors.ink2,
                      height: 1.7,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 18),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          countText(tool.id),
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: colors.blueDeep,
                          ),
                        ),
                        const SizedBox(width: 4),
                        LineIcon(
                          LineIconName.chev,
                          size: 16,
                          color: colors.blueDeep,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return ToolsBackdrop(
      child: Stack(
        children: [
          LayoutBuilder(
            builder: (context, bounds) {
              final desktop = bounds.maxWidth >= 1024;
              final contentWidth = math.min(
                bounds.maxWidth,
                toolsContentMax(bounds.maxWidth),
              );
              return Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  width: contentWidth,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 20),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: Text(
                          '学习工具',
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                            color: colors.ink,
                            height: 1.2,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 6, 20, 18),
                        child: Text(
                          desktop ? '点开直接进' : '左右滑动选一个工具，点开直接进',
                          style: TextStyle(fontSize: 13, color: colors.ink2),
                        ),
                      ),
                      if (desktop) ...[
                        // 桌面：auto-fit minmax(240px,1fr) 网格，卡 min-height 240
                        Expanded(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                            child: LayoutBuilder(
                              builder: (context, inner) {
                                final cols = math.max(
                                  1,
                                  ((inner.maxWidth + 14) / 254).floor(),
                                );
                                final cardW =
                                    (inner.maxWidth - 14 * (cols - 1)) / cols;
                                return Wrap(
                                  spacing: 14,
                                  runSpacing: 14,
                                  children: [
                                    for (final tool in _tools)
                                      SizedBox(
                                        width: cardW,
                                        child: IntrinsicHeight(
                                          child: slide(tool, minHeight: 240),
                                        ),
                                      ),
                                  ],
                                );
                              },
                            ),
                          ),
                        ),
                      ] else ...[
                        // 手机/平板：横滑，卡 flex-basis 76%，scroll-snap center
                        SizedBox(
                          height: 300 + 14,
                          child: LayoutBuilder(
                            builder: (context, inner) {
                              final cardW = (inner.maxWidth - 40) * .76;
                              return NotificationListener<ScrollNotification>(
                                onNotification: (n) {
                                  if (n is ScrollUpdateNotification) {
                                    // 原站 onScroll：round(scrollLeft / (卡宽+14))
                                    final idx = (scroll.offset / (cardW + 14))
                                        .round()
                                        .clamp(0, _tools.length - 1);
                                    if (idx != dotIdx) {
                                      setState(() => dotIdx = idx);
                                    }
                                  }
                                  if (n is ScrollEndNotification &&
                                      scroll.hasClients) {
                                    // scroll-snap-type: x mandatory 的吸附
                                    final target =
                                        (scroll.offset / (cardW + 14)).round() *
                                        (cardW + 14);
                                    final max = scroll.position.maxScrollExtent;
                                    final clamped = target.clamp(0.0, max);
                                    if ((clamped - scroll.offset).abs() > 1) {
                                      scroll.animateTo(
                                        clamped,
                                        duration: const Duration(
                                          milliseconds: 250,
                                        ),
                                        curve: toolsEase,
                                      );
                                    }
                                  }
                                  return false;
                                },
                                child: ListView.separated(
                                  controller: scroll,
                                  scrollDirection: Axis.horizontal,
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    4,
                                    20,
                                    10,
                                  ),
                                  itemCount: _tools.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(width: 14),
                                  itemBuilder: (context, i) => SizedBox(
                                    width: cardW,
                                    child: slide(_tools[i], minHeight: 300),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                        // .dots：gap 8，padding 14/0/4，选中 26 宽蓝条
                        Padding(
                          padding: const EdgeInsets.fromLTRB(0, 14, 0, 4),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              for (var i = 0; i < _tools.length; i++) ...[
                                if (i > 0) const SizedBox(width: 8),
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 250),
                                  curve: toolsEase,
                                  width: i == dotIdx ? 26 : 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: i == dotIdx
                                        ? colors.blue
                                        : colors.line,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const Spacer(),
                      ],
                      const ToolsQuoteBar(),
                    ],
                  ),
                ),
              );
            },
          ),
          ToolsToast(message: toast),
        ],
      ),
    );
  }
}

class ToolsWorkspace extends StatefulWidget {
  const ToolsWorkspace({
    super.key,
    required this.initial,
    required this.builder,
  });
  final String initial;
  final Widget Function(BuildContext, String) builder;

  @override
  State<ToolsWorkspace> createState() => _ToolsWorkspaceState();
}

class _ToolsWorkspaceState extends State<ToolsWorkspace> {
  late String active = widget.initial;
  late final ticks = <String, int>{active: 0};
  final barKey = GlobalKey();

  void select(String id) {
    context.findAncestorStateOfType<_ToolFlyOverlayState>()?._remove();
    FocusScope.of(context).unfocus();
    setState(() {
      active = id;
      ticks[id] = (ticks[id] ?? 0) + 1;
    });
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      for (final entry in ticks.entries)
        Offstage(
          key: ValueKey(entry.key),
          offstage: entry.key != active,
          child: TickerMode(
            enabled: entry.key == active,
            child: _ToolSlot(
              tick: entry.value,
              workspace: entry.key == active ? this : null,
              child: widget.builder(context, entry.key),
            ),
          ),
        ),
    ],
  );
}

class _ToolSlot extends InheritedWidget {
  const _ToolSlot({
    required this.tick,
    required this.workspace,
    required super.child,
  });
  final int tick;
  final _ToolsWorkspaceState? workspace;

  static _ToolSlot? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ToolSlot>();

  @override
  bool updateShouldNotify(_ToolSlot oldWidget) =>
      tick != oldWidget.tick || workspace != oldWidget.workspace;
}

/// .tools-bar 工作区顶栏（五工具共用）：返回 + 五 mini-chip 横滑，
/// G1 玻璃底。查漏补缺与错题/笔记/词典/知识库并列同栏，
/// 当前工具 chip 高亮且进页自动滚入可见区。
class ToolsWorkspaceBar extends StatelessWidget {
  const ToolsWorkspaceBar({
    super.key,
    required this.active,
    this.onBack,
    this.onActiveTap,
    this.onBeforeSwitch,
  });

  /// 当前工具 id：mistakes / notes / dict / kb / diagnosis。
  final String active;

  /// 返回钮行为；默认 maybePop。查漏页传阶段感知返回
  /// （答题中先确认放弃、结果页回选学科），不直接 pop 掉。
  final VoidCallback? onBack;

  /// 点当前 chip 的行为（如错题/笔记重播 panelIn）；默认无动作。
  final VoidCallback? onActiveTap;

  /// 切到其他工具前的确认；返回 false 取消切换
  /// （如查漏答题中已答题先确认放弃）。
  final Future<bool> Function(String id)? onBeforeSwitch;

  @override
  Widget build(BuildContext context) {
    final slot = _ToolSlot.of(context);
    if (slot != null && slot.workspace == null) return const SizedBox.shrink();
    return _SharedBar(key: slot?.workspace?.barKey, bar: this);
  }
}

class _SharedBar extends StatefulWidget {
  const _SharedBar({super.key, required this.bar});
  final ToolsWorkspaceBar bar;

  @override
  State<_SharedBar> createState() => _ToolsWorkspaceBarState();
}

class _ToolsWorkspaceBarState extends State<_SharedBar> {
  static const _chips = [
    ('mistakes', '错题本', LineIconName.notebook),
    ('notes', '笔记本', LineIconName.edit),
    ('dict', '词典', LineIconName.dict),
    ('kb', '知识库', LineIconName.book),
    ('diagnosis', '查漏补缺', LineIconName.target),
  ];

  final _chipKeys = {for (final (id, _, _) in _chips) id: GlobalKey()};
  late final _chipScroll = ScrollController(
    initialScrollOffset: _initialChipOffset(widget.bar.active),
  );

  static double _initialChipOffset(String active) {
    var left = 6.0;
    for (final (id, name, _) in _chips) {
      final width = 49.0 + 13.0 * name.length;
      if (id == active) return math.max(0, left - (330 - width) / 2);
      left += width + 6;
    }
    return 0;
  }

  @override
  void initState() {
    super.initState();
    for (final entry in _chipKeys.entries) {
      ToolChipRegistry.register(entry.key, entry.value);
    }
    // 窄屏五 chip 横滑装不下：进页把当前 chip 滚入可见区，
    // 高亮态第一眼可见（只在挂载时滚，不抢用户后续横滑）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final chipContext = _chipKeys[widget.bar.active]?.currentContext;
      if (chipContext != null) {
        Scrollable.ensureVisible(chipContext, alignment: .5);
      }
    });
  }

  @override
  void dispose() {
    _chipScroll.dispose();
    for (final entry in _chipKeys.entries) {
      ToolChipRegistry.unregister(entry.key, entry.value);
    }
    super.dispose();
  }

  Future<void> _switchTo(String id) async {
    final navigator = Navigator.of(context);
    final confirm = widget.bar.onBeforeSwitch;
    if (confirm != null && !await confirm(id)) return;
    if (mounted) {
      final workspace = _ToolSlot.of(context)?.workspace;
      if (workspace != null) return workspace.select(id);
      navigator.pushReplacementNamed('/?tab=tools&tool=$id');
    }
  }

  @override
  Widget build(BuildContext context) => DefaultTextStyle.merge(
    style: const TextStyle(
      fontFamily: 'NotoSansSC',
      decoration: TextDecoration.none,
    ),
    child: GlassBar(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
        // 返回钮钉在横滑区外：五 chip 窄屏滚到当前项时返回不被滚走，
        // 五页返回钮位置一致、始终可见可点。
        child: Row(
          children: [
            ToolsIconButton(
              icon: LineIconName.back,
              size: 20,
              label: '返回选择工具',
              onTap:
                  widget.bar.onBack ?? () => Navigator.of(context).maybePop(),
            ),
            Expanded(
              child: SingleChildScrollView(
                controller: _chipScroll,
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final (id, name, icon) in _chips) ...[
                      const SizedBox(width: 6),
                      MiniChip(
                        key: _chipKeys[id],
                        label: name,
                        icon: icon,
                        active: id == widget.bar.active,
                        onTap: () {
                          if (id == widget.bar.active) {
                            widget.bar.onActiveTap?.call();
                          } else {
                            _switchTo(id);
                          }
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
