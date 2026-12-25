import 'dart:typed_data';
import '../models/bible_book.dart';

class RealtimeSttModelSpec {
  final WindowsSttEngine engine;
  final String archiveFileName;
  final String archiveUrl;
  final String extractedDirName;
  final int minArchiveBytes;
  final int approxBytes;
  final String shortLabel;
  final String label;
  final String description;

  const RealtimeSttModelSpec({
    required this.engine,
    required this.archiveFileName,
    required this.archiveUrl,
    required this.extractedDirName,
    required this.minArchiveBytes,
    required this.approxBytes,
    required this.shortLabel,
    required this.label,
    required this.description,
  });
}

class WindowsRealtimeSttService {
  static final RegExp _senseVoiceTagRe = RegExp(r'<\|[^|]*\|>');

  static RealtimeSttModelSpec specFor(WindowsSttEngine engine) =>
      const RealtimeSttModelSpec(
        engine: WindowsSttEngine.senseVoiceRealtime,
        archiveFileName: '',
        archiveUrl: '',
        extractedDirName: '',
        minArchiveBytes: 0,
        approxBytes: 163002883,
        shortLabel: '실시간 · SenseVoice',
        label: '실시간 · SenseVoice',
        description: '웹 환경에서는 브라우저 기본 음성 인식을 사용합니다.',
      );

  bool get isListening => false;
  bool get isPaused => false;

  static Float32List pcm16ToFloat32(Uint8List bytes) {
    final sampleCount = bytes.length ~/ 2;
    final out = Float32List(sampleCount);
    final data = ByteData.sublistView(bytes);
    for (int i = 0; i < sampleCount; i++) {
      out[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return out;
  }

  static double computeRms(Float32List samples) {
    if (samples.isEmpty) return 0.0;
    double sumSq = 0.0;
    for (int i = 0; i < samples.length; i++) {
      final s = samples[i];
      sumSq += s * s;
    }
    return sumSq == 0.0 ? 0.0 : _sqrtNewton(sumSq / samples.length);
  }

  static double _sqrtNewton(double x) {
    double g = x > 1.0 ? x : 1.0;
    for (int i = 0; i < 10; i++) {
      g = 0.5 * (g + x / g);
    }
    return g;
  }

  static Float32List normalizePcmSamples(
    Float32List samples, {
    double targetPeak = 0.85,
    double maxGain = 6.0,
    double minPeak = 0.008,
  }) =>
      Float32List.fromList(samples);

  static String cleanRealtimeText(String raw) => raw
      .replaceAll(_senseVoiceTagRe, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static String combineSegments(List<String> committed, String active) {
    final a = active.trim();
    if (committed.isEmpty) return a;
    if (a.isEmpty) return committed.join(' ');
    return '${committed.join(' ')} $a';
  }

  Future<bool> isModelReady(WindowsSttEngine engine) async => false;

  Future<bool> startListening({
    required WindowsSttEngine engine,
    required void Function(String text, bool isFinal) onResult,
    void Function(double? progress, String status)? onStatus,
  }) async {
    onStatus?.call(null, '웹 환경에서는 브라우저 기본 음성 인식을 사용합니다.');
    return false;
  }

  Future<void> pause() async {}

  Future<void> resume() async {}

  Future<String> stopAndFlush({
    void Function(double? progress, String status)? onStatus,
  }) async =>
      '';

  Future<void> cancel() async {}

  void dispose() {}
}
