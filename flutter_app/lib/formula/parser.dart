enum PartKind { text, inline, display }

typedef AnswerPart = ({PartKind kind, String content});

final _tokens = RegExp(r'\\[\\$`]|`+|~{3,}|\$');

List<AnswerPart> parseAnswer(String source) {
  final parts = <AnswerPart>[];
  var plainStart = 0;
  var opening = -1;
  var delimiterWidth = 0;
  var code = '';
  void appendText(int end) {
    if (end > plainStart) {
      parts.add((
        kind: PartKind.text,
        content: source.substring(plainStart, end),
      ));
    }
  }

  for (final match in _tokens.allMatches(source)) {
    final token = match[0]!;
    if (code.isNotEmpty) {
      if (token == code || (code.length >= 3 && token.startsWith(code))) {
        code = '';
      }
      continue;
    }
    if (token.startsWith('`') || token.startsWith('~')) {
      code = token;
      opening = -1;
      continue;
    }
    if (token != r'$' || match.start < plainStart) {
      continue;
    }
    if (opening == -1) {
      opening = match.start;
      delimiterWidth = source.startsWith(r'$$', opening) ? 2 : 1;
      continue;
    }
    if (delimiterWidth == 2 &&
        (match.start == opening + 1 ||
            !source.startsWith(r'$$', match.start))) {
      continue;
    }
    final latex = source.substring(opening + delimiterWidth, match.start);
    if (latex.trim().isNotEmpty) {
      appendText(opening);
      parts.add((
        kind: delimiterWidth == 2 ? PartKind.display : PartKind.inline,
        content: latex,
      ));
      plainStart = match.start + delimiterWidth;
    }
    opening = -1;
  }
  appendText(source.length);
  return parts;
}
