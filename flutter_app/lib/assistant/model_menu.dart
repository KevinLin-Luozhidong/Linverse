import 'package:flutter/material.dart';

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
/// 查课本默认开。个人模型右侧小字原站是供应商名，Flutter 数据暂只有
/// 供应商名本身，省略不重复（P1 登记）。
class ModelMenu extends StatefulWidget {
  const ModelMenu({super.key, required this.chat, required this.personal});

  final AssistantController chat;
  final AsyncSnapshot<List<ModelOption>> personal;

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
    Widget modelRow(ModelOption option, String? hint) {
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
            Text(option.name, maxLines: 1),
            if (hint != null) ...[
              const SizedBox(width: 14),
              Text(
                hint,
                style: TextStyle(
                  fontSize: 12,
                  color: colors.ink.withValues(alpha: .55),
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
      ValueChanged<bool> set,
    ) => row(
      on: on,
      onTap: () {
        set(!on);
        _refresh();
      },
      child: Row(
        spacing: 10,
        children: [
          Icon(icon, size: 15, color: on ? colors.blueDeep : colors.ink),
          Text(text),
          const SizedBox(width: 14),
          if (on) Icon(Icons.check, size: 15, color: colors.blueDeep),
        ],
      ),
    );

    return Stack(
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
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 150, maxWidth: 320),
                child: IntrinsicWidth(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      label('内置'),
                      for (final option in builtInModels.options)
                        modelRow(
                          option,
                          option.id == 'gpt' ? '不用填 Key · 默认' : '不用填 Key',
                        ),
                      divider(),
                      label('我的模型'),
                      if ((personal.data ?? const []).isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
                          child: Text(
                            personal.hasError
                                ? AssistantFailure.describe(personal.error!)
                                : personal.hasData
                                ? '还没有添加模型'
                                : '正在读取…',
                            style: TextStyle(fontSize: 15, color: colors.ink),
                          ),
                        )
                      else
                        for (final option in personal.data!)
                          modelRow(option, null),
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
        ),
      ],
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
                      chat.model.name,
                      style: TextStyle(
                        color: colors.ink,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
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
