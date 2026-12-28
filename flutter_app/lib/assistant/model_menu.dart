import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'controller.dart';
import 'models.dart';

class ModelMenu extends StatefulWidget {
  const ModelMenu({super.key, required this.chat, required this.personal});

  final AssistantController chat;
  final AsyncSnapshot<List<ModelOption>> personal;

  @override
  State<ModelMenu> createState() => _ModelMenuState();
}

class _ModelMenuState extends State<ModelMenu> {
  final menu = MenuController();

  AssistantController get chat => widget.chat;

  Widget heading(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelLarge
          ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final personal = widget.personal;
    final colors = Tokens.palette(context);
    final radius = BorderRadius.circular(20);
    final groups = <ModelGroup>[
      builtInModels,
      (label: '我的模型', options: personal.data ?? const []),
    ];
    return MenuAnchor(
      controller: menu,
      crossAxisUnconstrained: false,
      style: MenuStyle(
        alignment: Alignment.bottomCenter,
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Tokens.radius),
          ),
        ),
      ),
      menuChildren: [
        SizedBox(
          width: 284,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final group in groups) ...[
                heading(group.label),
                if (group == builtInModels)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Text('无需填写 Key'),
                  ),
                for (final option in group.options)
                  ListTile(
                    dense: true,
                    title: Text(
                      option.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    selected: chat.model == option,
                    trailing: chat.model == option
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () {
                      setState(() => chat.model = option);
                      menu.close();
                    },
                  ),
                if (group.options.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      personal.hasError
                          ? AssistantFailure.describe(personal.error!)
                          : personal.hasData
                          ? '还没有添加模型'
                          : '正在读取…',
                    ),
                  ),
                const Divider(height: 1),
              ],
              heading('功能'),
              SwitchListTile(
                title: const Text('深度思考'),
                value: chat.deepThinking,
                onChanged: (value) => setState(() => chat.deepThinking = value),
              ),
              SwitchListTile(
                title: const Text('联网搜索'),
                value: chat.webSearch,
                onChanged: (value) => setState(() => chat.webSearch = value),
              ),
            ],
          ),
        ),
      ],
      builder: (context, controller, child) => DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: [Tokens.glassShadow(colors)],
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
            child: Material(
              color: colors.card,
              child: InkWell(
                onTap: controller.isOpen ? controller.close : controller.open,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    border: Border.all(color: colors.line, width: 1.5),
                  ),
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
        ),
      ),
    );
  }
}
