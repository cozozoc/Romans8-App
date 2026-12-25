import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import '../models/bible_book.dart';

class TtsVoiceInfo {
  final String name;
  final String locale;

  const TtsVoiceInfo({required this.name, required this.locale});

  String get displayName {
    final cleaned = name
        .replaceAll(RegExp(r'Microsoft\s+', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s*-\s*Korean.*$', caseSensitive: false), '')
        .trim();
    return cleaned.isEmpty ? name : cleaned;
  }

  @override
  bool operator ==(Object other) =>
      other is TtsVoiceInfo && other.name == name && other.locale == locale;

  @override
  int get hashCode => Object.hash(name, locale);
}

/// Offline cross-platform Bible read-aloud service backed by native OS TTS
/// (Android TextToSpeech · iOS AVSpeechSynthesizer · Windows WinRT/SAPI).
class TtsService {
  static final RegExp _trailingParenRef = RegExp(r'\s*\([^)]*\)\s*$');
  static final RegExp _slashSep = RegExp(r'\s*/\s*');
  static final RegExp _multiSpace = RegExp(r'\s+');

  final FlutterTts _tts = FlutterTts();
  bool _initialized = false;
  bool _available = false;
  bool _koreanVoiceMissing = false;
  List<TtsVoiceInfo> _koreanVoices = const [];
  TtsVoiceInfo? _activeVoice;
  int _sessionId = 0;

  void Function()? _onComplete;
  void Function(int start, int end, String word)? _onProgress;
  void Function(String error)? _onError;

  bool get isAvailable => _available;
  bool get koreanVoiceMissing => _koreanVoiceMissing;
  List<TtsVoiceInfo> get koreanVoices => _koreanVoices;
  TtsVoiceInfo? get activeVoice => _activeVoice;

  /// Converts a user-facing speed multiplier (0.6..1.6, 1.0 = normal)
  /// to flutter_tts's normalized cross-platform rate (0.5 = normal).
  static double toNativeRate(double speedMultiplier) {
    return (speedMultiplier * 0.5).clamp(0.15, 0.95);
  }

  /// Prepares verse text for natural Korean TTS playback (replaces `/` breaks
  /// with sentence pauses and optionally prefixes a clean verse label).
  static String prepareTextForSpeech(
    VerseEntry verse, {
    bool readLabel = false,
  }) {
    final body = verse.text
        .replaceAll(_slashSep, '. ')
        .replaceAll(_multiSpace, ' ')
        .trim();
    if (!readLabel) return body;
    final cleanLabel = verse.label.replaceAll(_trailingParenRef, '').trim();
    if (cleanLabel.isEmpty) return body;
    return '$cleanLabel. $body';
  }

  Future<bool> ensureInitialized({
    double speed = 1.0,
    String preferredVoiceName = '',
  }) async {
    if (_initialized) {
      if (_available) {
        await setSpeed(speed);
      }
      return _available;
    }
    _initialized = true;
    try {
      // Keep awaitSpeakCompletion false so stop() never dereferences an empty
      // pending MethodResult on Windows WinRT plugin builds.
      await _tts.awaitSpeakCompletion(false);

      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
        await _tts.setSharedInstance(true);
        await _tts.setIosAudioCategory(
          IosTextToSpeechAudioCategory.playback,
          [
            IosTextToSpeechAudioCategoryOptions.duckOthers,
            IosTextToSpeechAudioCategoryOptions.defaultToSpeaker,
          ],
          IosTextToSpeechAudioMode.spokenAudio,
        );
      }

      _tts.setCompletionHandler(() {
        final cb = _onComplete;
        cb?.call();
      });
      _tts.setProgressHandler((String _, int start, int end, String word) {
        _onProgress?.call(start, end, word);
      });
      _tts.setErrorHandler((dynamic msg) {
        _onError?.call(msg?.toString() ?? '음성 출력 오류');
      });

      await _loadKoreanVoices(preferredVoiceName: preferredVoiceName);
      await _tts.setVolume(1.0);
      await _tts.setPitch(1.0);
      await _tts.setSpeechRate(toNativeRate(speed));
      _available = true;
    } catch (_) {
      _available = false;
    }
    return _available;
  }

  Future<void> _loadKoreanVoices({String preferredVoiceName = ''}) async {
    final found = <TtsVoiceInfo>[];
    try {
      final raw = await _tts.getVoices;
      if (raw is List) {
        for (final item in raw) {
          if (item is Map) {
            final name = item['name']?.toString() ?? '';
            final locale = item['locale']?.toString() ?? '';
            if (name.isNotEmpty && locale.toLowerCase().startsWith('ko')) {
              found.add(TtsVoiceInfo(name: name, locale: locale));
            }
          }
        }
      }
    } catch (_) {}

    _koreanVoices = found;
    _koreanVoiceMissing = found.isEmpty;

    if (found.isNotEmpty) {
      final preferred = preferredVoiceName.isEmpty
          ? null
          : found.where((v) => v.name == preferredVoiceName).firstOrNull;
      final selected = preferred ?? found.first;
      await setVoice(selected);
      return;
    }

    try {
      await _tts.setLanguage('ko-KR');
    } catch (_) {}
  }

  Future<void> setVoice(TtsVoiceInfo voice) async {
    try {
      await _tts.setLanguage(voice.locale);
      await _tts.setVoice({'name': voice.name, 'locale': voice.locale});
      _activeVoice = voice;
    } catch (_) {}
  }

  Future<void> setSpeed(double speedMultiplier) async {
    if (!_available) return;
    try {
      await _tts.setSpeechRate(toNativeRate(speedMultiplier));
    } catch (_) {}
  }

  Future<bool> speak({
    required String text,
    required void Function() onComplete,
    void Function(int start, int end, String word)? onProgress,
    void Function(String error)? onError,
  }) async {
    final session = ++_sessionId;
    _onComplete = () {
      if (session != _sessionId) return;
      onComplete();
    };
    _onProgress = (start, end, word) {
      if (session != _sessionId) return;
      onProgress?.call(start, end, word);
    };
    _onError = (err) {
      if (session != _sessionId) return;
      onError?.call(err);
    };

    try {
      await _tts.stop();
      if (session != _sessionId) return false;
      final res = await _tts.speak(text);
      return res == 1 || res == null;
    } catch (e) {
      if (session == _sessionId) {
        onError?.call('음성을 재생할 수 없습니다: $e');
      }
      return false;
    }
  }

  Future<void> pause() async {
    try {
      await _tts.pause();
    } catch (_) {}
  }

  Future<void> stop() async {
    _sessionId++;
    _onComplete = null;
    _onProgress = null;
    _onError = null;
    try {
      await _tts.stop();
    } catch (_) {}
  }

  void dispose() {
    stop();
  }
}
