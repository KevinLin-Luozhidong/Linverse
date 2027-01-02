import 'dart:typed_data';

typedef PickedFile = ({String name, Uint8List bytes});

class ImageProblem implements Exception {
  const ImageProblem(this.message);
  final String message;
}

class ImageAttachment {
  const ImageAttachment._(this.name, this.bytes, this.mimeType, this.preview);

  final String name;
  final Uint8List bytes;
  final String mimeType;
  final Uint8List? preview;

  static const maxBytes = 5 * 1024 * 1024;
  static const maxSide = 8192;
  static const maxPixels = 16000000;
  static const _invalid = ImageProblem('这张图打不开，请换一张。');

  static const acceptedMimeTypes = {
    'image/jpeg',
    'image/png',
    'image/gif',
    'image/webp',
    'image/heic',
    'image/heif',
  };

  static const acceptedExtensions = {
    '.jpg',
    '.jpeg',
    '.png',
    '.gif',
    '.webp',
    '.heic',
    '.heif',
  };

  static String? _extension(String name) {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? null : name.substring(dot).toLowerCase();
  }

  static bool acceptsSelection(String name, {String? mimeType}) {
    final mime = mimeType?.trim().toLowerCase() ?? '';
    if (mime.isNotEmpty) return acceptedMimeTypes.contains(mime);
    return acceptedExtensions.contains(_extension(name));
  }

  static String get acceptAttribute =>
      '${acceptedMimeTypes.join(',')},${acceptedExtensions.join(',')}';

  static void checkDimensions(int width, int height) {
    if (width <= 0 || height <= 0) throw _invalid;
    if (width > maxSide || height > maxSide || width * height > maxPixels) {
      throw const ImageProblem('这张图太长或像素太多了，请缩小图片或截图后再选。');
    }
  }

  static void _checkHeader(String type, ByteData data) {
    int little16(int offset) => data.getUint16(offset, Endian.little);
    int little24(int offset) =>
        little16(offset) + (data.getUint8(offset + 2) << 16);
    try {
      switch (type) {
        case 'image/png':
          if (data.getUint32(8) != 13 || data.getUint32(12) != 0x49484452) {
            throw _invalid;
          }
          return checkDimensions(data.getUint32(16), data.getUint32(20));
        case 'image/gif':
          return checkDimensions(little16(6), little16(8));
        case 'image/webp':
          final chunk = String.fromCharCodes(
            Uint8List.sublistView(data, 12, 16),
          );
          switch (chunk) {
            case 'VP8X':
              return checkDimensions(little24(24) + 1, little24(27) + 1);
            case 'VP8L':
              if (data.getUint8(20) != 0x2f) throw _invalid;
              final packed = data.getUint32(21, Endian.little);
              return checkDimensions(
                (packed & 0x3fff) + 1,
                ((packed >> 14) & 0x3fff) + 1,
              );
            case 'VP8 ':
              if (little24(23) != 0x2a019d) throw _invalid;
              return checkDimensions(
                little16(26) & 0x3fff,
                little16(28) & 0x3fff,
              );
          }
        case 'image/jpeg':
          var offset = 2;
          while (data.getUint8(offset++) == 0xff) {
            while (data.getUint8(offset) == 0xff) {
              offset++;
            }
            final marker = data.getUint8(offset++);
            if (marker == 0xda || marker == 0xd9) throw _invalid;
            final length = data.getUint16(offset);
            if (length < 2 || offset + length > data.lengthInBytes) {
              throw _invalid;
            }
            if (marker >= 0xc0 &&
                marker <= 0xcf &&
                !const {0xc4, 0xc8, 0xcc}.contains(marker)) {
              if (length < 8) throw _invalid;
              return checkDimensions(
                data.getUint16(offset + 5),
                data.getUint16(offset + 3),
              );
            }
            offset += length;
          }
      }
    } on RangeError {
      throw _invalid;
    }
    throw _invalid;
  }

  static const signatures = {
    'image/jpeg': [255, 216, 255],
    'image/png': [137, 80, 78, 71, 13, 10, 26, 10],
    'image/gif': [71, 73, 70, 56],
    'image/webp': [82, 73, 70, 70],
  };

  static void checkSize(int size) {
    if (size > maxBytes) {
      throw const ImageProblem('这张图太大了，请换一张不超过 5 MB 的图片。');
    }
    if (size == 0) {
      throw const ImageProblem('这张图是空的，请换一张。');
    }
  }

  factory ImageAttachment.fromFile(PickedFile file, {String? mimeType}) {
    final bytes = file.bytes;
    checkSize(bytes.length);
    bool matches(List<int> signature, [int offset = 0]) =>
        bytes.length >= offset + signature.length &&
        signature.asMap().entries.every(
          (entry) => bytes[offset + entry.key] == entry.value,
        );
    for (final entry in signatures.entries) {
      if (matches(entry.value) &&
          (entry.key != 'image/webp' || matches(const [87, 69, 66, 80], 8)) &&
          (entry.key != 'image/gif' ||
              matches(const [55, 97], 4) ||
              matches(const [57, 97], 4))) {
        _checkHeader(entry.key, ByteData.sublistView(bytes));
        return ImageAttachment._(
          file.name,
          bytes.asUnmodifiableView(),
          entry.key,
          null,
        );
      }
    }
    final hintedMime = mimeType?.trim().toLowerCase() ?? '';
    if (hintedMime == 'image/heic' ||
        hintedMime == 'image/heif' ||
        (hintedMime.isEmpty &&
            const {'.heic', '.heif'}.contains(_extension(file.name)))) {
      return ImageAttachment._(
        file.name,
        bytes.asUnmodifiableView(),
        hintedMime.isEmpty ? 'image/heic' : hintedMime,
        null,
      );
    }
    throw const ImageProblem('请选择 JPEG、PNG、GIF、WebP、HEIC 或 HEIF 图片。');
  }

  ImageAttachment withPreview(Uint8List thumbnail) =>
      ImageAttachment._(name, bytes, mimeType, thumbnail.asUnmodifiableView());
}

abstract interface class ImageProcessor {
  Future<ImageAttachment> cropAndCompress(ImageAttachment original);
}
