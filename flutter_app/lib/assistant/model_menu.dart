import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/glass.dart';
import '../theme/tokens.dart';
import 'controller.dart';
import 'models.dart';

/// 模型胶囊 + 菜单，逐项对原站 Assistant.tsx 1236-1283 行与
/// styles.css .model-pill/.model-menu（330-355 行）：
/// 菜单宽 max-content（min150/max320）、padding6、圆角16、底色
/// --bg 全不透明（GlassTier.menu）；行 padding 10/12/10/10、圆角10、
/// 15px、gap10，选中蓝粗体+左侧✓15；组标题 12px/700 ink3
/// padding 8/12/4；功能行图标15+文案，开启右侧✓（不是开关）；
/// 查课本默认开。个人模型主名=有效模型名、右侧小字=供应商名
/// （marginLeft:auto 右对齐），照原站 renderModelRow。
class ModelMenu extends StatefulWidget {
  const ModelMenu({
    super.key,
    required this.chat,
    required this.personal,
    this.availability,
  });

  final AssistantController chat;
  final AsyncSnapshot<List<ModelOption>> personal;

  /// 原站 builtinModels/webSearchAvailable 依据；null=还没查到
  /// （内置行不出现、联网搜索禁用，Assistant.tsx:1145-1150,1264）。
  final ModelAvailability? availability;

  @override
  State<ModelMenu> createState() => _ModelMenuState();
}

class _ModelMenuState extends State<ModelMenu> {
  final _link = LayerLink();
  OverlayEntry? _entry;
  bool _open = false;

  AssistantController get chat => widget.chat;

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  void _close() {
    _entry?.remove();
    _entry = null;
    if (_open && mounted) setState(() => _open = false);
    _open = false;
  }

  void _toggle() {
    if (_open) {
      _close();
      return;
    }
    _open = true;
    _entry = OverlayEntry(builder: _overlay);
    Overlay.of(context).insert(_entry!);
    setState(() {});
  }

  void _refresh() {
    _entry?.markNeedsBuild();
    if (mounted) setState(() {});
  }

  Widget _overlay(BuildContext context) {
    final colors = Tokens.palette(context);
    final personal = widget.personal;
    // 原站 effectiveModelName（api.ts:738-745）：深度思考开时
    // OpenAI 切 o3、Gemini 切 gemini-2.5-flash（已是推理模型不切）。
    String displayName(ModelOption o) {
      if (!chat.deepThinking || o.name.isEmpty) return o.name;
      if (o.id == 'openai' && !RegExp(r'^(o1|o3|o4)(-|$)').hasMatch(o.name)) {
        return 'o3';
      }
      if (o.id == 'gemini' && !RegExp(r'gemini-(2\.5|3)').hasMatch(o.name)) {
        return 'gemini-2.5-flash';
      }
      return o.name;
    }

    final avail = widget.availability;
    final builtinOptions = <ModelOption>[
      if (avail?.gptAvailable ?? false)
        (id: 'gpt', name: 'GPT', hint: '不用填 Key · 默认'),
      if ((avail?.builtinAvailable ?? false) &&
          (avail?.builtinLabel.isNotEmpty ?? false))
        (id: 'zhipu', name: avail!.builtinLabel, hint: '不用填 Key'),
    ];
    // 原站我的模型固定四行（Assistant.tsx:31-39）：设置还没读到/
    // 读失败也照常出现，不显自创的空/加载/错误行。
    final personalOptions = (personal.data?.isNotEmpty ?? false)
        ? personal.data!
        : const <ModelOption>[
            (id: 'deepseek', name: 'DeepSeek', hint: 'DeepSeek'),
            (id: 'gemini', name: 'Gemini', hint: 'Gemini'),
            (id: 'openai', name: 'OpenAI', hint: 'OpenAI'),
            (id: 'custom', name: '智谱', hint: '智谱'),
          ];
    Widget label(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: colors.ink3,
          fontFamilyFallback: const ['NotoSansSC'],
        ),
      ),
    );
    Widget divider() => Container(
      height: 1,
      color: colors.line,
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
    );
    Widget row({
      required Widget child,
      required VoidCallback onTap,
      bool on = false,
    }) => Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
          child: DefaultTextStyle(
            style: TextStyle(
              fontSize: 15,
              color: on ? colors.blueDeep : colors.ink,
              fontWeight: on ? FontWeight.w700 : FontWeight.normal,
              fontFamilyFallback: const ['NotoSansSC'],
            ),
            child: child,
          ),
        ),
      ),
    );
    Widget modelRow(ModelOption option) {
      final on = chat.model == option;
      return row(
        on: on,
        onTap: () {
          chat.model = option;
          _close();
        },
        child: Row(
          spacing: 10,
          children: [
            if (on) Icon(Icons.check, size: 15, color: colors.blueDeep),
            Expanded(
              child: Text(
                displayName(option),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (option.hint != null) ...[
              const SizedBox(width: 14),
              Text(
                option.hint!,
                style: TextStyle(
                  fontSize: 12,
                  color: (on ? colors.blueDeep : colors.ink).withValues(
                    alpha: .55,
                  ),
                  fontWeight: FontWeight.normal,
                  fontFamilyFallback: const ['NotoSansSC'],
                ),
              ),
            ],
          ],
        ),
      );
    }

    Widget featureRow(
      IconData icon,
      String text,
      bool on,
      ValueChanged<bool> set, {
      bool enabled = true,
      String? disabledHint,
      String? tooltip,
    }) {
      final content = row(
        on: on && enabled,
        onTap: enabled
            ? () {
                set(!on);
                _refresh();
              }
            : () {},
        child: Row(
          spacing: 10,
          children: [
            Icon(
              icon,
              size: 15,
              color: on && enabled ? colors.blueDeep : colors.ink,
            ),
            Expanded(child: Text(text)),
            const SizedBox(width: 14),
            if (on && enabled)
              Icon(Icons.check, size: 15, color: colors.blueDeep),
            if (!enabled && disabledHint != null)
              Text(
                disabledHint,
                style: TextStyle(
                  fontSize: 12,
                  color: colors.ink.withValues(alpha: .7),
                  fontWeight: FontWeight.normal,
                ),
              ),
          ],
        ),
      );
      // 原站联网搜索不可用：disabled + opacity.45 + 右侧「需智谱 Key」
      // + title（Assistant.tsx:1264-1272）。
      final faded = enabled ? content : Opacity(opacity: .45, child: content);
      return tooltip == null ? faded : Tooltip(message: tooltip, child: faded);
    }

    // 原站 width:max-content（min150/max320）：按最长行实测算宽，
    // hint/check 靠 Expanded 右对齐（marginLeft:auto）。
    final scaler = MediaQuery.textScalerOf(context);
    double textW(String s, double size, [FontWeight w = FontWeight.normal]) {
      final painter = TextPainter(
        text: TextSpan(
          text: s,
          style: TextStyle(
            fontSize: size,
            fontWeight: w,
            fontFamilyFallback: const ['NotoSansSC'],
          ),
        ),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      return painter.width;
    }

    double modelW(ModelOption o) =>
        22 +
        (chat.model == o ? 25 : 0) +
        textW(
          displayName(o),
          15,
          chat.model == o ? FontWeight.w700 : FontWeight.normal,
        ) +
        (o.hint == null ? 0 : 14 + textW(o.hint!, 12));
    final widths = <double>[
      for (final o in builtinOptions) modelW(o),
      for (final o in personalOptions) modelW(o),
      22 + 25 + textW('深度思考', 15) + (chat.deepThinking ? 29 : 0),
      22 + 25 + textW('联网搜索', 15) + (chat.webSearch ? 29 : 0),
      22 + 25 + textW('查课本', 15) + (chat.useKb ? 29 : 0),
    ];
    final vw = MediaQuery.sizeOf(context).width;
    final maxW = vw - 32 > 320 ? 320.0 : vw - 32;
    // TextPainter 与 CanvasKit 实际排版有偏差（截图实测低估约 15%，
    // 模型名会被省略号截断），加余量对齐原站 max-content 宽度。
    final menuW = (widths.reduce((a, b) => a > b ? a : b) * 1.18 + 8)
        .clamp(150.0, maxW)
        .toDouble();

    // 原站 Esc 关闭模型菜单（Assistant.tsx:630-634）。
    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          _close();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _close,
              child: const SizedBox.expand(),
            ),
          ),
          CompositedTransformFollower(
            link: _link,
            showWhenUnlinked: false,
            targetAnchor: Alignment.bottomLeft,
            followerAnchor: Alignment.topLeft,
            offset: const Offset(0, 8),
            child: Material(
              color: Colors.transparent,
              child: GlassSurface(
                tier: GlassTier.menu,
                padding: const EdgeInsets.all(6),
                child: SizedBox(
                  width: menuW,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (builtinOptions.isNotEmpty) ...[
                        label('内置'),
                        for (final option in builtinOptions) modelRow(option),
                        divider(),
                      ],
                      label('我的模型'),
                      for (final option in personalOptions) modelRow(option),
                      divider(),
                      label('功能'),
                      featureRow(
                        Icons.auto_awesome_outlined,
                        '深度思考',
                        chat.deepThinking,
                        (v) => chat.deepThinking = v,
                      ),
                      featureRow(
                        Icons.search,
                        '联网搜索',
                        chat.webSearch,
                        (v) => chat.webSearch = v,
                        enabled: avail?.searchAvailable ?? false,
                        disabledHint: '需智谱 Key',
                        tooltip: '联网搜索要用智谱 Key 或内置搜索',
                      ),
                      featureRow(
                        Icons.menu_book_outlined,
                        '查课本',
                        chat.useKb,
                        (v) => chat.useKb = v,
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

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return CompositedTransformTarget(
      link: _link,
      child: GlassSurface(
        tier: GlassTier.g2,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.line, width: 1.5),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: _toggle,
            borderRadius: BorderRadius.circular(20),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 12, 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  Flexible(
                    child: Text(
                      // 胶囊显有效模型名（深度思考切 o3/gemini-2.5-flash）。
                      chat.deepThinking &&
                              chat.model.id == 'openai' &&
                              !RegExp(r'^(o1|o3|o4)(-|$)')
                                  .hasMatch(chat.model.name)
                          ? 'o3'
                          : chat.deepThinking &&
                                chat.model.id == 'gemini' &&
                                !RegExp(r'gemini-(2\.5|3)')
                                    .hasMatch(chat.model.name)
                          ? 'gemini-2.5-flash'
                          : chat.model.name,
                      style: TextStyle(
                        color: colors.ink,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
}
