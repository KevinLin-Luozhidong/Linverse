import 'package:flutter/material.dart';

import '../dictionary/dictionary_page.dart';
import '../dictionary/repository.dart';
import '../kb/kb_page.dart';
import '../kb/repository.dart';
import '../platform/platform_adapter.dart';
import '../theme/tokens.dart';
import 'book_page.dart';
import 'repository.dart';

class ToolsHome extends StatefulWidget {
  const ToolsHome({
    super.key,
    required this.repository,
    required this.platform,
    this.dictionaryRepository = const UnavailableDictionaryRepository(),
    this.kbRepository = const UnavailableKbRepository(),
  });
  final ToolsRepository repository;
  final DictionaryRepository dictionaryRepository;
  final KbRepository kbRepository;
  final PlatformAdapter platform;

  @override
  State<ToolsHome> createState() => _ToolsHomeState();
}

class _ToolsHomeState extends State<ToolsHome> {
  final recentTitles = <String>[];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final navigator = Navigator.of(context);
    void open(String title, Book? book) {
      if (title == '查漏补缺') {
        navigator.pushNamed('/?tab=diagnosis');
        return;
      }
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => title == '词典'
              ? DictionaryPage(repository: widget.dictionaryRepository)
              : title == '知识库'
              ? KbPage(
                  repository: widget.kbRepository,
                  recentTitles: recentTitles,
                )
              : BookPage(
                  book: book!,
                  repository: widget.repository,
                  platform: widget.platform,
                ),
        ),
      );
    }

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: Tokens.desktopMax),
        child: LayoutBuilder(
          builder: (context, bounds) {
            final columns = bounds.maxWidth >= 900
                ? 3
                : bounds.maxWidth >= 600
                ? 2
                : 1;
            return ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text('我的学习工具', style: theme.textTheme.headlineSmall),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (final (title, icon, book) in [
                      (
                        Book.mistakes.title,
                        Icons.fact_check_outlined,
                        Book.mistakes,
                      ),
                      (Book.notes.title, Icons.edit_note, Book.notes),
                      ('词典', Icons.translate, null),
                      ('知识库', Icons.local_library_outlined, null),
                      ('查漏补缺', Icons.track_changes, null),
                    ])
                      SizedBox(
                        width:
                            (bounds.maxWidth - 40 - 12 * (columns - 1)) /
                            columns,
                        child: Card(
                          margin: EdgeInsets.zero,
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            contentPadding: const EdgeInsets.all(16),
                            leading: CircleAvatar(child: Icon(icon)),
                            title: Text(title),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => open(title, book),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
