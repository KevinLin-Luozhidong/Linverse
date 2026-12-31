import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

const _path = '/ecdict.v2.json';

Future<web.Cache> _cache() =>
    web.window.caches.open('linverse-dictionary').toDart;

Future<Uint8List?> readPack() async {
  final cache = await _cache();
  final response = await cache.match(_path.toJS).toDart;
  if (response == null) return null;
  return (await response.arrayBuffer().toDart).toDart.asUint8List();
}

Future<void> writePack(Uint8List bytes) async {
  final cache = await _cache();
  await cache.put(_path.toJS, web.Response(bytes.toJS)).toDart;
}
