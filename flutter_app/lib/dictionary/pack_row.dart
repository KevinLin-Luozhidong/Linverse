import 'package:flutter/material.dart';

import 'repository.dart';

class PackRow extends StatefulWidget {
  const PackRow({super.key, required this.repository});
  final DictionaryRepository repository;

  @override
  State<PackRow> createState() => _PackRowState();
}

class _PackRowState extends State<PackRow> {
  late Stream<OfflinePack> _stream = widget.repository.watchPack();
  bool _busy = false;
  bool _failed = false;

  Future<void> _run(bool recover) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      if (recover) {
        await widget.repository.recoverPack();
      } else {
        await widget.repository.downloadPack();
      }
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<OfflinePack>(
    stream: _stream,
    builder: (context, snapshot) {
      final pack = snapshot.data;
      final status = switch (pack) {
        NotDownloaded() => '未下载',
        Downloading(:final progress) => '下载中 ${(progress * 100).round()}%',
        Installed(:final version) => '已下载 · $version',
        Corrupted() => '已损坏',
        null when snapshot.error is DictionaryUnavailable => '尚未接入',
        null
            when snapshot.hasError ||
                snapshot.connectionState == ConnectionState.done =>
          '状态读取失败',
        null => '读取中…',
      };
      return Card(
        child: ListTile(
          title: const Text('离线包'),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(status),
              if (pack is Downloading)
                LinearProgressIndicator(value: pack.progress),
              if (_failed) const Text('操作失败，请重试'),
            ],
          ),
          trailing: pack is NotDownloaded || pack is Corrupted
              ? TextButton(
                  onPressed: _busy ? null : () => _run(pack is Corrupted),
                  child: Text(pack is Corrupted ? '恢复' : '下载'),
                )
              : snapshot.hasError
              ? IconButton(
                  icon: const Icon(Icons.refresh),
                  tooltip: '刷新离线包',
                  onPressed: () =>
                      setState(() => _stream = widget.repository.watchPack()),
                )
              : null,
        ),
      );
    },
  );
}
