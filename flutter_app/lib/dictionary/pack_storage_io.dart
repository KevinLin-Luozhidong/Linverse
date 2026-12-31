import 'dart:io';
import 'dart:typed_data';

import '../platform/local_storage_file.dart';

File _file() => File('${resolveLocalStorageDirectory().path}/ecdict.v2.json');

Future<Uint8List?> readPack() async {
  final file = _file();
  if (!await file.exists()) return null;
  return file.readAsBytes();
}

Future<void> writePack(Uint8List bytes) async {
  final file = _file();
  final temp = File(
    '${file.path}.$pid.${DateTime.now().microsecondsSinceEpoch}',
  );
  try {
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(file.path);
  } finally {
    if (await temp.exists()) await temp.delete();
  }
}
