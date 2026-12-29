import 'local_storage.dart';
import 'local_storage_file.dart';

// 原生端文件持久化（文件名保留 _memory 是条件导入接线：
// local_storage.dart 默认分支指这里，Web 分支指 local_storage_web.dart；
// dart:io 只经 local_storage_file.dart 进入原生构建，Web 不引入）。
LocalStorage createStore() => sharedFileLocalStorage();
