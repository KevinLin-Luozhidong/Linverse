import 'package:flutter/material.dart';

import '../assistant/assistant_page.dart';
import '../assistant/models.dart';
import '../assistant/repository.dart';
import '../auth/repository.dart' show AuthRepository;
import '../briefing/repository.dart';
import '../platform/platform_adapter.dart';
import '../profile/preferences.dart';
import '../profile/profile_page.dart';
import '../profile/repository.dart';
import '../tools/repository.dart';
import '../theme/glass.dart';
import '../theme/tokens.dart';
import '../tools/tools_home.dart';

enum AppTab {
  assistant('AI助手', Icons.chat_bubble_outline, Icons.chat_bubble),
  tools('学习工具', Icons.grid_view_outlined, Icons.grid_view),
  me('个人中心', Icons.person_outline, Icons.person);

  const AppTab(this.label, this.icon, this.selectedIcon);
  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

class AppShell extends StatelessWidget {
  const AppShell({
    super.key,
    required this.tab,
    this.model,
    this.preferences,
    this.authRepository,
    this.profileRepository = const UnavailableProfileRepository(),
    this.explanationTopic,
    this.initialItem,
    required this.recentTitles,
    this.assistantRepository = const UnavailableAssistantRepository(),
    this.toolsRepository = const UnavailableToolsRepository(),
    this.briefingRepository = const UnavailableBriefingRepository(),
    this.platform = const PlatformAdapter(),
  });

  final AppTab tab;
  final ProfilePreferences? preferences;
  final AuthRepository? authRepository;
  final ProfileRepository profileRepository;
  final ValueNotifier<ModelOption>? model;
  final String? explanationTopic;
  final LibraryItem? initialItem;
  final List<String> recentTitles;
  final AssistantRepository assistantRepository;
  final ToolsRepository toolsRepository;
  final BriefingRepository briefingRepository;
  final PlatformAdapter platform;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _layout);

  Widget _layout(BuildContext context, BoxConstraints constraints) {
    final width = constraints.maxWidth;
    final desktop = width >= Tokens.desktop;
    final navigator = Navigator.of(context);

    void select(int index) {
      final next = AppTab.values[index];
      if (next != tab) {
        navigator.pushReplacementNamed('/?tab=${next.name}');
      }
    }

    final rail = desktop
        ? GlassBar(
            child: NavigationRail(
              backgroundColor: Colors.transparent,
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
            ),
          )
        : null;
    final bar = desktop
        ? null
        : GlassBar(
            topBorder: true,
            child: NavigationBar(
              selectedIndex: tab.index,
              onDestinationSelected: select,
              destinations: [
                for (final item in AppTab.values)
                  NavigationDestination(
                    icon: Icon(item.icon),
                    selectedIcon: Icon(item.selectedIcon),
                    label: item.label,
                  ),
              ],
            ),
          );
    if (tab == AppTab.assistant) {
      return AssistantPage(
        // 错题条生产接线（原站 getStats/listMistakes）：未掌握数走统计，
        // 点条取最多 5 道未掌握拼原站出题问题。
        unmasteredLoader: profileRepository is ProfileStatsRepository
            ? () async {
                final stats =
                    await (profileRepository as ProfileStatsRepository)
                        .loadStats();
                final n = stats.mistakeCount - stats.masteredMistakeCount;
                return n < 0 ? 0 : n;
              }
            : null,
        quizLoader: () async {
          final all = await toolsRepository.mistakes();
          final un = all.where((m) => !m.mastered).take(5).toList();
          if (un.isEmpty) return null;
          final lines = [
            for (var i = 0; i < un.length; i++)
              '${i + 1}. 【${un[i].subject}】${un[i].question.trim().isEmpty ? '图片题，见错题本' : un[i].question.trim().substring(0, un[i].question.trim().length > 60 ? 60 : un[i].question.trim().length)}',
          ];
          return '请根据下面这几道我还没掌握的错题出题考我，一次出一道，等我答完再讲对错：\n${lines.join('\n')}';
        },
        model: model,
        initialItem: initialItem,
        explanationTopic: explanationTopic,
        repository: assistantRepository,
        briefingRepository: briefingRepository,
        platform: platform,
        navigationRail: initialItem is AssistantFavorite ? null : rail,
        bottomNavigationBar: initialItem is AssistantFavorite ? null : bar,
      );
    }

    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            if (rail != null) rail,
            Expanded(
              child: tab == AppTab.tools
                  ? ToolsHome(
                      recentTitles: recentTitles,
                      statsLoader: profileRepository is ProfileStatsRepository
                          ? () async {
                              final stats =
                                  await (profileRepository
                                          as ProfileStatsRepository)
                                      .loadStats();
                              return (
                                mistakeCount: stats.mistakeCount,
                                noteCount: stats.noteCount,
                                wordCount: stats.wordCount,
                              );
                            }
                          : null,
                    )
                  : ProfilePage(
                      authRepository: authRepository,
                      repository: profileRepository,
                      preferences: preferences,
                      desktop: desktop,
                    ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: bar,
    );
  }
}

/// 原站 .tabbar 固定覆盖底栏：子页（工具工作区/设置/报告）内容全高滚动，
/// 底栏盖在最下层（FAB/每日一句已按 tab-h 偏移，不再加 Scaffold bottom）。
class TabOverlay extends StatelessWidget {
  const TabOverlay({super.key, required this.tab, required this.child});
  final AppTab tab;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (width >= Tokens.desktop) return child;
    final navigator = Navigator.of(context);
    return Stack(
      children: [
        Positioned.fill(child: child),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: GlassBar(
            topBorder: true,
            child: NavigationBar(
              selectedIndex: tab.index,
              onDestinationSelected: (i) {
                final next = AppTab.values[i];
                if (next != tab) {
                  navigator.pushNamedAndRemoveUntil(
                    '/?tab=${next.name}',
                    (r) => false,
                  );
                }
              },
              destinations: [
                for (final item in AppTab.values)
                  NavigationDestination(
                    icon: Icon(item.icon),
                    selectedIcon: Icon(item.selectedIcon),
                    label: item.label,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
