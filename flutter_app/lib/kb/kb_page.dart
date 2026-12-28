import 'package:flutter/material.dart';

import '../pdf/pdf_page.dart';
import '../theme/tokens.dart';
import 'repository.dart';

class KbPage extends StatefulWidget {
  const KbPage({
    super.key,
    required this.repository,
    required this.recentTitles,
  });

  final KbRepository repository;
  final List<String> recentTitles;

  @override
  State<KbPage> createState() => _KbPageState();
}

class _KbPageState extends State<KbPage> {
  late Future<List<KbBook>> loading = Future.sync(widget.repository.books);
  String? subject;
  final search = TextEditingController();

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  void _open(KbBook book) {
    final recent = widget.recentTitles;
    setState(() {
      recent.remove(book.title);
      recent.insert(0, book.title);
      if (recent.length > 6) recent.removeLast();
    });
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PdfPage(title: book.title, book: book.pdf),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('知识库')),
    body: SafeArea(
      child: FutureBuilder<List<KbBook>>(
        future: loading,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    snapshot.error is KbUnavailable ? '知识库服务尚未接入' : '知识库加载失败',
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      loading = Future.sync(widget.repository.books);
                    }),
                    child: const Text('重试'),
                  ),
                ],
              ),
            );
          }
          final books = snapshot.requireData;
          if (books.isEmpty) return const Center(child: Text('还没有入库的书'));
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Tokens.desktopMax),
              child: LayoutBuilder(
                builder: (_, bounds) =>
                    _shelf(books, bounds.maxWidth >= Tokens.desktop),
              ),
            ),
          );
        },
      ),
    ),
  );

  Widget _shelf(List<KbBook> books, bool desktop) {
    final query = search.text.trim().toLowerCase();
    final theme = Theme.of(context);
    final subjects = books.map((book) => book.subject).toSet();
    final groups = <String, List<KbBook>>{};
    final byTitle = {for (final book in books) book.title: book};
    for (final book in books) {
      if (subject != null && book.subject != subject) continue;
      final text = '${book.title} ${book.subject} ${book.volume}';
      if (!text.toLowerCase().contains(query)) continue;
      (groups[book.subject] ??= []).add(book);
    }
    final recent = [
      for (final title in widget.recentTitles)
        if (byTitle[title] case final book?) book,
    ];
    final history = Card(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text('最近阅读', style: theme.textTheme.titleMedium),
          ),
          if (recent.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Text('还没有阅读记录'),
            ),
          for (final book in recent)
            ListTile(
              title: Text(book.title),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _open(book),
            ),
        ],
      ),
    );
    const padding = EdgeInsets.all(16);
    final shelf = ListView(
      padding: padding,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        TextField(
          controller: search,
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search),
            hintText: '搜索书名、科目或册别',
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final item in <String?>[null, ...subjects])
              ChoiceChip(
                label: Text(item ?? '全部'),
                selected: subject == item,
                onSelected: (_) => setState(() => subject = item),
              ),
          ],
        ),
        if (!desktop && subject == null && query.isEmpty) ...[
          const SizedBox(height: 16),
          history,
        ],
        if (groups.isEmpty)
          const Padding(
            padding: padding,
            child: Center(child: Text('没有符合条件的书')),
          ),
        for (final group in groups.entries) ...[
          Padding(
            padding: const EdgeInsets.only(top: 20, bottom: 10),
            child: Text(
              '${group.key} · ${group.value.length} 本',
              style: theme.textTheme.titleMedium,
            ),
          ),
          LayoutBuilder(
            builder: (_, bounds) => Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final book in group.value)
                  SizedBox(
                    width: desktop
                        ? (bounds.maxWidth - 12) / 2
                        : bounds.maxWidth,
                    child: Card(
                      margin: EdgeInsets.zero,
                      clipBehavior: Clip.antiAlias,
                      child: ListTile(
                        leading: const CircleAvatar(
                          child: Icon(Icons.menu_book_outlined),
                        ),
                        title: Text(book.title),
                        subtitle: Text('${book.volume} · ${book.pages} 页'),
                        onTap: () => _open(book),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
    if (!desktop) return shelf;
    return Row(
      children: [
        Expanded(child: shelf),
        SizedBox(
          width: 300,
          child: ListView(
            primary: false,
            padding: padding,
            children: [history],
          ),
        ),
      ],
    );
  }
}
