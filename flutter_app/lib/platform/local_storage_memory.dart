import 'local_storage.dart';

// 原生端待接持久化存储，暂内存实现（进程内共享一份，关应用即丢，登记 P1）。
final _shared = InMemoryLocalStorage();

LocalStorage createStore() => _shared;
