import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/press_scale.dart';
import '../theme/tokens.dart';
import 'repository.dart';

// 汕头看板：逐项对照原站 frontend/src/pages/Shantou.tsx 与 styles.css 的 st- 类。
// 共享小组件（光晕底 / 伪玻璃卡 / 空态 / Spin）也放这里，briefing_page.dart 复用，
// 对应原站 components.tsx 的 Empty / Spin 与玻璃质感段。

bool briefDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

/// --blue-soft：浅 rgba(59,130,246,.12) / 深 rgba(91,155,255,.14)
Color briefBlueSoft(BuildContext context) {
  final colors = Tokens.palette(context);
  return colors.blue.withValues(alpha: briefDark(context) ? .14 : .12);
}

/// --blue-soft2：浅 .20 / 深 .26
Color briefBlueSoft2(BuildContext context) {
  final colors = Tokens.palette(context);
  return colors.blue.withValues(alpha: briefDark(context) ? .26 : .20);
}

/// --g-seg-on：浅 rgba(255,255,255,.95) / 深 rgba(255,255,255,.16)
Color briefSegOn(BuildContext context) => briefDark(context)
    ? const Color.fromRGBO(255, 255, 255, .16)
    : const Color.fromRGBO(255, 255, 255, .95);

const briefEase = Cubic(0.32, 0.72, 0, 1);

/// body::before 背景光晕（2026-12-11 加强版四层）+ --bg 底。
class BriefGlowBackground extends StatelessWidget {
  const BriefGlowBackground({super.key, required this.child});
  final Widget child;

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
        child,
      ],
    );
  }
}

/// G2 伪玻璃卡：--card 半透明底 + --g2-bd 边 + 高光/阴影，长列表不加 blur。
class BriefGlassCard extends StatelessWidget {
  const BriefGlassCard({
    super.key,
    required this.child,
    this.radius = Tokens.radius,
    this.borderColor,
    this.borderWidth = 1,
  });
  final Widget child;
  final double radius;
  final Color? borderColor;
  final double borderWidth;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Container(
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: borderColor ?? colors.edge,
          width: borderWidth,
        ),
        boxShadow: [Tokens.glassShadow(colors)],
      ),
      child: child,
    );
  }
}

/// 原站 I 图标 sparkle 的线条画法（components.tsx PATHS.sparkle）。
class BriefSparkle extends StatelessWidget {
  const BriefSparkle({super.key, required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _SparklePainter(color));
}

class _SparklePainter extends CustomPainter {
  const _SparklePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    // M12 3v4M12 17v4M3 12h4M17 12h4 + 四条斜线
    const lines = [
      (Offset(12, 3), Offset(12, 7)),
      (Offset(12, 17), Offset(12, 21)),
      (Offset(3, 12), Offset(7, 12)),
      (Offset(17, 12), Offset(21, 12)),
      (Offset(6, 6), Offset(8.5, 8.5)),
      (Offset(15.5, 15.5), Offset(18, 18)),
      (Offset(18, 6), Offset(15.5, 8.5)),
      (Offset(8.5, 15.5), Offset(6, 18)),
    ];
    for (final (a, b) in lines) {
      canvas.drawLine(a, b, paint);
    }
  }

  @override
  bool shouldRepaint(_SparklePainter old) => old.color != color;
}

/// .empty：padding 56px 24px，64 圆底 + sparkle 30，文字 14 ink3。
class BriefEmpty extends StatelessWidget {
  const BriefEmpty(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 56, 24, 56),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: briefBlueSoft(context),
            ),
            alignment: Alignment.center,
            child: BriefSparkle(size: 30, color: colors.blue),
          ),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: colors.ink3),
          ),
          const SizedBox(height: 14),
        ],
      ),
    );
  }
}

/// .spin：26 圆，3px 边 --blue-soft2、顶边 --blue，0.8s 线性转。
class BriefSpin extends StatefulWidget {
  const BriefSpin({super.key});
  @override
  State<BriefSpin> createState() => _BriefSpinState();
}

class _BriefSpinState extends State<BriefSpin>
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
        child: Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: briefBlueSoft2(context), width: 3),
          ),
          child: CustomPaint(painter: _SpinTopPainter(colors.blue)),
        ),
      ),
    );
  }
}

class _SpinTopPainter extends CustomPainter {
  const _SpinTopPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    // 顶边一段弧盖住底圈（border-top-color）
    canvas.drawArc(Offset.zero & size, -math.pi / 2 - 0.7, 1.4, false, paint);
  }

  @override
  bool shouldRepaint(_SpinTopPainter old) => old.color != color;
}

enum _Metric {
  temperature('温度'),
  ultraviolet('紫外线'),
  wind('风力');

  const _Metric(this.label);
  final String label;
}

/// 看板页。board 为空时按原站走空态；regionMissing 对应后端 unknown_region
/// 的「即将上线」空态（当前 repository 接口没有地区参数，恒为汕头一期）。
class ShantouView extends StatefulWidget {
  const ShantouView(
    this.board, {
    super.key,
    this.loading = false,
    this.regionMissing = false,
    this.active = true,
  });
  final ShantouBoard? board;
  final bool loading;
  final bool regionMissing;
  final bool active;

  @override
  State<ShantouView> createState() => _ShantouViewState();
}

class _ShantouViewState extends State<ShantouView> {
  _Metric metric = _Metric.temperature;
  bool menuOpen = false;

  // 地区注册表照原站 regions.ts：目前只有汕头一地。
  static const regions = [('shantou', '汕头')];
  String region = 'shantou';

  String _fmtDate(String s) {
    final p = s.split('-');
    if (p.length != 3) return s;
    return '${int.tryParse(p[1]) ?? p[1]}月${int.tryParse(p[2]) ?? p[2]}日';
  }

  String _meta(EventMeta meta) {
    final target = DateTime.tryParse(meta.countdownTo ?? '');
    if (target == null) return meta.value;
    final now = DateTime.now();
    final days = DateTime.utc(
      target.year,
      target.month,
      target.day,
    ).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
    return days > 0
        ? '距开幕 $days 天'
        : days == 0
        ? '就是今天'
        : '已开幕';
  }

  @override
  Widget build(BuildContext context) {
    final board = widget.board;
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth <= 560;
        final maxWidth = constraints.maxWidth >= Tokens.desktop ? 880.0 : 760.0;
        return Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Stack(
              children: [
                SingleChildScrollView(
                  key: const PageStorageKey('shantou'),
                  // 底栏浮在覆盖层上（原站滚动区止于底栏），底部让出底栏高
                  padding: narrow
                      ? EdgeInsets.fromLTRB(
                          10,
                          10,
                          10,
                          36 +
                              (constraints.maxWidth < Tokens.desktop
                                  ? Tokens.tabHeight
                                  : 0),
                        )
                      : EdgeInsets.fromLTRB(
                          14,
                          12,
                          14,
                          40 +
                              (constraints.maxWidth < Tokens.desktop
                                  ? Tokens.tabHeight
                                  : 0),
                        ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: narrow ? 12 : 14,
                    children: [
                      _regionBar(context),
                      if (widget.loading)
                        Align(
                          child: widget.active
                              ? const BriefSpin()
                              : const SizedBox.shrink(),
                        )
                      else if (widget.regionMissing)
                        const BriefEmpty('该地区看板即将上线，敬请期待')
                      else if (board == null)
                        const BriefEmpty('还没有看板数据，周末会生成新一期')
                      else
                        ..._sections(context, board, narrow),
                    ],
                  ),
                ),
                if (menuOpen) ...[
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => menuOpen = false),
                      child: const SizedBox.expand(),
                    ),
                  ),
                  Positioned(
                    left: narrow ? 10 : 14,
                    top: (narrow ? 10 : 12) + 45,
                    child: _regionMenu(context),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  // .st-region-pill：1.5 边、--card 底、15px 600、padding 8px 12px 8px 14px、圆角 20，按下 .95
  Widget _regionBar(BuildContext context) {
    final colors = Tokens.palette(context);
    final name = regions.firstWhere((r) => r.$1 == region).$2;
    return Align(
      alignment: Alignment.centerLeft,
      child: PressScale(
        scale: .95,
        child: Material(
          color: colors.card,
          borderRadius: BorderRadius.circular(20),
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () => setState(() => menuOpen = !menuOpen),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: colors.line, width: 1.5),
              ),
              padding: const EdgeInsets.fromLTRB(14, 8, 12, 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  Text(
                    name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: colors.ink,
                    ),
                  ),
                  Icon(Icons.chevron_right, size: 14, color: colors.ink),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // .st-region-menu：G3 浮层、min-width 170、圆角 16、padding 6、menuIn .2s
  Widget _regionMenu(BuildContext context) {
    final colors = Tokens.palette(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 200),
      curve: briefEase,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, -6 * (1 - t)),
          child: Transform.scale(scale: .97 + .03 * t, child: child),
        ),
      ),
      child: Container(
        constraints: const BoxConstraints(minWidth: 170, maxWidth: 320),
        decoration: BoxDecoration(
          color: colors.bg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: colors.edge),
          boxShadow: const [
            BoxShadow(
              offset: Offset(0, 12),
              blurRadius: 32,
              color: Color.fromRGBO(15, 27, 45, .14),
            ),
          ],
        ),
        padding: const EdgeInsets.all(6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (id, name) in regions)
              PressScale(
                scale: .98,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    highlightColor: briefBlueSoft(context),
                    splashColor: Colors.transparent,
                    onTap: () => setState(() {
                      region = id;
                      menuOpen = false;
                    }),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
                      child: Row(
                        spacing: 10,
                        children: [
                          if (id == region)
                            Icon(Icons.check, size: 15, color: colors.blueDeep)
                          else
                            const SizedBox(width: 15),
                          Text(
                            name,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: id == region
                                  ? FontWeight.w700
                                  : FontWeight.normal,
                              color: id == region
                                  ? colors.blueDeep
                                  : colors.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            Container(
              margin: const EdgeInsets.only(top: 4),
              padding: const EdgeInsets.fromLTRB(12, 9, 12, 7),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: colors.line)),
              ),
              child: Text(
                '更多地区即将上线',
                style: TextStyle(fontSize: 12.5, color: colors.ink3),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _sections(
    BuildContext context,
    ShantouBoard board,
    bool narrow,
  ) {
    final colors = Tokens.palette(context);
    return [
      if (board.hero != null) _hero(context, board, narrow),
      if (board.sun != null) _sunCard(context, board),
      if (board.tiles.isNotEmpty)
        _grid(context, narrow, [
          for (final tile in board.tiles) _tile(context, tile),
        ]),
      if (board.life.isNotEmpty)
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _secHead(context, Icons.info_outline, '生活指数', board.lifeSub),
            _grid(context, narrow, [
              for (final item in board.life) _lifeItem(context, item),
            ]),
          ],
        ),
      if (board.forecast.isNotEmpty)
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _secHead(
              context,
              Icons.bar_chart,
              '四日预报',
              '',
              trailing: _forecastTabs(context),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(2, 2, 2, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 10,
                children: [
                  for (final day in board.forecast)
                    _forecastCard(context, day, narrow),
                ],
              ),
            ),
          ],
        ),
      if (board.trips.isNotEmpty)
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _secHead(context, Icons.favorite_border, '周末两日游', board.tripsSub),
            for (final (index, trip) in board.trips.indexed) ...[
              if (index > 0) const SizedBox(height: 10),
              _tripCard(context, trip, narrow, showMedia: index < 4),
            ],
          ],
        ),
      if (board.events.isNotEmpty)
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _secHead(
              context,
              Icons.local_fire_department_outlined,
              '展会时间线',
              board.eventsSub,
            ),
            for (final event in board.events) _eventRow(context, event, narrow),
            if (board.eventsNote.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  board.eventsNote,
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.ink3,
                    height: 1.6,
                  ),
                ),
              ),
          ],
        ),
      if (board.advice.isNotEmpty)
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _secHead(context, Icons.check, '出行建议', ''),
            _grid(context, narrow, [
              for (final item in board.advice)
                BriefGlassCard(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 6,
                      children: [
                        Text(
                          item.title,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: colors.ink,
                          ),
                        ),
                        Text(
                          item.text,
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.ink2,
                            height: 1.6,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ]),
          ],
        ),
      if (board.foot.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
          child: Text(
            board.foot,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11, color: colors.ink3, height: 1.6),
          ),
        ),
    ];
  }

  Widget _grid(BuildContext context, bool narrow, List<Widget> cards) {
    final gap = narrow ? 8.0 : 10.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = (constraints.maxWidth - gap) / 2;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final card in cards) SizedBox(width: width, child: card),
          ],
        );
      },
    );
  }

  // .st-sec-head / .st-sec-title / .st-sec-sub
  Widget _secHead(
    BuildContext context,
    IconData icon,
    String title,
    String sub, {
    Widget? trailing,
  }) {
    final colors = Tokens.palette(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        spacing: 10,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              Icon(icon, size: 16, color: colors.blue),
              Text(
                title,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: colors.ink,
                ),
              ),
            ],
          ),
          const Spacer(),
          if (trailing != null)
            trailing
          else if (sub.isNotEmpty)
            Flexible(
              child: Text(
                sub,
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 12, color: colors.ink3),
              ),
            ),
        ],
      ),
    );
  }

  // .st-hero：高 300（窄屏 252）、圆角 16、渐变底 + 蒙版、白字压图。
  // 头图素材未进 Flutter assets（pubspec 不在可改范围），用原站 .st-hero
  // 自带的蓝渐变底 + 同款蒙版，版式高度不变。
  static String _heroImage(String date) {
    const pool = [
      'assets/board/nanao-lighthouse.jpg',
      'assets/board/hero-lighthouse-sunset.jpg',
      'assets/board/hero-shantou-bay.jpg',
    ];
    final parsed = DateTime.tryParse(date);
    if (parsed == null) return pool[0];
    final days = DateTime.utc(parsed.year, parsed.month, parsed.day)
            .millisecondsSinceEpoch ~/
        86400000;
    return pool[((days % pool.length) + pool.length) % pool.length];
  }

  Widget _hero(BuildContext context, ShantouBoard board, bool narrow) {
    final colors = Tokens.palette(context);
    final hero = board.hero!;
    const shadow = [
      Shadow(
        offset: Offset(0, 1),
        blurRadius: 6,
        color: Color.fromRGBO(6, 24, 40, .45),
      ),
    ];
    return ClipRRect(
      borderRadius: BorderRadius.circular(Tokens.radius),
      child: Container(
        height: narrow ? 252 : 300,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [colors.blue, colors.blueDeep],
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 原站 HERO_POOL 按期号日期轮换（Shantou.tsx pickHeroImage）
            Image.asset(
              _heroImage(board.date),
              fit: BoxFit.cover,
              filterQuality: FilterQuality.high,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color.fromRGBO(6, 24, 40, .42),
                    Color.fromRGBO(6, 24, 40, .08),
                    Color.fromRGBO(6, 24, 40, .18),
                    Color.fromRGBO(6, 24, 40, .72),
                  ],
                  stops: [0, .34, .58, 1],
                ),
              ),
            ),
            Padding(
              padding: narrow
                  ? const EdgeInsets.fromLTRB(16, 16, 16, 32)
                  : const EdgeInsets.fromLTRB(20, 20, 20, 34),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        hero.place,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: Colors.white.withValues(alpha: .95),
                          shadows: shadow,
                        ),
                      ),
                      Text(
                        '${_fmtDate(board.date)} ${board.weekday}'.trim(),
                        style: TextStyle(
                          fontSize: 13,
                          color: Colors.white.withValues(alpha: .85),
                          shadows: shadow,
                        ),
                      ),
                    ],
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: hero.condition,
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const TextSpan(
                              text: ' ',
                              style: TextStyle(fontSize: 28),
                            ),
                            TextSpan(
                              text: '${_num(hero.tempC)}°C',
                              style: TextStyle(
                                fontSize: narrow ? 48 : 56,
                                fontWeight: FontWeight.w700,
                                height: 1,
                              ),
                            ),
                          ],
                        ),
                        style: const TextStyle(
                          color: Colors.white,
                          shadows: shadow,
                        ),
                      ),
                      if (hero.sub.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            hero.sub,
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.white.withValues(alpha: .92),
                              shadows: shadow,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _num(num value) =>
      value == value.roundToDouble() ? '${value.toInt()}' : '$value';

  // .st-sun：太阳轨迹，圆点按打开时刻实时算（只在看板日期为今天时显示）
  Widget _sunCard(BuildContext context, ShantouBoard board) {
    final colors = Tokens.palette(context);
    final sun = board.sun!;
    int? toMin(String t) {
      final p = t.split(':');
      if (p.length < 2) return null;
      final h = int.tryParse(p[0]);
      final m = int.tryParse(p[1]);
      return h == null || m == null ? null : h * 60 + m;
    }

    final sunriseMin = toMin(sun.sunrise);
    final sunsetMin = toMin(sun.sunset);
    final valid =
        sunriseMin != null && sunsetMin != null && sunsetMin > sunriseMin;
    final now = DateTime.now();
    final nowMin = now.hour * 60 + now.minute;
    final today =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    String status = '';
    Offset? dot;
    if (valid && today == board.date) {
      if (nowMin < sunriseMin) {
        status = '太阳还没升起 · 日出 ${sun.sunrise} · 日光时长 ${sun.daylight}';
      } else if (nowMin > sunsetMin) {
        status = '太阳已在 ${sun.sunset} 落山 · 今夜最低 ${_num(sun.nightLowC ?? 0)}°C';
      } else {
        final frac = (nowMin - sunriseMin) / (sunsetMin - sunriseMin);
        dot = Offset(
          160 - 140 * math.cos(math.pi * frac),
          148 - 132 * math.sin(math.pi * frac),
        );
        final left = sunsetMin - nowMin;
        status = '距日落还有 ${left ~/ 60}小时${left % 60}分 · 日光时长 ${sun.daylight}';
      }
    }
    if (status.isEmpty) {
      status =
          '日出 ${sun.sunrise.isEmpty ? '--' : sun.sunrise} · 日落 ${sun.sunset.isEmpty ? '--' : sun.sunset}'
          '${sun.daylight.isNotEmpty ? ' · 日光时长 ${sun.daylight}' : ''}';
    }
    return BriefGlassCard(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              spacing: 6,
              children: [
                Icon(Icons.access_time, size: 16, color: colors.blue),
                Text(
                  '太阳轨迹',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: colors.ink,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            LayoutBuilder(
              builder: (context, constraints) {
                final scale = constraints.maxWidth / 320;
                return SizedBox(
                  height: 168 * scale,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: CustomPaint(
                          painter: _SunPainter(line: colors.line, dot: dot),
                        ),
                      ),
                      Positioned(
                        left: 20 * scale - 30,
                        bottom: 0,
                        width: 60,
                        child: Text(
                          sun.sunrise,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11 * scale,
                            color: colors.ink2,
                          ),
                        ),
                      ),
                      Positioned(
                        left: 300 * scale - 30,
                        bottom: 0,
                        width: 60,
                        child: Text(
                          sun.sunset,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11 * scale,
                            color: colors.ink2,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                status,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: colors.ink2),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // .st-tile：padding 14、gap 8；罗盘/AQI/湿度条按数据字段出现
  Widget _tile(BuildContext context, WeatherTile tile) {
    final colors = Tokens.palette(context);
    final isUv = tile.label.contains('紫外线') || tile.label.contains('UV');
    return BriefGlassCard(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    tile.label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: colors.ink2,
                    ),
                  ),
                ),
                if (tile.compassDeg != null)
                  _Compass(deg: tile.compassDeg!.toDouble()),
              ],
            ),
            Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: tile.value,
                        style: TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.w700,
                          height: 1.1,
                          color: colors.ink,
                        ),
                      ),
                      if (tile.unit.isNotEmpty)
                        TextSpan(
                          text: tile.unit,
                          style: TextStyle(fontSize: 14, color: colors.ink2),
                        ),
                    ],
                  ),
                ),
                if (tile.badge.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: isUv ? Tokens.orange : briefBlueSoft(context),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      tile.badge,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: isUv ? Colors.white : colors.blueDeep,
                      ),
                    ),
                  ),
              ],
            ),
            if (tile.bar != null) _bar(context, tile.bar!, hot: false),
            if (tile.markerPct != null) _aqi(context, tile.markerPct!),
            if (tile.note.isNotEmpty)
              Text(
                tile.note,
                style: TextStyle(fontSize: 12, color: colors.ink3, height: 1.5),
              ),
          ],
        ),
      ),
    );
  }

  // .st-bar：高 6、圆角 999、底 --blue-soft2、填充 --blue（hot 橙），宽度 .5s 过渡
  Widget _bar(BuildContext context, num value, {required bool hot}) {
    final colors = Tokens.palette(context);
    return Container(
      height: 6,
      decoration: BoxDecoration(
        color: briefBlueSoft2(context),
        borderRadius: BorderRadius.circular(999),
      ),
      clipBehavior: Clip.antiAlias,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: value.clamp(0, 100) / 100),
        duration: const Duration(milliseconds: 500),
        curve: briefEase,
        builder: (context, t, _) => FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: t,
          child: Container(
            decoration: BoxDecoration(
              color: hot ? Tokens.orange : colors.blue,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        ),
      ),
    );
  }

  Widget _aqi(BuildContext context, num markerPct) {
    final colors = Tokens.palette(context);
    const segs = [
      Color(0xff3cc16b),
      Color(0xfff2d230),
      Color(0xfff59a23),
      Color(0xffe8453c),
      Color(0xff9b4dca),
      Color(0xff7a1f2e),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: LayoutBuilder(
        builder: (context, constraints) => SizedBox(
          height: 14,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                top: 2,
                left: 0,
                right: 0,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: Row(
                    spacing: 1,
                    children: [
                      for (final color in segs)
                        Expanded(child: Container(height: 8, color: color)),
                    ],
                  ),
                ),
              ),
              Positioned(
                top: 0,
                left: constraints.maxWidth * markerPct.clamp(0, 100) / 100 - 2,
                child: Container(
                  width: 4,
                  height: 14,
                  decoration: BoxDecoration(
                    color: colors.ink,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _lifeItem(BuildContext context, LifeIndex item) {
    final colors = Tokens.palette(context);
    return BriefGlassCard(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Row(
              spacing: 8,
              children: [
                Expanded(
                  child: Text(
                    item.name,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: colors.ink,
                    ),
                  ),
                ),
                Text(
                  item.level,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 13,
                    color: item.hot ? Tokens.orange : colors.blueDeep,
                  ),
                ),
              ],
            ),
            _bar(context, item.bar ?? 0, hot: item.hot),
            Text(
              item.text,
              style: TextStyle(fontSize: 12, color: colors.ink3, height: 1.5),
            ),
          ],
        ),
      ),
    );
  }

  // .st-fc-tabs：padding 2、圆角 999、底 --blue-soft2 + 边；选中实心蓝
  Widget _forecastTabs(BuildContext context) {
    final colors = Tokens.palette(context);
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: briefBlueSoft2(context),
        border: Border.all(color: colors.line),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final option in _Metric.values)
            Material(
              color: metric == option ? colors.blue : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => setState(() => metric = option),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    option.label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: metric == option ? Colors.white : colors.ink2,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _forecastCard(BuildContext context, Forecast day, bool narrow) {
    final colors = Tokens.palette(context);
    final big = switch (metric) {
      _Metric.temperature => ('${_num(day.hiC)}°', ' / ${_num(day.loC)}°'),
      _Metric.ultraviolet => (day.uv, ' ${day.uvLabel}'),
      _Metric.wind => ('${_num(day.windKmh)}', ' km/h ${day.windDir}'),
    };
    return SizedBox(
      width: narrow ? 128 : 140,
      child: BriefGlassCard(
        borderColor: day.today ? colors.blue : null,
        borderWidth: day.today ? 2 : 1,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            spacing: 6,
            children: [
              Wrap(
                spacing: 6,
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    day.weekday,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: colors.ink,
                    ),
                  ),
                  Text(
                    day.dateLabel,
                    style: TextStyle(fontSize: 13, color: colors.ink3),
                  ),
                  if (day.today)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: colors.blue,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: const Text(
                        '今天',
                        style: TextStyle(fontSize: 10, color: Colors.white),
                      ),
                    ),
                ],
              ),
              Icon(
                switch (day.icon) {
                  'sun' => Icons.wb_sunny_outlined,
                  'cloud' => Icons.cloud_outlined,
                  _ => Icons.wb_cloudy_outlined,
                },
                size: 40,
                color: colors.blue,
              ),
              Text(
                day.condition,
                style: TextStyle(fontSize: 13, color: colors.ink2),
              ),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: big.$1,
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        color: colors.ink,
                      ),
                    ),
                    TextSpan(
                      text: big.$2,
                      style: TextStyle(fontSize: 12, color: colors.ink2),
                    ),
                  ],
                ),
                textAlign: TextAlign.center,
              ),
              if (day.note.isNotEmpty)
                Text(
                  day.note,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.ink3,
                    height: 1.5,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // .st-trip：padding 14、gap 8；媒体区高 150（窄屏 128）贴边
  Widget _tripCard(
    BuildContext context,
    Trip trip,
    bool narrow, {
    required bool showMedia,
  }) {
    final colors = Tokens.palette(context);
    return BriefGlassCard(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(Tokens.radius),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showMedia)
              Container(
                height: narrow ? 128 : 150,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [colors.blue, colors.blueDeep],
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        trip.dayLabel,
                        style: TextStyle(fontSize: 12, color: colors.ink3),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: briefBlueSoft(context),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          trip.theme,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: colors.blueDeep,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Text(
                    trip.title,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: colors.ink,
                    ),
                  ),
                  Text(
                    trip.body,
                    style: TextStyle(
                      fontSize: 13,
                      color: colors.ink2,
                      height: 1.65,
                    ),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final stop in trip.stops)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: briefBlueSoft2(context),
                            border: Border.all(color: colors.line),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            stop,
                            style: TextStyle(fontSize: 12, color: colors.ink2),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // .st-ev：日期 76 / 线 20 / 卡（窄屏 62 / 16），gap 6
  Widget _eventRow(BuildContext context, BoardEvent event, bool narrow) {
    final colors = Tokens.palette(context);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          SizedBox(
            width: narrow ? 62 : 76,
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                spacing: 2,
                children: [
                  Text(
                    event.dateLabel,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: colors.ink,
                    ),
                  ),
                  Text(
                    event.weekLabel,
                    textAlign: TextAlign.right,
                    style: TextStyle(fontSize: 11, color: colors.ink3),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(
            width: narrow ? 16 : 20,
            child: Stack(
              alignment: Alignment.topCenter,
              children: [
                Positioned(
                  top: 0,
                  bottom: 0,
                  child: Container(width: 2, color: colors.line),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: event.next ? const Color(0xffd4a017) : colors.blue,
                      border: Border.all(color: colors.card, width: 2),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: BriefGlassCard(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 6,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          Expanded(
                            child: Text(
                              event.title,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                height: 1.4,
                                color: colors.ink,
                              ),
                            ),
                          ),
                          if (event.badge.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: briefBlueSoft(context),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                event.badge,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: colors.blueDeep,
                                ),
                              ),
                            ),
                        ],
                      ),
                      for (final meta in event.meta)
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '${meta.key}：',
                                style: TextStyle(color: colors.ink3),
                              ),
                              TextSpan(
                                text: _meta(meta),
                                style: TextStyle(color: colors.ink2),
                              ),
                            ],
                          ),
                          style: const TextStyle(fontSize: 12, height: 1.55),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// .st-compass：44 圆、1.5 边、方位字 9px、箭头按角度旋转 .5s
class _Compass extends StatelessWidget {
  const _Compass({required this.deg});
  final double deg;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    Widget label(String text, Alignment alignment, EdgeInsets padding) => Align(
      alignment: alignment,
      child: Padding(
        padding: padding,
        child: Text(
          text,
          style: TextStyle(fontSize: 9, height: 1, color: colors.ink3),
        ),
      ),
    );
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: colors.line, width: 1.5),
      ),
      child: Stack(
        children: [
          label('北', Alignment.topCenter, const EdgeInsets.only(top: 2)),
          label('南', Alignment.bottomCenter, const EdgeInsets.only(bottom: 2)),
          label('东', Alignment.centerRight, const EdgeInsets.only(right: 3)),
          label('西', Alignment.centerLeft, const EdgeInsets.only(left: 3)),
          Center(
            child: AnimatedRotation(
              turns: deg / 360,
              duration: const Duration(milliseconds: 500),
              curve: briefEase,
              child: CustomPaint(
                size: const Size.square(22),
                painter: _CompassArrowPainter(colors.blue),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompassArrowPainter extends CustomPainter {
  const _CompassArrowPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    // M12 2l4 10h-3v10h-2V12H8z
    final path = Path()
      ..moveTo(12, 2)
      ..lineTo(16, 12)
      ..lineTo(13, 12)
      ..lineTo(13, 22)
      ..lineTo(11, 22)
      ..lineTo(11, 12)
      ..lineTo(8, 12)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_CompassArrowPainter old) => old.color != color;
}

/// 太阳轨迹 SVG：viewBox 320x168，地平线 y148，椭圆弧 rx140 ry132 虚线橙。
class _SunPainter extends CustomPainter {
  const _SunPainter({required this.line, required this.dot});
  final Color line;
  final Offset? dot;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 320, size.height / 168);
    canvas.drawLine(
      const Offset(10, 148),
      const Offset(310, 148),
      Paint()
        ..color = line
        ..strokeWidth = 1.5,
    );
    final arc = Path()
      ..addArc(
        Rect.fromCenter(
          center: const Offset(160, 148),
          width: 280,
          height: 264,
        ),
        math.pi,
        math.pi,
      );
    final paint = Paint()
      ..color = Tokens.orange
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (final metric in arc.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = math.min(distance + 4, metric.length);
        canvas.drawPath(metric.extractPath(distance, end), paint);
        distance = end + 5;
      }
    }
    if (dot != null) {
      canvas.drawCircle(
        dot!,
        11,
        Paint()..color = Tokens.orange.withValues(alpha: .28),
      );
      canvas.drawCircle(dot!, 6, Paint()..color = Tokens.orange);
    }
  }

  @override
  bool shouldRepaint(_SunPainter old) => old.line != line || old.dot != dot;
}
