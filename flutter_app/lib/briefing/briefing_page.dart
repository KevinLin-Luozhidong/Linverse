import 'package:flutter/material.dart';

import '../platform/platform_adapter.dart';
import 'repository.dart';
import 'shantou_view.dart';

class BriefingRequests {
  BriefingRequests(this._repository);

  final BriefingRepository _repository;
  late final news = Future.sync(_repository.latestBriefing);
  late final board = Future.sync(_repository.latestShantouBoard);
}

typedef BriefingEntry = ({BriefingRequests requests, bool boardFirst});

class BriefingPage extends StatefulWidget {
  const BriefingPage({
    super.key,
    this.repository = const UnavailableBriefingRepository(),
    this.initial,
    this.platform = const PlatformAdapter(),
  }) : strip = false;

  const BriefingPage.strip({super.key, required this.repository})
    : initial = null,
      strip = true,
      platform = const PlatformAdapter();

  final BriefingRepository repository;
  final BriefingEntry? initial;
  final PlatformAdapter platform;
  final bool strip;

  @override
  State<BriefingPage> createState() => _BriefingPageState();
}

class _BriefingPageState extends State<BriefingPage> {
  late BriefingRequests requests =
      widget.initial?.requests ?? BriefingRequests(widget.repository);
  late bool? showBoard = widget.initial?.boardFirst;

  @override
  void didUpdateWidget(BriefingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.repository != oldWidget.repository ||
        widget.initial != oldWidget.initial) {
      requests =
          widget.initial?.requests ?? BriefingRequests(widget.repository);
      showBoard = widget.initial?.boardFirst;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    key: ObjectKey(requests),
    future: requests.news,
    builder: (context, news) => FutureBuilder(
      future: requests.board,
      builder: (context, board) {
        final issue = news.data;
        final city = board.data;
        if (widget.strip) {
          if (issue == null && city == null) return const SizedBox.shrink();
          return _banner(issue, city);
        }
        final selected = city != null && (issue == null || showBoard == true);
        return Scaffold(
          appBar: AppBar(
            title: issue != null && city != null
                ? SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: false, label: Text('早报')),
                      ButtonSegment(value: true, label: Text('汕头看板')),
                    ],
                    selected: {selected},
                    onSelectionChanged: (value) =>
                        setState(() => showBoard = value.single),
                  )
                : Text(selected ? '汕头看板' : '每日早报'),
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 920),
                child: selected
                    ? ShantouView(city)
                    : issue != null
                    ? _News(issue, widget.platform)
                    : news.connectionState != ConnectionState.done ||
                          board.connectionState != ConnectionState.done
                    ? const CircularProgressIndicator()
                    : _empty(news.error ?? board.error),
              ),
            ),
          ),
        );
      },
    ),
  );

  Widget _empty(Object? error) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(switch (error) {
        BriefingUnavailable() => '早报和看板服务尚未接入',
        null => '暂无早报或汕头看板',
        _ => '早报或看板加载失败',
      }),
      TextButton(
        onPressed: () =>
            setState(() => requests = BriefingRequests(widget.repository)),
        child: const Text('重试'),
      ),
    ],
  );

  Widget _banner(DailyBriefing? issue, ShantouBoard? city) {
    final date = issue?.date ?? city!.date;
    final parts = date.split('-');
    final day = parts.length == 3
        ? '${int.tryParse(parts[1]) ?? parts[1]}月${int.tryParse(parts[2]) ?? parts[2]}日'
        : date;
    final hero = city?.hero;
    final preview = issue != null
        ? issue.sections
                  .expand((section) => section.items)
                  .firstOrNull
                  ?.title ??
              ''
        : hero == null
        ? ''
        : '${hero.condition} ${hero.tempC}°C';
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.secondaryContainer,
      child: InkWell(
        onTap: () => Navigator.pushNamed(
          context,
          '/briefing',
          arguments: (requests: requests, boardFirst: issue == null),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            spacing: 8,
            children: [
              Icon(
                issue != null ? Icons.local_fire_department : Icons.bar_chart,
                size: 18,
              ),
              Text('${issue != null ? '每日早报' : '汕头看板'} · $day'),
              Expanded(
                child: Text(
                  preview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Icon(Icons.chevron_right, size: 18),
            ],
          ),
        ),
      ),
    );
  }
}

class _News extends StatefulWidget {
  const _News(this.issue, this.platform);
  final DailyBriefing issue;
  final PlatformAdapter platform;

  @override
  State<_News> createState() => _NewsState();
}

class _NewsState extends State<_News> {
  BriefingSection? filter;
  final expanded = <(BriefingSection, int)>{};

  @override
  Widget build(BuildContext context) {
    final issue = widget.issue;
    final total = issue.sections.fold(
      0,
      (count, section) => count + section.items.length,
    );
    final first = issue.sections
        .where((section) => section.items.isNotEmpty)
        .firstOrNull;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                issue.title,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ),
            Text('共 $total 条'),
          ],
        ),
        Text(issue.date),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: 8,
            children: [
              for (final section in [null, ...issue.sections])
                ChoiceChip(
                  label: Text(section?.name ?? '全部'),
                  selected: section == filter,
                  onSelected: (_) => setState(() => filter = section),
                ),
            ],
          ),
        ),
        if (total == 0 || filter?.items.isEmpty == true) const Text('暂无早报条目'),
        for (final section in issue.sections)
          if (filter == null || filter == section)
            for (final (index, item) in section.items.indexed)
              _article(
                section,
                index,
                item,
                filter == null && section == first && index == 0,
              ),
        const Text('早报每天早上自动生成，内容来自公开新闻来源，点来源可看原文'),
      ],
    );
  }

  Widget _article(
    BriefingSection section,
    int index,
    BriefingItem item,
    bool featured,
  ) {
    final key = (section, index);
    final open = expanded.contains(key);
    final uri = Uri.tryParse(item.sourceUrl ?? '');
    final theme = Theme.of(context);
    return Card(
      shape: featured
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: Colors.amber),
            )
          : null,
      child: InkWell(
        onTap: () => setState(() {
          if (!expanded.remove(key)) expanded.add(key);
        }),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [
              Text(
                featured ? '今日头条 · ${section.name}' : section.name,
                style: theme.textTheme.labelLarge,
              ),
              Text(item.title, style: theme.textTheme.titleLarge),
              Text(
                item.body,
                maxLines: open ? null : 3,
                overflow: open ? TextOverflow.visible : TextOverflow.ellipsis,
              ),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('来源：${item.sourceName}'),
                  if (uri != null &&
                      (uri.scheme == 'https' || uri.scheme == 'http') &&
                      uri.host.isNotEmpty)
                    TextButton(
                      onPressed: () async {
                        try {
                          await widget.platform.openExternal(uri);
                        } catch (_) {
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('无法打开原文')),
                            );
                          }
                        }
                      },
                      child: const Text('原文 ↗'),
                    ),
                  Text(open ? '收起' : '点开看全文'),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
