import 'package:flutter/material.dart';

import '../assistant/assistant_page.dart';
import '../assistant/repository.dart';
import '../dictionary/repository.dart';
import '../kb/repository.dart';
import '../platform/platform_adapter.dart';
import '../theme/tokens.dart';
import '../tools/repository.dart';
import '../tools/tools_home.dart';

enum AppTab {
  assistant('AI助手', Icons.chat_outlined),
  tools('学习工具', Icons.grid_view),
  me('个人中心', Icons.person_outline);

  const AppTab(this.label, this.icon);
  final String label;
  final IconData icon;
}

class AppShell extends StatelessWidget {
  const AppShell({
    super.key,
    required this.tab,
    this.diagnosis = false,
    this.toolsRepository = const UnavailableToolsRepository(),
    this.dictionaryRepository = const UnavailableDictionaryRepository(),
    this.kbRepository = const UnavailableKbRepository(),
    this.assistantRepository = const UnavailableAssistantRepository(),
    this.platform = const PlatformAdapter(),
  });

  final AppTab tab;
  final bool diagnosis;
  final ToolsRepository toolsRepository;
  final DictionaryRepository dictionaryRepository;
  final KbRepository kbRepository;
  final AssistantRepository assistantRepository;
  final PlatformAdapter platform;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _layout);

  Widget _layout(BuildContext context, BoxConstraints constraints) {
    final width = constraints.maxWidth;
    final desktop = width >= Tokens.desktop;
    final navigator = Navigator.of(context);

    void select(int index) {
      final next = AppTab.values[index];
      if (diagnosis) {
        navigator.pop();
      }
      if (next != tab) {
        navigator.pushReplacementNamed('/?tab=${next.name}');
      }
    }

    final rail = desktop
        ? NavigationRail(
            extended: true,
            minExtendedWidth: Tokens.railWidth,
            selectedIndex: tab.index,
            onDestinationSelected: select,
            destinations: [
              for (final item in AppTab.values)
                NavigationRailDestination(
                  icon: Icon(item.icon),
                  label: Text(item.label),
                ),
            ],
          )
        : null;
    final bar = desktop
        ? null
        : NavigationBar(
            selectedIndex: tab.index,
            onDestinationSelected: select,
            destinations: [
              for (final item in AppTab.values)
                NavigationDestination(icon: Icon(item.icon), label: item.label),
            ],
          );
    if (tab == AppTab.assistant) {
      return AssistantPage(
        repository: assistantRepository,
        platform: platform,
        navigationRail: rail,
        bottomNavigationBar: bar,
      );
    }

    return Scaffold(
      appBar: diagnosis ? AppBar(title: const Text('查漏补缺')) : null,
      body: SafeArea(
        child: Row(
          children: [
            if (rail != null) rail,
            Expanded(
              child: tab == AppTab.tools && !diagnosis
                  ? ToolsHome(
                      repository: toolsRepository,
                      platform: platform,
                      dictionaryRepository: dictionaryRepository,
                      kbRepository: kbRepository,
                    )
                  : Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: Tokens.contentWidth(width),
                        ),
                        child: ListView(
                          shrinkWrap: true,
                          padding: const EdgeInsets.all(16),
                          children: [
                            Text(
                              diagnosis ? '查漏补缺占位页' : '${tab.label}占位页',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.headlineSmall,
                            ),
                            if (tab == AppTab.me)
                              ListTile(
                                title: const Text('账号设置'),
                                trailing: const Icon(Icons.chevron_right),
                                onTap: () => navigator.pushNamed('/account'),
                              ),
                            if (diagnosis)
                              const Text('下一批开放', textAlign: TextAlign.center),
                          ],
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: bar,
    );
  }
}
