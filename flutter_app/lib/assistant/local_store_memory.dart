import 'local_store.dart';

// 原生端待接持久化存储，暂内存实现（收藏关应用即丢，登记 P1）。
LocalStore createStore() => InMemoryLocalStore();
