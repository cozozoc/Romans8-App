import 'package:flutter/foundation.dart';
import '../models/bible_book.dart';
import '../services/bible_repository.dart';
import '../services/karaoke_engine.dart';
import '../services/settings_store.dart';

class AppController extends ChangeNotifier {
  static const int masteryThresholdPct = 80;

  final BibleRepository repository;
  final SettingsStore store;

  List<BibleBook> books = const [];
  List<KrvBook> krvBooks = const [];
  Map<String, KrvBook> _krvById = const {};
  BibleBook? _cachedCurrentBook;
  String _cachedBookKey = '';

  AppSettings settings = const AppSettings();
  bool ready = false;
  String? loadError;

  AppController({
    BibleRepository? repository,
    SettingsStore? store,
  })  : repository = repository ?? BibleRepository(),
        store = store ?? SettingsStore();

  String get krvAttribution => repository.krvAttribution;

  bool get isCurrentBookKrv => KrvBook.parseChapterKey(settings.bookKey) != null;

  KrvBook? findKrvBook(String bookId) => _krvById[bookId];

  BibleBook? _resolveBook(String key) {
    for (final b in books) {
      if (b.key == key) return b;
    }
    final parsed = KrvBook.parseChapterKey(key);
    if (parsed != null) {
      final kb = _krvById[parsed.$1];
      if (kb != null) {
        return kb.toChapterBook(parsed.$2);
      }
    }
    return null;
  }

  BibleBook get currentBook {
    if (_cachedCurrentBook != null && _cachedBookKey == settings.bookKey) {
      return _cachedCurrentBook!;
    }
    final resolved = _resolveBook(settings.bookKey);
    if (resolved != null) {
      _cachedCurrentBook = resolved;
      _cachedBookKey = settings.bookKey;
      return resolved;
    }
    if (books.isNotEmpty) return books.first;
    if (krvBooks.isNotEmpty) return krvBooks.first.toChapterBook(1);
    return const BibleBook(
      key: AppSettings.defaultBookKey,
      name: '로마서 8장',
      category: 'training',
      itemUnit: '절',
      startVerse: 1,
      endVerse: 1,
      verses: {1: '로딩 중…'},
    );
  }

  List<VerseEntry> get selectedVerses =>
      currentBook.sliceVerses(settings.startVerse, settings.endVerse);

  List<VerseEntry> get bookmarkedEntries {
    if (settings.bookmarks.isEmpty) return const [];
    final entries = <VerseEntry>[];
    final seen = <String>{};

    // Curated decks first in library order.
    for (final b in books) {
      for (int v = b.startVerse; v <= b.endVerse; v++) {
        final k = '${b.key}:$v';
        if (settings.bookmarks.contains(k)) {
          final entry = b.entryFor(v);
          if (entry != null) {
            entries.add(entry);
            seen.add(k);
          }
        }
      }
    }

    // Then any bookmarks saved across all 66 books of the KRV Bible.
    if (_krvById.isNotEmpty) {
      final remaining = settings.bookmarks.where((k) => !seen.contains(k)).toList()
        ..sort();
      final byBook = <String, List<(int ch, int v)>>{};
      for (final raw in remaining) {
        final colon = raw.lastIndexOf(':');
        if (colon <= 0 || colon >= raw.length - 1) continue;
        final bKey = raw.substring(0, colon);
        final vNum = int.tryParse(raw.substring(colon + 1));
        final parsed = KrvBook.parseChapterKey(bKey);
        if (parsed == null || vNum == null || vNum <= 0) continue;
        byBook.putIfAbsent(parsed.$1, () => []).add((parsed.$2, vNum));
      }
      for (final kb in krvBooks) {
        final list = byBook[kb.id];
        if (list == null) continue;
        list.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
        for (final (ch, vNum) in list) {
          if (ch < 1 || ch > kb.chapters.length) continue;
          final vs = kb.chapters[ch - 1];
          if (vNum < 1 || vNum > vs.length) continue;
          entries.add(VerseEntry(
            bookKey: kb.chapterKey(ch),
            verseNum: vNum,
            label: '${kb.chapterTitle(ch)} $vNum절',
            text: vs[vNum - 1],
          ));
        }
      }
    }
    return entries;
  }

  int? bestAccuracyFor(String bookKey, int verseNum) =>
      settings.verseBestAccuracy['$bookKey:$verseNum'];

  int masteredCountFor(List<VerseEntry> verses) {
    int count = 0;
    for (final v in verses) {
      if (v.bookKey.isEmpty) continue;
      final best = bestAccuracyFor(v.bookKey, v.verseNum);
      if (best != null && best >= masteryThresholdPct) count++;
    }
    return count;
  }

  int masteredCountForKrvBook(String bookId) {
    final prefix = '${KrvBook.keyPrefix}$bookId-';
    int count = 0;
    for (final e in settings.verseBestAccuracy.entries) {
      if (e.key.startsWith(prefix) && e.value >= masteryThresholdPct) {
        count++;
      }
    }
    return count;
  }

  int masteredCountForKrvChapter(String bookId, int chapterNum) {
    final prefix = '${KrvBook.keyPrefix}$bookId-$chapterNum:';
    int count = 0;
    for (final e in settings.verseBestAccuracy.entries) {
      if (e.key.startsWith(prefix) && e.value >= masteryThresholdPct) {
        count++;
      }
    }
    return count;
  }

  Future<void> init() async {
    loadError = null;
    try {
      books = await repository.loadBooks();
      try {
        krvBooks = await repository.loadKrvBible();
        _krvById = {for (final kb in krvBooks) kb.id: kb};
      } catch (_) {
        krvBooks = const [];
        _krvById = const {};
      }
      final loaded = await store.load();
      _cachedCurrentBook = null;
      _cachedBookKey = '';

      final resolved = _resolveBook(loaded.bookKey);
      if (resolved != null) {
        final sv = loaded.startVerse.clamp(resolved.startVerse, resolved.endVerse);
        final ev = loaded.endVerse.clamp(sv, resolved.endVerse);
        settings = loaded.copyWith(
          bookKey: resolved.key,
          startVerse: sv,
          endVerse: ev,
        );
      } else if (books.isNotEmpty) {
        final first = books.first;
        final sv = loaded.startVerse.clamp(first.startVerse, first.endVerse);
        final ev = loaded.endVerse.clamp(sv, first.endVerse);
        settings = loaded.copyWith(
          bookKey: first.key,
          startVerse: sv,
          endVerse: ev,
        );
      } else if (krvBooks.isNotEmpty) {
        final first = krvBooks.first.toChapterBook(1);
        settings = loaded.copyWith(
          bookKey: first.key,
          startVerse: first.startVerse,
          endVerse: first.endVerse,
        );
      } else {
        settings = loaded;
      }
    } catch (e) {
      loadError = '본문 데이터를 불러오지 못했습니다: $e';
    } finally {
      ready = true;
      notifyListeners();
    }
  }

  Future<void> updateSettings(AppSettings next) async {
    if (next.bookKey != _cachedBookKey) {
      _cachedCurrentBook = null;
      _cachedBookKey = '';
    }
    settings = next;
    notifyListeners();
    await store.save(next);
  }

  Future<void> selectBook(String key) async {
    final resolved = _resolveBook(key) ??
        (books.isNotEmpty
            ? books.first
            : (krvBooks.isNotEmpty ? krvBooks.first.toChapterBook(1) : null));
    if (resolved == null) return;
    _cachedCurrentBook = resolved;
    _cachedBookKey = resolved.key;
    await updateSettings(settings.copyWith(
      bookKey: resolved.key,
      startVerse: resolved.startVerse,
      endVerse: resolved.endVerse,
    ));
  }

  Future<void> selectKrvChapter(String bookId, int chapterNum) async {
    final kb = _krvById[bookId];
    if (kb == null) return;
    final chapterBook = kb.toChapterBook(chapterNum);
    _cachedCurrentBook = chapterBook;
    _cachedBookKey = chapterBook.key;
    await updateSettings(settings.copyWith(
      bookKey: chapterBook.key,
      startVerse: chapterBook.startVerse,
      endVerse: chapterBook.endVerse,
    ));
  }

  /// Steps forward or backward across chapters (and book boundaries) within the
  /// 66-book KRV Bible.
  Future<void> stepKrvChapter(int delta) async {
    final parsed = KrvBook.parseChapterKey(settings.bookKey);
    if (parsed == null || krvBooks.isEmpty) return;
    final bi = krvBooks.indexWhere((b) => b.id == parsed.$1);
    if (bi < 0) return;

    int nextBi = bi;
    int nextCh = parsed.$2 + delta;
    while (nextCh < 1 && nextBi > 0) {
      nextBi--;
      nextCh += krvBooks[nextBi].chapterCount;
    }
    while (nextCh > krvBooks[nextBi].chapterCount && nextBi < krvBooks.length - 1) {
      nextCh -= krvBooks[nextBi].chapterCount;
      nextBi++;
    }
    nextCh = nextCh.clamp(1, krvBooks[nextBi].chapterCount);
    await selectKrvChapter(krvBooks[nextBi].id, nextCh);
  }

  Future<void> toggleDarkMode() async {
    await updateSettings(settings.copyWith(darkMode: !settings.darkMode));
  }

  bool isBookmarked(String bookKey, int verseNum) =>
      settings.bookmarks.contains('$bookKey:$verseNum');

  Future<void> toggleBookmark(String bookKey, int verseNum) async {
    final next = Set<String>.from(settings.bookmarks);
    final k = '$bookKey:$verseNum';
    if (next.contains(k)) {
      next.remove(k);
    } else {
      next.add(k);
    }
    await updateSettings(settings.copyWith(bookmarks: next));
  }

  Future<void> recordVerseAccuracy(
    String bookKey,
    int verseNum,
    double accuracy,
  ) async {
    if (bookKey.isEmpty) return;
    final pct = (accuracy * 100).round().clamp(0, 100);
    final k = '$bookKey:$verseNum';
    final prev = settings.verseBestAccuracy[k];
    if (prev != null && pct <= prev) return;
    final next = Map<String, int>.from(settings.verseBestAccuracy)..[k] = pct;
    await updateSettings(settings.copyWith(verseBestAccuracy: next));
  }

  Future<void> recordPassageResults(List<VerseGradeResult> results) async {
    final next = Map<String, int>.from(settings.verseBestAccuracy);
    bool changed = false;
    for (final r in results) {
      final bk = r.verse.bookKey;
      if (bk.isEmpty) continue;
      final pct = (r.accuracy * 100).round().clamp(0, 100);
      final k = '$bk:${r.verse.verseNum}';
      final prev = next[k];
      if (prev == null || pct > prev) {
        next[k] = pct;
        changed = true;
      }
    }
    if (changed) {
      await updateSettings(settings.copyWith(verseBestAccuracy: next));
    }
  }
}
