import 'package:speech_to_text/speech_to_text.dart';

class SpeechService {
  final SpeechToText _stt = SpeechToText();
  bool _initialized = false;
  bool _available = false;

  bool get isListening => _stt.isListening;
  bool get isAvailable => _available;

  Future<bool> ensureInitialized() async {
    if (_initialized) return _available;
    try {
      _available = await _stt.initialize(
        onError: (_) {},
        onStatus: (_) {},
      );
    } catch (_) {
      _available = false;
    }
    _initialized = true;
    return _available;
  }

  Future<bool> startListening({
    required void Function(String text, bool isFinal) onResult,
    String localeId = 'ko_KR',
  }) async {
    final ok = await ensureInitialized();
    if (!ok) return false;
    await _stt.listen(
      listenOptions: SpeechListenOptions(
        localeId: localeId,
        listenMode: ListenMode.dictation,
        partialResults: true,
        cancelOnError: false,
      ),
      onResult: (res) {
        onResult(res.recognizedWords, res.finalResult);
      },
    );
    return true;
  }

  Future<void> stop() async {
    try {
      if (_stt.isListening) {
        await _stt.stop();
      }
    } catch (_) {}
  }

  Future<void> cancel() async {
    try {
      if (_stt.isListening) {
        await _stt.cancel();
      }
    } catch (_) {}
  }
}
