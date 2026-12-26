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

class StreamingAgc {
  final double targetRms;
  final double maxGain;
  final double minSpeechRms;
  final double initialGain;
  double _gain;
  double _noiseFloorRms;

  StreamingAgc({
    this.targetRms = 0.09,
    this.maxGain = 18.0,
    this.minSpeechRms = 0.0020,
    this.initialGain = 4.0,
    double noiseFloorInit = 0.0008,
  })  : _gain = initialGain,
        _noiseFloorRms = noiseFloorInit;

  double get currentGain => _gain;
  double get noiseFloorRms => _noiseFloorRms;

  void reset() {
    _gain = initialGain;
    _noiseFloorRms = 0.0008;
  }

  Float32List process(Float32List samples) => Float32List.fromList(samples);
}

class RealtimeSttDiagnostics {
  final WindowsSttEngine engine;
  final bool vadLoaded;
  final String vadError;
  final int chunks;
  final int totalSamples;
  final int elapsedMs;
  final double peak;
  final double avgRms;
  final double postAgcPeak;
  final double postAgcRms;
  final double avgGain;
  final double maxGain;
  final int clippedSamples;
  final int segmentsCommitted;
  final int lastSegmentSamples;
  final int maxSegmentSamples;
  final int sampleRate;
  final int minChunkBytes;
  final int maxChunkBytes;

  const RealtimeSttDiagnostics({
    required this.engine,
    this.vadLoaded = false,
    this.vadError = '',
    this.chunks = 0,
    this.totalSamples = 0,
    this.elapsedMs = 0,
    this.peak = 0.0,
    this.avgRms = 0.0,
    this.postAgcPeak = 0.0,
    this.postAgcRms = 0.0,
    this.avgGain = 1.0,
    this.maxGain = 1.0,
    this.clippedSamples = 0,
    this.segmentsCommitted = 0,
    this.lastSegmentSamples = 0,
    this.maxSegmentSamples = 0,
    this.sampleRate = 16000,
    this.minChunkBytes = 0,
    this.maxChunkBytes = 0,
  });

  double get elapsedSec => elapsedMs / 1000.0;
  double get capturedSec => sampleRate <= 0 ? 0.0 : totalSamples / sampleRate;
  double get rateRatio =>
      elapsedSec < 0.5 ? 0.0 : capturedSec / elapsedSec;
  double get lastSegmentSec =>
      sampleRate <= 0 ? 0.0 : lastSegmentSamples / sampleRate;
  double get maxSegmentSec =>
      sampleRate <= 0 ? 0.0 : maxSegmentSamples / sampleRate;

  String toCompactLine() {
    final vadLabel = engine == WindowsSttEngine.zipformerStreaming
        ? '내장 엔드포인트'
        : (vadLoaded ? 'Silero VAD' : '에너지 VAD 대체');
    final ratio = rateRatio > 0 ? '${rateRatio.toStringAsFixed(2)}x' : '-';
    final gainLabel = postAgcPeak > 0
        ? ' → AGC ${postAgcPeak.toStringAsFixed(2)} (${avgGain.toStringAsFixed(1)}x)'
        : '';
    return '$vadLabel · 수음 ${capturedSec.toStringAsFixed(1)}s/${elapsedSec.toStringAsFixed(1)}s ($ratio) · '
        'Peak ${peak.toStringAsFixed(2)}$gainLabel · 구간 $segmentsCommitted';
  }

  String formatReport({
    String? verseLabel,
    String? originalText,
    String? recognizedText,
    double? accuracy,
    String? engineLabel,
  }) {
    final lines = <String>[];
    if (verseLabel != null && verseLabel.isNotEmpty) {
      lines.add('[구절] $verseLabel');
    }
    if (originalText != null && originalText.isNotEmpty) {
      lines.add('[원문] $originalText');
    }
    if (recognizedText != null && recognizedText.isNotEmpty) {
      lines.add('[인식] $recognizedText');
    }
    if (accuracy != null) {
      lines.add('[점수] ${(accuracy * 100).round()}%');
    }
    lines.add('[엔진] ${engineLabel ?? engine.name}');
    final vadText = engine == WindowsSttEngine.zipformerStreaming
        ? '해당 없음 (Zipformer 내장 엔드포인트)'
        : (vadLoaded
            ? 'Silero VAD 로드됨'
            : (vadError.isNotEmpty ? '에너지 VAD 대체 ($vadError)' : '에너지 VAD 대체'));
    lines.add('[VAD] $vadText');
    final ratioText = rateRatio > 0
        ? '${rateRatio.toStringAsFixed(2)}x'
        : '측정 중';
    lines.add(
      '[오디오] 녹음시간 ${elapsedSec.toStringAsFixed(2)}s / '
      '16kHz환산 ${capturedSec.toStringAsFixed(2)}s (비율 $ratioText) / '
      '청크 $chunks개 ($minChunkBytes~${maxChunkBytes}B)',
    );
    final agcInfo = postAgcPeak > 0
        ? ' → AGC 후 Peak ${postAgcPeak.toStringAsFixed(3)} / '
            'RMS ${postAgcRms.toStringAsFixed(4)} '
            '(평균 ${avgGain.toStringAsFixed(1)}x, 최대 ${maxGain.toStringAsFixed(1)}x)'
        : '';
    lines.add(
      '[음량] 원음 Peak ${peak.toStringAsFixed(3)} / '
      'RMS ${avgRms.toStringAsFixed(4)}$agcInfo / 클리핑 $clippedSamples샘플',
    );
    lines.add(
      '[분할] 확정구간 $segmentsCommitted회 / '
      '최근 ${lastSegmentSec.toStringAsFixed(2)}s / 최장 ${maxSegmentSec.toStringAsFixed(2)}s',
    );
    return lines.join('\n');
  }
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
  RealtimeSttDiagnostics? get lastDiagnostics => null;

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
