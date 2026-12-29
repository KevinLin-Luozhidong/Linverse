import 'recent_store.dart';

/// 原生端内存实现：进程内静态保留（切页/重进不丢），
/// App 重启不保留，登记 P1。
class _MemoryStore implements KbRecentStore {
  static List<String> _titles = const [];

  @override
  Future<List<String>> load() async => List.of(_titles);

  @override
  Future<void> save(List<String> titles) async {
    _titles = List.of(titles);
  }
}

KbRecentStore createStore() => _MemoryStore();
