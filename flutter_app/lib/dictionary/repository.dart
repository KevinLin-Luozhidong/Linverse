enum DictionarySource { online, offline }

class DictionaryEntry {
  const DictionaryEntry(
    this.word,
    this.phonetic,
    this.definition,
    this.example,
  );
  final String word;
  final String phonetic;
  final String definition;
  final String example;
}

class VocabularyWord {
  const VocabularyWord(this.entry, this.due, {this.level = 0});
  final DictionaryEntry entry;
  final DateTime due;
  final int level;

  static const _days = [1, 2, 4, 7, 15, 30];

  VocabularyWord rate(bool known, DateTime now) {
    final next = known ? (level + 1).clamp(1, _days.length) : 0;
    final delay = known
        ? Duration(days: _days[next - 1])
        : const Duration(minutes: 10);
    return VocabularyWord(entry, now.add(delay), level: next);
  }
}

sealed class OfflinePack {
  const OfflinePack();
}

class NotDownloaded extends OfflinePack {
  const NotDownloaded();
}

class Downloading extends OfflinePack {
  const Downloading(this.progress) : assert(progress >= 0 && progress <= 1);
  final double progress;
}

class Installed extends OfflinePack {
  const Installed(this.version);
  final String version;
}

class Corrupted extends OfflinePack {
  const Corrupted();
}

abstract interface class DictionaryRepository {
  Future<DictionaryEntry?> lookup(String query, DictionarySource source);
  Future<List<VocabularyWord>> vocabulary();
  Future<void> save(VocabularyWord word);
  Stream<OfflinePack> watchPack();
  Future<void> downloadPack();
  Future<void> recoverPack();
}

class DictionaryUnavailable implements Exception {
  const DictionaryUnavailable();
}

class UnavailableDictionaryRepository implements DictionaryRepository {
  const UnavailableDictionaryRepository();

  @override
  Future<DictionaryEntry?> lookup(
    String query,
    DictionarySource source,
  ) async => throw const DictionaryUnavailable();
  @override
  Future<List<VocabularyWord>> vocabulary() async =>
      throw const DictionaryUnavailable();
  @override
  Future<void> save(VocabularyWord word) async =>
      throw const DictionaryUnavailable();
  @override
  Stream<OfflinePack> watchPack() =>
      Stream.error(const DictionaryUnavailable());
  @override
  Future<void> downloadPack() async => throw const DictionaryUnavailable();
  @override
  Future<void> recoverPack() async => throw const DictionaryUnavailable();
}
