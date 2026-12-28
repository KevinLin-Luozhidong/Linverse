import 'dart:typed_data';

/// 后续通过条件导入隔离 Web 专属实现，业务组件仅依赖此接口。
abstract interface class PlatformAdapter {
  const factory PlatformAdapter() = PlaceholderAdapter;

  Future<({String name, Uint8List bytes})?> pickFile();
  Future<void> copyText(String text);
  Future<void> shareText(String text);
}

class PlaceholderAdapter implements PlatformAdapter {
  const PlaceholderAdapter();

  @override
  Future<({String name, Uint8List bytes})?> pickFile() async =>
      throw UnsupportedError('文件选择尚未接入');

  @override
  Future<void> copyText(String text) async => throw UnsupportedError('剪贴板尚未接入');

  @override
  Future<void> shareText(String text) async => throw UnsupportedError('分享尚未接入');
}
