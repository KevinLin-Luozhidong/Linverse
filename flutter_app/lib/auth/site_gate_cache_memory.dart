import 'repository.dart';

// 原生端待接持久存储，暂只记内存（冷启动重新查后端状态）。
SiteGateCache createSiteGateCache() => InMemorySiteGateCache();
