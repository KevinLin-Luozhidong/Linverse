import 'repository.dart';

// 原生端待接安全存储，暂不将凭证明文落盘。
ProfileSessionStore createStore() => InMemoryProfileSessionStore();
