Map<int, String>? inlineSourceLabels(Object? refs) {
  if (refs is! List) return null;
  final labels = <int, String>{};
  for (final ref in refs.whereType<Map>()) {
    final number = ref['sourceNo'];
    final book = ref['book'];
    if (number is! int || number <= 0 || book is! String || book.trim().isEmpty) {
      continue;
    }
    final start = int.tryParse('${ref['page_start']}');
    final end = int.tryParse('${ref['page_end'] ?? start}');
    var page = '';
    if (start != null) {
      if (start <= 0) {
        page = '书前页';
      } else if (end != null && end >= start) {
        page = end == start ? '第$start页' : '第$start–$end页';
      }
    }
    labels[number] = '（参考《$book》$page）';
  }
  return labels;
}

String replaceSourceIds(String text, Map<int, String>? labels) {
  if (labels == null) return text;
  final seen = <String>{};
  final marker = RegExp(r'\u3010教材来源\s*(\d+)\s*(?:[–—-]\s*(\d+))?\u3011');
  return text
      .replaceAll(RegExp(r'[（(]参考[:：][^）)]*[）)]'), '')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim()
      .replaceAllMapped(marker, (match) {
        final first = int.tryParse(match[1]!);
        final last = int.tryParse(match[2] ?? match[1]!);
        if (first == null || last == null) return match[0]!;
        final parts = <String>[];
        for (var offset = 0; offset <= 20 && first + offset <= last; offset++) {
          final number = first + offset;
          final label = labels[number] ?? '教材来源$number（未核验）';
          if (seen.add(label)) parts.add(label);
        }
        return parts.join('、');
      })
      .replaceAll(RegExp(r'、(?=[。；！？\n]|$)'), '');
}
