import 'package:flutter/material.dart';

import '../auth/repository.dart' show AuthRepository;
import '../theme/tokens.dart';
import 'preferences.dart';
import 'repository.dart';

class ProfilePage extends StatefulWidget {
  const ProfilePage({
    super.key,
    required this.repository,
    required this.desktop,
    this.preferences,
    this.authRepository,
  });

  final ProfileRepository repository;
  final AuthRepository? authRepository;
  final bool desktop;
  final ProfilePreferences? preferences;

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  Future<Profile?>? request;

  Future<Profile?> _load() async {
    final auth = widget.authRepository;
    final repository = widget.repository;
    if (auth != null && await auth.currentAccount() == null) return null;
    return repository.load();
  }

  Future<void> _openAccount() async {
    await Navigator.pushNamed<void>(context, '/account');
    if (mounted) _refresh();
  }

  void _refresh() {
    setState(() => request = null);
  }

  @override
  void didUpdateWidget(ProfilePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository ||
        oldWidget.authRepository != widget.authRepository) {
      request = null;
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.all(16),
    child: Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: Tokens.contentWidth(MediaQuery.sizeOf(context).width),
        ),
        child: FutureBuilder(
          future: request ??= _load(),
          builder: (context, snapshot) {
            final done = snapshot.connectionState == ConnectionState.done;
            final profile = done ? snapshot.data : null;
            final summary = [
              Card(
                child: ListTile(
                  leading: const CircleAvatar(
                    child: Icon(Icons.person_outline),
                  ),
                  title: Text(profile?.nickname ?? '个人资料'),
                  subtitle: profile != null
                      ? Text('@${profile.username}\n${profile.email}')
                      : !done
                      ? const LinearProgressIndicator()
                      : !snapshot.hasError
                      ? const Text('请登录后查看个人资料')
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              snapshot.error is ProfileUnavailable
                                  ? '个人中心服务尚未接入'
                                  : '个人资料加载失败',
                            ),
                            TextButton.icon(
                              onPressed: _refresh,
                              icon: const Icon(Icons.refresh),
                              label: const Text('重试'),
                            ),
                          ],
                        ),
                ),
              ),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.shield_outlined),
                  title: const Text('账号设置'),
                  subtitle: const Text('账号安全'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _openAccount,
                ),
              ),
            ];
            final learning = [
              _Section('学习报告', [
                if (profile == null)
                  Text(done ? '报告暂不可用' : '正在加载报告…')
                else
                  _Report(profile.report),
              ]),
              _Section('会话收藏', [
                if (profile == null)
                  Text(done ? '收藏暂不可用' : '正在加载收藏…')
                else if (profile.favorites.isEmpty)
                  const Text('暂无收藏会话')
                else
                  for (final item in profile.favorites)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.bookmark_outline),
                      title: Text(item.title),
                      subtitle: Text(
                        item.message.question,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
              ]),
            ];
            final settings = _Settings(widget.preferences);
            if (!widget.desktop) {
              return Column(children: [...summary, ...learning, settings]);
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: Column(children: [...summary, settings])),
                const SizedBox(width: 16),
                Expanded(child: Column(children: learning)),
              ],
            );
          },
        ),
      ),
    ),
  );
}

class _Section extends StatelessWidget {
  const _Section(this.title, this.children);
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    ),
  );
}

class _Report extends StatelessWidget {
  const _Report(this.report);
  final LearningReport report;

  @override
  Widget build(BuildContext context) {
    final accuracy = report.accuracyPercent;
    final topics = report.weakTopics;
    final trend = report.dailyQuestions;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 24,
          children: [
            Text('本周题量 ${report.weeklyQuestions} 题'),
            Text('正确率 ${accuracy == null ? '—' : '$accuracy%'}'),
          ],
        ),
        const Divider(height: 24),
        Text('薄弱点：${topics.isEmpty ? '暂无数据' : topics.join('、')}'),
        const SizedBox(height: 8),
        Text('每日题量趋势：${trend.isEmpty ? '暂无数据' : trend.join(' → ')}'),
      ],
    );
  }
}

class _Settings extends StatelessWidget {
  const _Settings(this.preferences);
  final ProfilePreferences? preferences;

  @override
  Widget build(BuildContext context) {
    final prefs = preferences;
    if (prefs == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, child) => _Section('设置', [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('深色模式'),
          value: Theme.of(context).brightness == Brightness.dark,
          onChanged: prefs.setDark,
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('字号'),
          trailing: DropdownButton<FontSize>(
            value: prefs.size,
            items: [
              for (final size in FontSize.values)
                DropdownMenuItem(value: size, child: Text(size.label)),
            ],
            onChanged: (size) {
              if (size != null) prefs.setSize(size);
            },
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('学习通知'),
          subtitle: const Text('仅本次运行有效，不发送推送'),
          value: prefs.notifications,
          onChanged: prefs.setNotifications,
        ),
      ]),
    );
  }
}
