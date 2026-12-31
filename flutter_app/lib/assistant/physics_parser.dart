import 'dart:convert';

typedef _Json = Map<String, dynamic>;

String answerWithProse(String answer) {
  final text = splitPhysicsDiagrams(answer)
      .where((part) => part.diagram == null)
      .map((part) => part.text)
      .join()
      .replaceAll(RegExp(r'[（(](?:参考|见)[:：][^）)]*[）)]'), '')
      .split('\n')
      .where((line) => !line.trimLeft().startsWith('```'))
      .join('\n');
  return RegExp(r'[\p{L}\p{N}√∈∪∩≤≥≠±×÷→∫∑∏∂∞]', unicode: true).hasMatch(text)
      ? answer
      : '刚才没收到回答，点重试';
}

class PhysicsSpec {
  const PhysicsSpec._(this.data);
  final _Json data;
  String get type => data['type'];
  String get title => data['title'];

  static bool _label(Object? value, int max) =>
      value is String &&
      value.length <= max &&
      RegExp(r'[\u3400-\u9fff]').hasMatch(value) &&
      !RegExp(r'[\x00-\x1f\x7f-\x9f<>]').hasMatch(value);

  static bool _range(Object? value, num min, num max) =>
      value is num && value >= min && value <= max;

  static bool _quantity(Object? value) =>
      value == null || _range(value, 1e-9, 1e9);

  static PhysicsSpec? parse(Object? value) {
    if (value is! _Json ||
        value['version'] != 1 ||
        !_label(value['title'], 40)) {
      return null;
    }
    bool exact(String fields) {
      final keys = fields.split(' ');
      return value.length == keys.length + 3 && keys.every(value.containsKey);
    }

    const units = {'m', 'cm', 'mm'};
    final resistors = value['resistors'];
    final valid = switch (value['type']) {
      'wave' =>
        exact(
              'amplitude wavelength displacementUnit positionUnit direction phase',
            ) &&
            _quantity(value['amplitude']) &&
            _quantity(value['wavelength']) &&
            units.contains(value['displacementUnit']) &&
            units.contains(value['positionUnit']) &&
            const {'left', 'right'}.contains(value['direction']) &&
            (value['phase'] == null || _range(value['phase'], -360, 360)),
      'force' =>
        exact('inclineAngle friction gravity normal frictionMagnitude') &&
            _range(value['inclineAngle'], 0, 60) &&
            const {'up', 'down', 'none'}.contains(value['friction']) &&
            _quantity(value['gravity']) &&
            _quantity(value['normal']) &&
            _quantity(value['frictionMagnitude']) &&
            (value['friction'] != 'none' || value['frictionMagnitude'] == null),
      'ray' =>
        exact('scenario incidenceAngle') &&
            value['scenario'] == 'plane-mirror' &&
            (value['incidenceAngle'] == null ||
                _range(value['incidenceAngle'], 0, 80)),
      'circuit' =>
        exact('layout resistors voltage switchClosed ammeter') &&
            const {'series', 'parallel'}.contains(value['layout']) &&
            _quantity(value['voltage']) &&
            value['switchClosed'] is bool &&
            value['ammeter'] is bool &&
            resistors is List &&
            _range(
              resistors.length,
              value['layout'] == 'parallel' ? 2 : 1,
              3,
            ) &&
            resistors.every(
              (item) =>
                  item is _Json &&
                  item.length == 2 &&
                  _label(item['label'], 12) &&
                  item.containsKey('resistance') &&
                  _quantity(item['resistance']),
            ),
      _ => false,
    };
    return valid ? PhysicsSpec._(value) : null;
  }
}

final _fence = RegExp(r'^[ \t]*(`{3,}|~{3,})([^\n]*)\n?', multiLine: true);
final _bare = RegExp(
  r'(?:\[\s*)?\{\s*"(?:version|type|title|amplitude|wavelength|inclineAngle|scenario|layout)"\s*:',
);
final _type = RegExp(r'"type"\s*:\s*"(wave|force|ray|circuit)"');
final _version = RegExp(r'"version"\s*:\s*1');
final _feature = RegExp(
  r'"(?:amplitude|wavelength|displacementUnit|positionUnit|direction|phase|inclineAngle|friction|gravity|normal|frictionMagnitude|scenario|incidenceAngle|layout|resistors|voltage|switchClosed|ammeter)"\s*:',
);

int? _jsonEnd(String text, int start) {
  var depth = 0;
  var quoted = false;
  for (var index = start; index < text.length; index++) {
    final char = text[index];
    if (quoted && char == r'\') {
      index++;
    } else if (char == '"') {
      quoted = !quoted;
    } else if (!quoted) {
      if (char == '{' || char == '[') depth++;
      if ((char == '}' || char == ']') && --depth == 0) return index + 1;
    }
  }
  return null;
}

typedef PhysicsPart = ({String text, PhysicsSpec? diagram});

List<PhysicsPart> splitPhysicsDiagrams(
  String source, {
  bool streaming = false,
}) {
  final parts = <PhysicsPart>[];
  final buffer = StringBuffer();
  var remaining = 8;
  void flush() {
    if (buffer.isNotEmpty) parts.add((text: buffer.toString(), diagram: null));
    buffer.clear();
  }

  bool consume(String json) {
    final candidate = json.trimLeft().startsWith(RegExp(r'[\[{]'));
    if (!candidate) return false;
    if (json.length > 12000) {
      return _type.hasMatch(json) || _version.hasMatch(json);
    }
    try {
      final decoded = jsonDecode(json);
      final items = decoded is List ? decoded : [decoded];
      final specs = items.map(PhysicsSpec.parse).whereType<PhysicsSpec>();
      var found = false;
      for (final spec in specs) {
        found = true;
        if (remaining == 0) break;
        flush();
        parts.add((text: '', diagram: spec));
        remaining--;
      }
      return found ||
          items.isNotEmpty &&
              items.every(
                (item) =>
                    item is _Json &&
                    const {
                      'wave',
                      'force',
                      'ray',
                      'circuit',
                    }.contains(item['type']),
              );
    } on FormatException {
      return [
            _type,
            _version,
            _feature,
          ].where((pattern) => pattern.hasMatch(json)).length >=
          2;
    }
  }

  void plain(String text) {
    var cursor = 0;
    for (final match in _bare.allMatches(text)) {
      if (match.start < cursor) continue;
      buffer.write(text.substring(cursor, match.start));
      final end = _jsonEnd(text, match.start);
      if (end == null) {
        final tail = text.substring(match.start);
        if (_version.hasMatch(tail) || _type.hasMatch(tail)) {
          final blank = tail.indexOf(RegExp(r'\n[ \t]*\n'));
          if (blank >= 0) buffer.write(tail.substring(blank + 1));
        } else {
          buffer.write(tail);
        }
        return;
      }
      final json = text.substring(match.start, end);
      cursor = end;
      if (!consume(json)) {
        buffer.write(json);
      } else if ((match.start == 0 || text[match.start - 1] == '\n') &&
          text.startsWith('\n', end)) {
        cursor++;
      }
    }
    buffer.write(text.substring(cursor));
  }

  final text = source.replaceAllMapped(
    RegExp(
      r'^([ \t]*`{3,}(?:json|physics-diagram))[ \t]+([\[{].*[\]}])[ \t]*(`{3,})[ \t]*$',
      multiLine: true,
    ),
    (match) => '${match[1]}\n${match[2]}\n${match[3]}',
  );
  var cursor = 0;
  var afterDiagram = false;
  RegExpMatch? open;
  for (final line in _fence.allMatches(text)) {
    if (open == null) {
      final before = text.substring(cursor, line.start);
      if (afterDiagram &&
          before.trim().isEmpty &&
          line[0]!.startsWith(' ') &&
          line[2]!.trim().isEmpty) {
        cursor = line.end;
        continue;
      }
      plain(before);
      open = line;
    } else if (line[1]!.startsWith(open[1]!) && line[2]!.trim().isEmpty) {
      final language = open[2]!.trim();
      final content = text
          .substring(open.end, line.start)
          .replaceAll(
            RegExp(
              r'^[ \t]*(?:`{3,}|~{3,})(?:physics-diagram|json)[ \t]*\r?\n',
              multiLine: true,
            ),
            '',
          );
      afterDiagram = true;
      if (language == 'physics-diagram') {
        consume(content);
      } else if (!language.startsWith('physics-diagram ') &&
          !consume(content)) {
        afterDiagram = false;
        buffer.write(text.substring(open.start, line.end));
      }
      open = null;
      cursor = line.end;
    }
  }
  if (open == null) {
    plain(text.substring(cursor));
  } else if (!open[2]!.trim().startsWith('physics-diagram')) {
    final content = text.substring(open.end);
    final language = open[2]!.trim();
    final pending =
        language.toLowerCase() == 'json' ||
        _type.hasMatch(content) ||
        (open.end == text.length &&
            !text.endsWith('\n') &&
            'physics-diagram'.startsWith(language));
    if (streaming ? !pending : !consume(content)) {
      buffer.write(text.substring(open.start));
    }
  }
  flush();
  return parts;
}
