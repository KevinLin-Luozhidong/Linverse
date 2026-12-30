import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'tokens.dart';

/// 液态玻璃统一组件（2026-12-29）。数值逐项抄原站
/// frontend/src/styles.css 1447-1585 行三档玻璃 + 64/85/94/101 行变量：
/// - G1 栏：blur24 saturate180%（深160%）bg白.62 边白.70 高光.90
///   阴影 0 8px 32px rgba(31,64,140,.10)
/// - G2 大卡：blur14 saturate150%（深140%）bg.55 边.70 高光.90
///   阴影 0 4px 16px .07
/// - G2 伪玻璃：长列表不 blur，只半透明+高光+noise（原站性能红线）
/// - G3 浮层：blur32 saturate180%（深160%）bg.78 边.78 高光.95
///   阴影 0 12px 40px .16；抽屉/sheet 用它
/// - menu 菜单：原站 .model-menu/.drop-menu 底色被覆盖为 --bg 全不透明
///   （防透字），只保留 G3 边框/高光/阴影，不做半透明
/// - page 整页推层：--g-page 近实色 + blur24 saturate160%
/// CSS blur 半径 ≈ Flutter sigma×2，故 sigma = blur/2（12/7/16）。
enum GlassTier { g1, g2, g2Pseudo, g3, menu, page }

/// 转场期间暂停 BackdropFilter 模糊（2026-12-30 用户报放大略卡）：
/// 模糊每帧要把底下整页重新采样高斯，iPhone Safari 上是转场
/// 卡顿主因。暂停时玻璃退回同色半透明伪玻璃（底色/边/高光
/// 不变，肉眼几乎无差），转场结束自动恢复真模糊。
abstract final class GlassBlur {
  static final suspended = ValueNotifier<bool>(false);
  static int _count = 0;
  static void suspend() {
    if (++_count == 1) suspended.value = true;
  }
  static void resume() {
    if (_count > 0 && --_count == 0) suspended.value = false;
  }
}

class _Spec {
  const _Spec(this.sigma, this.saturate, this.bg, this.border, this.hi,
      this.shadow);
  final double sigma;
  final double saturate;
  final Color bg;
  final Color border;
  final Color hi;
  final BoxShadow? shadow;
}

_Spec _spec(GlassTier tier, GlassPalette c, bool dark) => switch (tier) {
      GlassTier.g1 => _Spec(12, dark ? 1.6 : 1.8, c.bar, c.edge, c.hi,
          BoxShadow(color: c.barShadow, offset: const Offset(0, 8), blurRadius: 32)),
      GlassTier.g2 => _Spec(7, dark ? 1.4 : 1.5, c.card, c.edge, c.hi,
          BoxShadow(color: c.cardShadow, offset: const Offset(0, 4), blurRadius: 16)),
      GlassTier.g2Pseudo => _Spec(0, 1, c.card, c.edge, c.hi,
          BoxShadow(color: c.cardShadow, offset: const Offset(0, 4), blurRadius: 16)),
      GlassTier.g3 => _Spec(16, dark ? 1.6 : 1.8, c.g3, c.g3Edge, c.hi3,
          BoxShadow(color: c.shadow3, offset: const Offset(0, 12), blurRadius: 40)),
      GlassTier.menu => _Spec(0, 1, c.bg, c.g3Edge, c.hi3,
          BoxShadow(color: c.shadow3, offset: const Offset(0, 12), blurRadius: 40)),
      GlassTier.page => _Spec(12, 1.6, c.page, c.edge, c.hi,
          const BoxShadow(color: Color.fromRGBO(0, 0, 0, .18), offset: Offset(-16, 0), blurRadius: 32)),
    };

/// saturate(s) 的颜色矩阵（W3C filter-effects 标准式）。
List<double> saturateMatrix(double s) => [
      .213 + .787 * s, .715 - .715 * s, .072 - .072 * s, 0, 0,
      .213 - .213 * s, .715 + .285 * s, .072 - .072 * s, 0, 0,
      .213 - .213 * s, .715 - .715 * s, .072 + .928 * s, 0, 0,
      0, 0, 0, 1, 0,
    ];

ui.ImageFilter glassFilter(double sigma, double saturate) =>
    ui.ImageFilter.compose(
      outer: ui.ColorFilter.matrix(saturateMatrix(saturate)),
      inner: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
    );

/// 玻璃容器：BackdropFilter(blur+saturate) + 半透明底 + 1px 边 +
/// 顶部高光线（inset 0 1px 0）+ noise 颗粒 + 柔阴影。
/// [edgeLight] 渐变边缘光描边（135deg a→b40%→c60%→d），原站只给
/// tool-slide / kb-header / me-stat-card 三个大表面。
/// [border] 可覆盖默认四边（如栏只留上下边）；[shadow] 关阴影；
/// [color] 覆盖底色（选中态等，仍保留高光/noise）。
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.tier,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(Tokens.radius)),
    this.padding,
    this.margin,
    this.edgeLight = false,
    this.border,
    this.shadow = true,
    this.color,
    this.noise = true,
    this.highlight = true,
  });

  final GlassTier tier;
  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final bool edgeLight;
  final Border? border;
  final bool shadow;
  final Color? color;
  final bool noise;
  final bool highlight;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: GlassBlur.suspended,
        child: child,
        builder: (context, suspended, child) =>
            _build(context, child!, suspended),
      );

  Widget _build(BuildContext context, Widget child, bool suspended) {
    final colors = Tokens.palette(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final spec = _spec(tier, colors, dark);
    Widget inner = Stack(
      children: [
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color ?? spec.bg,
              borderRadius: borderRadius,
              border: border ?? Border.all(color: spec.border),
            ),
          ),
        ),
        if (noise)
          const Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(painter: _NoisePainter()),
            ),
          ),
        if (highlight)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 1,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: [
                    spec.hi.withValues(alpha: 0),
                    spec.hi,
                    spec.hi,
                    spec.hi.withValues(alpha: 0),
                  ], stops: const [0, .06, .94, 1]),
                ),
              ),
            ),
          ),
        if (edgeLight)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _EdgeLightPainter(colors, borderRadius),
              ),
            ),
          ),
        Padding(padding: padding ?? EdgeInsets.zero, child: child),
      ],
    );
    if (spec.sigma > 0 && !suspended) {
      inner = BackdropFilter(
        filter: glassFilter(spec.sigma, spec.saturate),
        child: inner,
      );
    }
    Widget result = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: shadow && spec.shadow != null ? [spec.shadow!] : null,
      ),
      child: ClipRRect(borderRadius: borderRadius, child: inner),
    );
    if (margin != null) result = Padding(padding: margin!, child: result);
    return result;
  }
}

/// 栏专用（顶栏/底栏/输入区 G1）：直角、只留横边、无圆角裁切外溢。
class GlassBar extends StatelessWidget {
  const GlassBar({super.key, required this.child, this.topBorder = false});
  final Widget child;
  final bool topBorder;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return GlassSurface(
      tier: GlassTier.g1,
      borderRadius: BorderRadius.zero,
      border: Border(
        top: topBorder ? BorderSide(color: colors.edge) : BorderSide.none,
        bottom: topBorder ? BorderSide.none : BorderSide(color: colors.edge),
      ),
      child: child,
    );
  }
}

/// 背景光晕层 body::before：底色 + 三团 radial 光晕，玻璃透它才有质感。
/// 页面 Stack 最底层放它（Positioned.fill 或 fit expand 的第一子）。
class GlassBackground extends StatelessWidget {
  const GlassBackground({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: colors.bg),
        for (final (index, layer)
            in Tokens.glowLayers.indexed.toList().reversed)
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: layer.center,
                radius: layer.radius,
                colors: [
                  colors.glows[index],
                  colors.glows[index].withValues(alpha: 0),
                ],
                stops: [0, layer.stop],
              ),
            ),
          ),
      ],
    );
  }
}

/// 输入凹槽：--g-input-bg 底 + inset 0 1px 2px rgba(31,64,140,.08)，
/// focus 加 0 0 0 3px rgba(59,130,246,.18)。Flutter 无 inset shadow，
/// 用顶部内阴影渐变近似（P1 登记）；focus 环用 border 3px 半透明蓝近似。
BoxDecoration glassInputDecoration(
  BuildContext context, {
  required bool focused,
  BorderRadius borderRadius =
      const BorderRadius.all(Radius.circular(Tokens.radiusSm)),
  Color? borderColor,
}) {
  final colors = Tokens.palette(context);
  return BoxDecoration(
    color: colors.input,
    borderRadius: borderRadius,
    border: Border.all(
      color: focused
          ? const Color.fromRGBO(59, 130, 246, .45)
          : (borderColor ?? colors.line),
      width: focused ? 1.5 : 1,
    ),
    boxShadow: focused
        ? const [
            BoxShadow(
                color: Color.fromRGBO(59, 130, 246, .18),
                blurRadius: 0,
                spreadRadius: 3),
          ]
        : null,
  );
}

/// 输入凹槽顶部内阴影层（叠在输入框内顶边，IgnorePointer）。
class GlassInputInset extends StatelessWidget {
  const GlassInputInset({super.key});
  @override
  Widget build(BuildContext context) => const IgnorePointer(
        child: SizedBox(
          height: 3,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color.fromRGBO(31, 64, 140, .08),
                  Color.fromRGBO(31, 64, 140, 0),
                ],
              ),
            ),
          ),
        ),
      );
}

/// noise 颗粒：原站 SVG feTurbulence opacity .03。确定性伪随机点阵近似，
/// 黑白双色微粒，密度/透明度压到 .03 量级，只做质感不抢字。
class _NoisePainter extends CustomPainter {
  const _NoisePainter();

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    var seed = 0x2f6e2b1;
    double next() {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed / 0x7fffffff;
    }

    final count = (size.width * size.height / 140).clamp(24, 1400).toInt();
    final dark = Paint()..color = const Color.fromRGBO(15, 27, 45, .05);
    final light = Paint()..color = const Color.fromRGBO(255, 255, 255, .06);
    for (var i = 0; i < count; i++) {
      final x = next() * size.width;
      final y = next() * size.height;
      canvas.drawRect(
        Rect.fromLTWH(x, y, 1, 1),
        next() > .5 ? light : dark,
      );
    }
  }

  @override
  bool shouldRepaint(_NoisePainter oldDelegate) => false;
}

/// 渐变边缘光描边：linear-gradient(135deg, a, b 40%, c 60%, d) 1px。
class _EdgeLightPainter extends CustomPainter {
  const _EdgeLightPainter(this.colors, this.radius);
  final GlassPalette colors;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = radius.toRRect(rect).deflate(.5);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..shader = ui.Gradient.linear(
        rect.topLeft,
        rect.bottomRight,
        [colors.edgeA, colors.edgeB, colors.edgeC, colors.edgeD],
        const [0, .4, .6, 1],
      );
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(_EdgeLightPainter oldDelegate) =>
      oldDelegate.colors != colors || oldDelegate.radius != radius;
}
