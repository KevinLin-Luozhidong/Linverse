import 'image_attachment.dart';
import 'platform_native.dart' if (dart.library.js_interop) 'platform_web.dart';

abstract interface class PlatformAdapter {
  const factory PlatformAdapter() = DefaultAdapter;

  Future<PickedFile?> pickFile();
  Future<void> copyText(String text);
  Future<void> shareText(String text);
}

class PlaceholderAdapter implements PlatformAdapter {
  const PlaceholderAdapter();

  @override
  Future<PickedFile?> pickFile() async => throw UnsupportedError('文件选择尚未接入');

  @override
  Future<void> copyText(String text) async => throw UnsupportedError('剪贴板尚未接入');

  @override
  Future<void> shareText(String text) async => throw UnsupportedError('分享尚未接入');
}
