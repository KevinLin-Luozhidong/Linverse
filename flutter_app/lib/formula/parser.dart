enum PartKind { text, inline, display }

typedef AnswerPart = ({PartKind kind, String content});

final _tokens = RegExp(
  r'\\[\\$`()\[\]]|\\(?:begin|end)\{[A-Za-z]+\*?\}|`+|~{3,}|\$',
);

bool hasMathDelimiter(String source) =>
    source.contains(r'$') ||
    source.contains(r'\(') ||
    source.contains(r'\[') ||
    source.contains(r'\begin{');

List<AnswerPart> parseAnswer(String source) {
  final parts = <AnswerPart>[];
  var plainStart = 0;
  var opening = -1;
  var opener = '';
  var closer = '';
  var nested = 0;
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
    if (match.start < plainStart) continue;
    if (opening == -1) {
      opener = token == r'$' && source.startsWith(r'$$', match.start)
          ? r'$$'
          : token;
      closer = switch (opener) {
        r'$' || r'$$' => opener,
        r'\(' => r'\)',
        r'\[' => r'\]',
        _ when opener.startsWith(r'\begin{') => opener.replaceFirst(
          r'\begin',
          r'\end',
        ),
        _ => '',
      };
      if (closer.isEmpty) continue;
      opening = match.start;
      nested = 0;
      continue;
    }
    final environment = opener.startsWith(r'\begin{');
    if (environment && token == opener) {
      nested++;
      continue;
    }
    if (match.start < opening + opener.length ||
        !source.startsWith(closer, match.start)) {
      continue;
    }
    if (nested > 0) {
      nested--;
      continue;
    }
    final end = match.start + closer.length;
    final latex = environment
        ? source.substring(opening, end)
        : source.substring(opening + opener.length, match.start);
    if (latex.trim().isNotEmpty) {
      appendText(opening);
      parts.add((
        kind: opener == r'$' || opener == r'\('
            ? PartKind.inline
            : PartKind.display,
        content: latex,
      ));
      plainStart = end;
    }
    opening = -1;
  }
  appendText(source.length);
  return parts;
}
