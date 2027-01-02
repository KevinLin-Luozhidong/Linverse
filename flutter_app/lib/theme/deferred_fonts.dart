import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class DeferredFonts {
  DeferredFonts({AssetBundle? bundle}) : _bundle = bundle ?? rootBundle;

  final AssetBundle _bundle;
  Future<void>? _loading;

  Future<void> load() => _loading ??= Future.wait([
    _loadFamily('NotoSansSCFull', 'NotoSansSC'),
    _loadFamily('NotoSansIPA', 'NotoSansIPA'),
    _loadFamily('LinverseSymbols', 'LinverseSymbols'),
  ]);

  Future<void> _loadFamily(String family, String filePrefix) async {
    try {
      final faces = await Future.wait([
        for (final weight in const ['Regular', 'Bold'])
          _bundle.load('assets/fonts/$filePrefix-$weight.woff2'),
      ]);
      final loader = FontLoader(family);
      for (final face in faces) {
        loader.addFont(Future.value(face));
      }
      await loader.load();
    } catch (error) {
      debugPrint('字体 $family 加载失败: $error');
    }
  }
}
