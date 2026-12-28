import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/press_scale.dart';
import '../theme/tokens.dart';
import 'repository.dart';

// 原站对照：frontend/src/pages/Dictionary.tsx 离线词典包卡（.dict-pack）
// + frontend/src/styles.css .seg/.btn/.mini-btn/.tag/.empty/.spin/.toast/
// .safe-note 与玻璃 G2 伪玻璃。数值逐项抄原站，深浅走 Tokens.palette。

const dictEase = Cubic(0.32, 0.72, 0, 1);

/// body::before 背景光晕（styles.css 装饰加强版四层 radial）。
class DictGlow extends StatelessWidget {
  const DictGlow({super.key, required this.child});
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

/// @keyframes msgIn { from { opacity:0; transform:translateY(6px) } }
/// .dict-card/.review-card 0.25s var(--ease)。
class DictMsgIn extends StatefulWidget {
  const DictMsgIn({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.duration = const Duration(milliseconds: 250),
  });
  final Widget child;
  final Duration delay;
  final Duration duration;

  @override
  State<DictMsgIn> createState() => _DictMsgInState();
}

class _DictMsgInState extends State<DictMsgIn>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: widget.delay + widget.duration,
  )..forward();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = (widget.delay + widget.duration).inMilliseconds;
    final begin = total == 0 ? 0.0 : widget.delay.inMilliseconds / total;
    final animation = CurvedAnimation(
      parent: _controller,
      curve: Interval(begin, 1, curve: dictEase),
    );
    return FadeTransition(
      opacity: animation,
      child: AnimatedBuilder(
        animation: animation,
        builder: (_, child) => Transform.translate(
          offset: Offset(0, 6 * (1 - animation.value)),
          child: child,
        ),
        child: widget.child,
      ),
    );
  }
}

/// .seg：flex、blue-soft 底、radius14、padding3、gap2；
/// button flex1、13px/600、padding 8px 4px、radius11、ink2；
/// .on 底 --g-seg-on、blue-deep、shadow 0 1px 4px rgba(0,0,0,.08)；
/// transition background/color .2s（原站 seg 无按下缩放）。
class DictSeg extends StatelessWidget {
  const DictSeg({
    super.key,
    required this.labels,
    required this.selected,
    required this.onChanged,
  });
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: colors.blue.withValues(alpha: dark ? .14 : .12),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          for (final (index, label) in labels.indexed) ...[
            if (index > 0) const SizedBox(width: 2),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(index),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: dictEase,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: index == selected
                        ? (dark
                              ? Colors.white.withValues(alpha: .16)
                              : Colors.white.withValues(alpha: .95))
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(11),
                    boxShadow: index == selected
                        ? const [
                            BoxShadow(
                              color: Color.fromRGBO(0, 0, 0, .08),
                              offset: Offset(0, 1),
                              blurRadius: 4,
                            ),
                          ]
                        : null,
                  ),
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: index == selected ? colors.blueDeep : colors.ink2,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

enum DictBtnKind { primary, ghost, line }

/// .btn：radius12、blue 底白字、padding 11px 18px、16px/600、
/// :active scale(.96)、:disabled opacity .5；
/// .btn-ghost blue-soft 底 blue-deep 字；.btn-line 透明底 blue 字 1.5px blue 边。
class DictBtn extends StatelessWidget {
  const DictBtn({
    super.key,
    required this.label,
    required this.onTap,
    this.kind = DictBtnKind.primary,
    this.expand = false,
  });
  final String label;
  final VoidCallback? onTap;
  final DictBtnKind kind;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final (bg, fg, border) = switch (kind) {
      DictBtnKind.primary => (colors.blue, Colors.white, null),
      DictBtnKind.ghost => (
        colors.blue.withValues(alpha: dark ? .14 : .12),
        colors.blueDeep,
        null,
      ),
      DictBtnKind.line => (Colors.transparent, colors.blue, colors.blue),
    };
    final button = Opacity(
      opacity: onTap == null ? .5 : 1,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(Tokens.radiusSm),
          border: border == null ? null : Border.all(color: border, width: 1.5),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          maxLines: 1,
          softWrap: false,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: fg,
          ),
        ),
      ),
    );
    final tappable = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: expand ? SizedBox(width: double.infinity, child: button) : button,
    );
    return onTap == null ? tappable : PressScale(scale: .96, child: tappable);
  }
}

/// .mini-btn：1px --g2-bd 边、--card 底、blue-deep、12px/600、
/// radius14、padding 6px 12px、:active scale(.94)。
class DictMiniBtn extends StatelessWidget {
  const DictMiniBtn({
    super.key,
    required this.label,
    required this.onTap,
    this.color,
    this.fontSize = 12,
  });
  final String label;
  final VoidCallback? onTap;
  final Color? color;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final button = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.edge),
      ),
      child: Text(
        label,
        maxLines: 1,
        softWrap: false,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w600,
          color: color ?? colors.blueDeep,
        ),
      ),
    );
    final tappable = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: button,
    );
    return onTap == null ? tappable : PressScale(scale: .94, child: tappable);
  }
}

/// .tag：11px/600、blue-soft 底、blue-deep、radius8、padding 2px 8px。
class DictTag extends StatelessWidget {
  const DictTag(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: colors.blue.withValues(alpha: dark ? .14 : .12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: colors.blueDeep,
        ),
      ),
    );
  }
}

/// .spin：26px、3px 边 blue-soft2、顶边 blue、0.8s linear infinite。
class DictSpin extends StatefulWidget {
  const DictSpin({super.key});

  @override
  State<DictSpin> createState() => _DictSpinState();
}

class _DictSpinState extends State<DictSpin>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final track = colors.blue.withValues(alpha: dark ? .26 : .20);
    return Center(
      child: RotationTransition(
        turns: _controller,
        child: CustomPaint(
          size: const Size.square(26),
          painter: _DictSpinPainter(colors.blue, track),
        ),
      ),
    );
  }
}

class _DictSpinPainter extends CustomPainter {
  const _DictSpinPainter(this.active, this.track);
  final Color active;
  final Color track;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = track;
    canvas.drawCircle(size.center(Offset.zero), size.width / 2 - 1.5, base);
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..color = active;
    canvas.drawArc(rect.deflate(1.5), -1.5708, 1.5708, false, arc);
  }
  @override
  bool shouldRepaint(_DictSpinPainter old) =>
      old.active != active || old.track != track;
}

/// .empty：padding 56px 24px、ink3；.empty-icon 64px 圆 blue-soft/blue
/// margin-bottom 12；.empty-text 14px margin-bottom 14。
class DictEmpty extends StatelessWidget {
  const DictEmpty(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 56),
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: colors.blue.withValues(alpha: dark ? .14 : .12),
            ),
            child: Icon(
              Icons.auto_awesome_outlined,
              size: 30,
              color: colors.blue,
            ),
          ),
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

/// .safe-note：12px、ink2、lh1.7、blue-soft 底、radius12、
/// padding 10px 12px、margin-top 10。
class DictSafeNote extends StatelessWidget {
  const DictSafeNote({super.key, required this.child, this.color});
  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colors.blue.withValues(alpha: dark ? .14 : .12),
        borderRadius: BorderRadius.circular(Tokens.radiusSm),
      ),
      child: DefaultTextStyle(
        style: TextStyle(
          fontSize: 12,
          height: 1.7,
          color: color ?? colors.ink2,
        ),
        child: child,
      ),
    );
  }
}

/// .toast：fixed、left50%、bottom tab-h+28、rgba(15,27,45,.92) 白字、
/// padding 10px 18px、radius20、14px、max-width 90vw、toastIn .25s、2s 消失。
/// 调用方用 Stack 包页面并把本组件放最后；[message]/[tick] 变化时重弹。
class DictToast extends StatefulWidget {
  const DictToast({super.key, required this.message, required this.tick});
  final String message;
  final int tick;

  @override
  State<DictToast> createState() => _DictToastState();
}

class _DictToastState extends State<DictToast> {
  bool _show = false;
  Timer? _timer;

  @override
  void didUpdateWidget(DictToast old) {
    super.didUpdateWidget(old);
    if (widget.tick != old.tick && widget.message.isNotEmpty) {
      _timer?.cancel();
      setState(() => _show = true);
      _timer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _show = false);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_show || widget.message.isEmpty) return const SizedBox.shrink();
    return Positioned(
      left: 0,
      right: 0,
      bottom: Tokens.tabHeight + 28,
      child: Center(
        child: TweenAnimationBuilder<double>(
          key: ValueKey(widget.tick),
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 250),
          curve: dictEase,
          builder: (_, value, child) => Opacity(
            opacity: value,
            child: Transform.translate(
              offset: Offset(0, 10 * (1 - value)),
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
              widget.message,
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

/// G2 伪玻璃卡底：--card 底、--g2-bd 边、--g2-hi+--g2-sh 阴影（无 blur）。
BoxDecoration dictCardDecoration(BuildContext context, double radius) {
  final colors = Tokens.palette(context);
  return BoxDecoration(
    color: colors.card,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: colors.edge),
    boxShadow: [
      BoxShadow(
        color: Colors.white.withValues(
          alpha: Theme.of(context).brightness == Brightness.dark ? .10 : .90,
        ),
        offset: const Offset(0, 1),
      ),
      Tokens.glassShadow(colors),
    ],
  );
}

/// 离线词典包卡（Dictionary.tsx .dict-pack，查词栏底部常驻）：
/// 标题行 + 「接口就绪」tag + 英汉词典行，状态跟真实包走。
/// 包状态经 [onPackChanged] 同步给词典页（离线 seg 下的下载区要用同一状态，
/// 且 watchPack 可能是单订阅流，只能在这里订一次）。
class PackRow extends StatefulWidget {
  const PackRow({
    super.key,
    required this.repository,
    required this.cachedCount,
    required this.onPackChanged,
  });
  final DictionaryRepository repository;
  final int cachedCount;
  final ValueChanged<OfflinePack?> onPackChanged;

  @override
  State<PackRow> createState() => _PackRowState();
}

class _PackRowState extends State<PackRow> {
  late final Stream<OfflinePack> _stream = widget.repository.watchPack();
  OfflinePack? _reported;
  bool _hasReported = false;

  void _report(OfflinePack? pack) {
    if (_hasReported && identical(_reported, pack)) return;
    _hasReported = true;
    _reported = pack;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onPackChanged(pack);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return StreamBuilder<OfflinePack>(
      stream: _stream,
      builder: (context, snapshot) {
        final pack = snapshot.data;
        _report(pack);
        // 原站状态行：已下载（N 词）/ 下载中… / 词库待接入。
        // 仓库接口只给版本串不给词数，版本串原样进括号。
        final status = switch (pack) {
          Installed(:final version) =>
            version.isEmpty ? '已下载' : '已下载（$version）',
          Downloading(:final progress) => '下载中… ${(progress * 100).round()}%',
          _ => '词库待接入',
        };
        return Container(
          margin: const EdgeInsets.only(top: 18),
          padding: const EdgeInsets.all(18),
          decoration: dictCardDecoration(context, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: colors.line)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '离线词典包',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: colors.ink,
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              widget.cachedCount > 0
                                  ? '已缓存 ${widget.cachedCount} 个查过的词，没网也能看'
                                  : '查过的词会自动存下来，没网也能看',
                              style: TextStyle(
                                fontSize: 13,
                                color: colors.ink2,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    const DictTag('接口就绪'),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '英汉词典',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: colors.ink,
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              '英语 → 简体中文',
                              style: TextStyle(
                                fontSize: 13,
                                color: colors.ink2,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      status,
                      style: TextStyle(fontSize: 13, color: colors.ink3),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
