import 'dart:typed_data';

const bool canSaveDownload = false;

/// 原生端暂无文件保存通道（无 path_provider/分享插件），如实报不可用，
/// 页面走原站失败文案，不假装已下载。登记 P1。
Future<bool> saveDownloadedFile(String filename, Uint8List bytes) async =>
    false;
