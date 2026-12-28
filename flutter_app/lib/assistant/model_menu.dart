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
      builder: (context, controller, child) => FilledButton.tonal(
        onPressed: controller.isOpen ? controller.close : controller.open,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            const Icon(Icons.auto_awesome_rounded, size: 18),
            Flexible(
              child: Text(
                chat.model.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (chat.deepThinking)
              const Icon(
                Icons.psychology_outlined,
                size: 18,
                semanticLabel: '深度思考已选',
              ),
            if (chat.webSearch)
              const Icon(Icons.public, size: 18, semanticLabel: '联网搜索已选'),
            const Icon(Icons.expand_more, size: 18),
          ],
        ),
      ),
    );
  }
}
