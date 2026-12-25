enum TimedDisplayMode { full, blanks }

enum TimedViewMode { single, cumulative }

enum PracticeInputMode { voice, keyboard }

enum WhisperModelTier { fast, balanced, accurate }

enum WindowsSttEngine {
  senseVoiceRealtime,
  zipformerStreaming,
  whisperTurbo,
}

class VerseEntry {
  final String bookKey;
  final int verseNum;
  final String label;
  final String text;

  const VerseEntry({
    this.bookKey = '',
    required this.verseNum,
    required this.label,
    required this.text,
  });

  String get storageKey => bookKey.isEmpty ? '$verseNum' : '$bookKey:$verseNum';
}

class BibleBook {
  final String key;
  final String name;
  final String category;
  final String itemUnit;
  final int startVerse;
  final int endVerse;
  final Map<String, String>? verseLabels;
  final Map<int, String> verses;

  const BibleBook({
    required this.key,
    required this.name,
    required this.category,
    required this.itemUnit,
    required this.startVerse,
    required this.endVerse,
    this.verseLabels,
    required this.verses,
  });

  factory BibleBook.fromJson(Map<String, dynamic> json) {
    final rawVerses = (json['verses'] as Map<String, dynamic>?) ?? {};
    final parsedVerses = <int, String>{};
    for (final e in rawVerses.entries) {
      final n = int.tryParse(e.key);
      if (n != null && e.value is String) {
        parsedVerses[n] = (e.value as String).trim();
      }
    }
    final rawLabels = json['verseLabels'] as Map<String, dynamic>?;
    final labels = rawLabels?.map((k, v) => MapEntry(k, v.toString()));

    return BibleBook(
      key: json['key'] as String,
      name: json['name'] as String,
      category: (json['category'] as String?) ?? 'training',
      itemUnit: (json['itemUnit'] as String?) ?? '절',
      startVerse: (json['startVerse'] as num).toInt(),
      endVerse: (json['endVerse'] as num).toInt(),
      verseLabels: labels,
      verses: parsedVerses,
    );
  }

  String labelFor(int verseNum) {
    final custom = verseLabels?[verseNum.toString()];
    if (custom != null && custom.isNotEmpty) return custom;
    return '$name $verseNum$itemUnit';
  }

  List<VerseEntry> sliceVerses(int from, int to) {
    final lo = from.clamp(startVerse, endVerse);
    final hi = to.clamp(lo, endVerse);
    final list = <VerseEntry>[];
    for (int v = lo; v <= hi; v++) {
      final t = verses[v];
      if (t != null && t.isNotEmpty) {
        list.add(VerseEntry(
          bookKey: key,
          verseNum: v,
          label: labelFor(v),
          text: t,
        ));
      }
    }
    return list;
  }

  VerseEntry? entryFor(int verseNum) {
    final t = verses[verseNum];
    if (t == null || t.isEmpty) return null;
    return VerseEntry(
      bookKey: key,
      verseNum: verseNum,
      label: labelFor(verseNum),
      text: t,
    );
  }
}

class AppSettings {
  static const String defaultBookKey = 'romans-8';

  final bool darkMode;
  final String bookKey;
  final int startVerse;
  final int endVerse;
  final int blankLevel; // 0..5 (0 = full text visible)
  final int timedMinutes;
  final int timedSeconds;
  final TimedDisplayMode timedDisplayMode;
  final TimedViewMode timedViewMode;
  final Set<String> bookmarks; // "$bookKey:$verseNum"
  final Map<String, int> verseBestAccuracy; // "$bookKey:$verseNum" -> 0..100
  final double ttsSpeed; // 0.6 .. 1.6 (1.0 = normal)
  final int ttsRepeatCount; // 1, 3, or 0 (infinite loop per verse)
  final bool ttsReadLabel;
  final String ttsVoiceName;
  final PracticeInputMode practiceInputMode;
  final WhisperModelTier whisperModelTier;
  final WindowsSttEngine windowsSttEngine;

  const AppSettings({
    this.darkMode = false,
    this.bookKey = defaultBookKey,
    this.startVerse = 1,
    this.endVerse = 39,
    this.blankLevel = 2,
    this.timedMinutes = 6,
    this.timedSeconds = 0,
    this.timedDisplayMode = TimedDisplayMode.full,
    this.timedViewMode = TimedViewMode.cumulative,
    this.bookmarks = const {},
    this.verseBestAccuracy = const {},
    this.ttsSpeed = 1.0,
    this.ttsRepeatCount = 1,
    this.ttsReadLabel = false,
    this.ttsVoiceName = '',
    this.practiceInputMode = PracticeInputMode.voice,
    this.whisperModelTier = WhisperModelTier.balanced,
    this.windowsSttEngine = WindowsSttEngine.senseVoiceRealtime,
  });

  int get timedTotalSeconds {
    final total = timedMinutes * 60 + timedSeconds;
    return total < 5 ? 5 : total;
  }

  AppSettings copyWith({
    bool? darkMode,
    String? bookKey,
    int? startVerse,
    int? endVerse,
    int? blankLevel,
    int? timedMinutes,
    int? timedSeconds,
    TimedDisplayMode? timedDisplayMode,
    TimedViewMode? timedViewMode,
    Set<String>? bookmarks,
    Map<String, int>? verseBestAccuracy,
    double? ttsSpeed,
    int? ttsRepeatCount,
    bool? ttsReadLabel,
    String? ttsVoiceName,
    PracticeInputMode? practiceInputMode,
    WhisperModelTier? whisperModelTier,
    WindowsSttEngine? windowsSttEngine,
  }) {
    return AppSettings(
      darkMode: darkMode ?? this.darkMode,
      bookKey: bookKey ?? this.bookKey,
      startVerse: startVerse ?? this.startVerse,
      endVerse: endVerse ?? this.endVerse,
      blankLevel: blankLevel ?? this.blankLevel,
      timedMinutes: timedMinutes ?? this.timedMinutes,
      timedSeconds: timedSeconds ?? this.timedSeconds,
      timedDisplayMode: timedDisplayMode ?? this.timedDisplayMode,
      timedViewMode: timedViewMode ?? this.timedViewMode,
      bookmarks: bookmarks ?? this.bookmarks,
      verseBestAccuracy: verseBestAccuracy ?? this.verseBestAccuracy,
      ttsSpeed: ttsSpeed ?? this.ttsSpeed,
      ttsRepeatCount: ttsRepeatCount ?? this.ttsRepeatCount,
      ttsReadLabel: ttsReadLabel ?? this.ttsReadLabel,
      ttsVoiceName: ttsVoiceName ?? this.ttsVoiceName,
      practiceInputMode: practiceInputMode ?? this.practiceInputMode,
      whisperModelTier: whisperModelTier ?? this.whisperModelTier,
      windowsSttEngine: windowsSttEngine ?? this.windowsSttEngine,
    );
  }
}
