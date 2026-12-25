import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;
import '../models/bible_book.dart';
import 'karaoke_engine.dart';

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
  static const int sampleRate = 16000;
  static const String _vadFileName = 'silero_vad.int8.onnx';
  static const String _vadUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.int8.onnx';
  static const int _minVadBytes = 100 * 1024;
  static final RegExp _senseVoiceTagRe = RegExp(r'<\|[^|]*\|>');

  static const RealtimeSttModelSpec _senseVoiceSpec = RealtimeSttModelSpec(
    engine: WindowsSttEngine.senseVoiceRealtime,
    archiveFileName: 'sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2',
    archiveUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2',
    extractedDirName: 'sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17',
    minArchiveBytes: 120 * 1024 * 1024,
    approxBytes: 163002883,
    shortLabel: '실시간 · SenseVoice',
    label: 'SenseVoice · 실시간 (155MB)',
    description: '말하는 즉시 0.1~0.3초 간격으로 인식합니다. 40만 시간 학습 모델로 빠르고 정확합니다 (기본 추천).',
  );

  static const RealtimeSttModelSpec _zipformerSpec = RealtimeSttModelSpec(
    engine: WindowsSttEngine.zipformerStreaming,
    archiveFileName: 'sherpa-onnx-streaming-zipformer-korean-2024-06-16.tar.bz2',
    archiveUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-streaming-zipformer-korean-2024-06-16.tar.bz2',
    extractedDirName: 'sherpa-onnx-streaming-zipformer-korean-2024-06-16',
    minArchiveBytes: 300 * 1024 * 1024,
    approxBytes: 418218652,
    shortLabel: '스트리밍 · Zipformer',
    label: 'Zipformer · 스트리밍 (한국어)',
    description: '한국어 전용 네이티브 스트리밍 모델입니다 (초기 다운로드 399MB, 압축 해제 후 약 126MB 유지).',
  );

  static const RealtimeSttModelSpec _whisperFallbackSpec = RealtimeSttModelSpec(
    engine: WindowsSttEngine.whisperTurbo,
    archiveFileName: 'ggml-large-v3-turbo-q5_0.bin',
    archiveUrl:
        'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin',
    extractedDirName: '',
    minArchiveBytes: 500 * 1024 * 1024,
    approxBytes: 574041195,
    shortLabel: '후처리 · Whisper Turbo',
    label: 'Whisper Turbo · 정밀 (547MB)',
    description: '녹음 후 채점하는 대형 모델입니다. 실시간 대신 정밀한 사후 비교가 필요할 때 선택하세요.',
  );

  static RealtimeSttModelSpec specFor(WindowsSttEngine engine) => switch (engine) {
        WindowsSttEngine.senseVoiceRealtime => _senseVoiceSpec,
        WindowsSttEngine.zipformerStreaming => _zipformerSpec,
        WindowsSttEngine.whisperTurbo => _whisperFallbackSpec,
      };

  static const List<String> _senseVoiceRequiredFiles = [
    'model.int8.onnx',
    'tokens.txt',
  ];

  static const List<String> _zipformerRequiredFiles = [
    'encoder-epoch-99-avg-1.int8.onnx',
    'decoder-epoch-99-avg-1.int8.onnx',
    'joiner-epoch-99-avg-1.int8.onnx',
    'tokens.txt',
  ];

  final AudioRecorder _recorder = AudioRecorder();
  StreamSubscription<Uint8List>? _audioSub;
  int? _pcmCarryByte;

  Isolate? _isolate;
  ReceivePort? _receivePort;
  StreamSubscription<dynamic>? _workerSub;
  SendPort? _workerSendPort;
  WindowsSttEngine? _loadedEngine;
  Completer<bool>? _initCompleter;
  Completer<String>? _flushCompleter;
  int _flushSeq = 0;
  http.Client? _activeClient;

  bool _listening = false;
  bool _paused = false;
  bool _cancelRequested = false;
  int _sessionId = 0;
  void Function(String text, bool isFinal)? _activeOnResult;
  void Function(double? progress, String status)? _activeOnStatus;
  String _lastTranscript = '';

  bool get isListening => _listening;
  bool get isPaused => _paused;

  /// Converts little-endian 16-bit PCM bytes into normalized [-1.0, 1.0] float32 samples.
  static Float32List pcm16ToFloat32(Uint8List bytes) {
    final sampleCount = bytes.length ~/ 2;
    final out = Float32List(sampleCount);
    final data = ByteData.sublistView(bytes);
    for (int i = 0; i < sampleCount; i++) {
      out[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return out;
  }

  /// Computes root-mean-square energy of normalized float32 samples.
  static double computeRms(Float32List samples) {
    if (samples.isEmpty) return 0.0;
    double sumSq = 0.0;
    for (int i = 0; i < samples.length; i++) {
      final s = samples[i];
      sumSq += s * s;
    }
    return sqrt(sumSq / samples.length);
  }

  /// Gently boosts quiet laptop mic audio while avoiding clipping loud voices.
  static Float32List normalizePcmSamples(
    Float32List samples, {
    double targetPeak = 0.85,
    double maxGain = 6.0,
    double minPeak = 0.008,
  }) {
    if (samples.isEmpty) return samples;
    double peak = 0.0;
    for (int i = 0; i < samples.length; i++) {
      final a = samples[i].abs();
      if (a > peak) peak = a;
    }
    if (peak <= minPeak || peak >= 0.72) {
      return Float32List.fromList(samples);
    }
    final gain = (targetPeak / peak).clamp(1.0, maxGain);
    final out = Float32List(samples.length);
    for (int i = 0; i < samples.length; i++) {
      out[i] = (samples[i] * gain).clamp(-1.0, 1.0);
    }
    return out;
  }

  /// Removes SenseVoice control tokens (`<|ko|>`, `<|NEUTRAL|>`) and Whisper tags.
  static String cleanRealtimeText(String raw) {
    final withoutTags = raw.replaceAll(_senseVoiceTagRe, ' ');
    return KaraokeEngine.stripWhisperArtifacts(withoutTags);
  }

  static String combineSegments(List<String> committed, String active) {
    final a = active.trim();
    if (committed.isEmpty) return a;
    if (a.isEmpty) return committed.join(' ');
    return '${committed.join(' ')} $a';
  }

  Future<Directory> _modelsRootDir() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(
      '${support.path}${Platform.pathSeparator}models${Platform.pathSeparator}sherpa',
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> _modelDirFor(WindowsSttEngine engine) async {
    final root = await _modelsRootDir();
    final spec = specFor(engine);
    return Directory('${root.path}${Platform.pathSeparator}${spec.extractedDirName}');
  }

  Future<File> _vadFile() async {
    final root = await _modelsRootDir();
    return File('${root.path}${Platform.pathSeparator}$_vadFileName');
  }

  Future<bool> isModelReady(WindowsSttEngine engine) async {
    if (engine == WindowsSttEngine.whisperTurbo) return false;
    final dir = await _modelDirFor(engine);
    if (!await dir.exists()) return false;
    final requiredFiles = engine == WindowsSttEngine.senseVoiceRealtime
        ? _senseVoiceRequiredFiles
        : _zipformerRequiredFiles;
    for (final name in requiredFiles) {
      final f = File('${dir.path}${Platform.pathSeparator}$name');
      if (!await f.exists()) return false;
      final minSize = name.endsWith('.onnx') ? 100 * 1024 : 1024;
      if ((await f.length()) < minSize) return false;
    }
    return true;
  }

  Future<void> _downloadToFile({
    required String url,
    required File target,
    required int minValidBytes,
    required int approxBytes,
    required String label,
    void Function(double progress, String status)? onStatus,
  }) async {
    final tmp = File('${target.path}.tmp');
    final client = http.Client();
    _activeClient = client;
    IOSink? sink;
    try {
      final req = http.Request('GET', Uri.parse(url));
      final resp = await client.send(req);
      if (_cancelRequested) throw const _CancelledException();
      if (resp.statusCode != 200) {
        throw Exception('모델 다운로드 실패 (HTTP ${resp.statusCode})');
      }
      final total = resp.contentLength ?? approxBytes;
      int received = 0;
      int lastPct = -1;
      sink = tmp.openWrite();
      await for (final chunk in resp.stream) {
        if (_cancelRequested) throw const _CancelledException();
        sink.add(chunk);
        received += chunk.length;
        final pct = ((received / total) * 100).clamp(0, 99).round();
        if (pct != lastPct) {
          lastPct = pct;
          final mb = (received / (1024 * 1024)).toStringAsFixed(1);
          onStatus?.call(
            (received / total).clamp(0.0, 0.99),
            '$label 다운로드 중… $pct% ($mb MB)',
          );
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (_cancelRequested) throw const _CancelledException();
      if (received < minValidBytes) {
        throw Exception('모델 파일 다운로드가 불완전합니다. 네트워크 연결을 확인한 뒤 다시 시도해 주세요.');
      }
      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
    } on _CancelledException {
      await _safeDelete(tmp);
      rethrow;
    } catch (_) {
      await _safeDelete(tmp);
      rethrow;
    } finally {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      if (identical(_activeClient, client)) _activeClient = null;
      client.close();
    }
  }

  Future<void> ensureModelDownloaded(
    WindowsSttEngine engine, {
    void Function(double? progress, String status)? onStatus,
  }) async {
    if (engine == WindowsSttEngine.whisperTurbo) return;
    final spec = specFor(engine);
    final root = await _modelsRootDir();

    if (!await isModelReady(engine)) {
      final approxMb = (spec.approxBytes / (1024 * 1024)).round();
      onStatus?.call(
        0.0,
        '${spec.shortLabel} 모델 다운로드 중… (1회, 약 ${approxMb}MB)',
      );
      final archiveFile =
          File('${root.path}${Platform.pathSeparator}${spec.archiveFileName}');
      try {
        await _downloadToFile(
          url: spec.archiveUrl,
          target: archiveFile,
          minValidBytes: spec.minArchiveBytes,
          approxBytes: spec.approxBytes,
          label: spec.shortLabel,
          onStatus: (p, msg) => onStatus?.call(p, msg),
        );
        if (_cancelRequested) throw const _CancelledException();
        onStatus?.call(null, '${spec.shortLabel} 모델 압축 해제 중… (잠시만 기다려 주세요)');

        final tarExe = Platform.isWindows ? 'tar.exe' : 'tar';
        final result = await Process.run(
          tarExe,
          ['-xf', spec.archiveFileName],
          workingDirectory: root.path,
        );
        if (result.exitCode != 0) {
          throw Exception('모델 압축 해제 실패 (code ${result.exitCode})');
        }
        await _cleanupUnusedExtractedFiles(engine);
        if (!await isModelReady(engine)) {
          throw Exception('압축 해제 후 필요한 모델 파일을 찾지 못했습니다.');
        }
      } finally {
        await _safeDelete(archiveFile);
      }
    }

    if (engine == WindowsSttEngine.senseVoiceRealtime) {
      final vad = await _vadFile();
      if (!await vad.exists() || (await vad.length()) < _minVadBytes) {
        try {
          await _downloadToFile(
            url: _vadUrl,
            target: vad,
            minValidBytes: _minVadBytes,
            approxBytes: 212860,
            label: '음성 구간 감지기(VAD)',
            onStatus: (p, msg) => onStatus?.call(p, msg),
          );
        } catch (_) {
          // Optional VAD: energy fallback stays active if download fails.
        }
      }
    }
    onStatus?.call(1.0, '${spec.shortLabel} 준비 완료!');
  }

  Future<void> _cleanupUnusedExtractedFiles(WindowsSttEngine engine) async {
    if (engine != WindowsSttEngine.zipformerStreaming) return;
    final dir = await _modelDirFor(engine);
    final sep = Platform.pathSeparator;
    // Remove full-precision fp32 duplicates and demo wavs (~300MB) after keeping int8.
    for (final name in const [
      'encoder-epoch-99-avg-1.onnx',
      'decoder-epoch-99-avg-1.onnx',
      'joiner-epoch-99-avg-1.onnx',
    ]) {
      await _safeDelete(File('${dir.path}$sep$name'));
    }
    final wavs = Directory('${dir.path}${sep}test_wavs');
    try {
      if (await wavs.exists()) await wavs.delete(recursive: true);
    } catch (_) {}
  }

  Future<bool> _ensureWorkerReady(
    WindowsSttEngine engine, {
    void Function(double? progress, String status)? onStatus,
  }) async {
    if (_loadedEngine == engine && _workerSendPort != null && _isolate != null) {
      return true;
    }
    await _disposeWorker();

    final spec = specFor(engine);
    onStatus?.call(null, '${spec.shortLabel} 엔진 초기화 중…');

    final receivePort = ReceivePort();
    _receivePort = receivePort;
    final initCompleter = Completer<bool>();
    _initCompleter = initCompleter;
    SendPort? readyPort;

    final modelDir = await _modelDirFor(engine);
    final vad = await _vadFile();
    final hasVad =
        engine == WindowsSttEngine.senseVoiceRealtime &&
        await vad.exists() &&
        (await vad.length()) >= _minVadBytes;
    final dllDir = File(Platform.resolvedExecutable).parent.path;
    final threads = Platform.numberOfProcessors.clamp(2, 6);

    _workerSub = receivePort.listen((dynamic msg) {
      if (msg is SendPort) {
        readyPort = msg;
        msg.send(<String, dynamic>{
          'cmd': 'init',
          'engine': engine.name,
          'modelDir': modelDir.path,
          'vadPath': hasVad ? vad.path : '',
          'dllDir': dllDir,
          'threads': threads,
        });
        return;
      }
      if (msg is! Map) return;
      final type = msg['type'] as String? ?? '';
      switch (type) {
        case 'ready':
          _workerSendPort = readyPort;
          _loadedEngine = engine;
          if (!initCompleter.isCompleted) initCompleter.complete(true);
          break;
        case 'error':
          final err = msg['message'] as String? ?? '음성 인식 엔진 초기화 실패';
          _activeOnStatus?.call(null, err);
          if (!initCompleter.isCompleted) {
            onStatus?.call(null, err);
            initCompleter.complete(false);
          }
          break;
        case 'transcript':
          if (!_listening) return;
          final text = msg['text'] as String? ?? '';
          if (text != _lastTranscript) {
            _lastTranscript = text;
            _activeOnResult?.call(text, false);
          }
          break;
        case 'flushed':
          final seq = msg['seq'] as int? ?? -1;
          final text = msg['text'] as String? ?? '';
          if (seq == _flushSeq) {
            if (text.isNotEmpty) _lastTranscript = text;
            final c = _flushCompleter;
            _flushCompleter = null;
            if (c != null && !c.isCompleted) c.complete(text);
          }
          break;
      }
    });

    try {
      _isolate = await Isolate.spawn(
        _sttIsolateEntry,
        receivePort.sendPort,
        errorsAreFatal: true,
      );
      final ok = await initCompleter.future.timeout(
        const Duration(seconds: 60),
        onTimeout: () {
          onStatus?.call(null, '${spec.shortLabel} 초기화 시간이 초과되었습니다.');
          return false;
        },
      );
      if (!ok) {
        await _disposeWorker();
      }
      return ok;
    } catch (e) {
      onStatus?.call(null, '${spec.shortLabel} 초기화 오류: $e');
      await _disposeWorker();
      return false;
    } finally {
      if (identical(_initCompleter, initCompleter)) _initCompleter = null;
    }
  }

  Future<bool> startListening({
    required WindowsSttEngine engine,
    required void Function(String text, bool isFinal) onResult,
    void Function(double? progress, String status)? onStatus,
  }) async {
    _cancelRequested = false;
    _paused = false;
    _lastTranscript = '';
    _pcmCarryByte = null;
    _activeOnResult = onResult;
    _activeOnStatus = onStatus;
    final mySession = ++_sessionId;

    try {
      await ensureModelDownloaded(engine, onStatus: onStatus);
    } on _CancelledException {
      return false;
    } catch (e) {
      onStatus?.call(null, '모델 준비 오류: $e');
      return false;
    }
    if (_cancelRequested || mySession != _sessionId) return false;

    final workerOk = await _ensureWorkerReady(engine, onStatus: onStatus);
    if (!workerOk || _cancelRequested || mySession != _sessionId) {
      return false;
    }

    final hasPerm = await _recorder.hasPermission();
    if (_cancelRequested || mySession != _sessionId) return false;
    if (!hasPerm) {
      onStatus?.call(
        null,
        'Windows 마이크 권한이 거부되었습니다. 설정 > 개인 정보 > 마이크를 확인해 주세요.',
      );
      return false;
    }

    _workerSendPort?.send(const <String, dynamic>{'cmd': 'start'});

    try {
      final stream = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: sampleRate,
          numChannels: 1,
        ),
      );
      if (_cancelRequested || mySession != _sessionId) {
        await _recorder.stop();
        return false;
      }
      _listening = true;
      await _audioSub?.cancel();
      _audioSub = stream.listen(
        (chunk) {
          if (!_listening || _paused || chunk.isEmpty) return;
          final aligned = _alignPcm16Bytes(chunk);
          if (aligned.isEmpty) return;
          final samples = pcm16ToFloat32(aligned);
          _workerSendPort?.send(<String, dynamic>{
            'cmd': 'audio',
            'pcm': TransferableTypedData.fromList([samples]),
          });
        },
        onError: (Object err) {
          _activeOnStatus?.call(null, '마이크 스트림 오류: $err');
        },
      );
      final spec = specFor(engine);
      onStatus?.call(null, '${spec.shortLabel} 듣는 중… 바로 말씀해 주세요.');
      return true;
    } catch (e) {
      onStatus?.call(null, '실시간 마이크 시작 실패: $e');
      return false;
    }
  }

  Uint8List _alignPcm16Bytes(Uint8List chunk) {
    Uint8List combined;
    if (_pcmCarryByte != null) {
      combined = Uint8List(chunk.length + 1);
      combined[0] = _pcmCarryByte!;
      combined.setRange(1, combined.length, chunk);
      _pcmCarryByte = null;
    } else {
      combined = chunk;
    }
    if (combined.length.isOdd) {
      _pcmCarryByte = combined.last;
      return Uint8List.sublistView(combined, 0, combined.length - 1);
    }
    return combined;
  }

  Future<void> pause() async {
    if (!_listening || _paused) return;
    _paused = true;
    _workerSendPort?.send(const <String, dynamic>{'cmd': 'pause'});
    try {
      await _recorder.pause();
    } catch (_) {}
  }

  Future<void> resume() async {
    if (!_listening || !_paused) return;
    _paused = false;
    _workerSendPort?.send(const <String, dynamic>{'cmd': 'resume'});
    try {
      await _recorder.resume();
    } catch (_) {}
  }

  Future<String> stopAndFlush({
    void Function(double? progress, String status)? onStatus,
  }) async {
    if (!_listening) return _lastTranscript;
    _listening = false;
    _paused = false;
    _pcmCarryByte = null;
    _sessionId++;

    await _audioSub?.cancel();
    _audioSub = null;
    try {
      await _recorder.stop();
    } catch (_) {}

    final sendPort = _workerSendPort;
    if (sendPort == null) return _lastTranscript;

    final seq = ++_flushSeq;
    final completer = Completer<String>();
    _flushCompleter = completer;
    sendPort.send(<String, dynamic>{'cmd': 'flush', 'seq': seq});

    try {
      final result = await completer.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () => _lastTranscript,
      );
      return result.isNotEmpty ? result : _lastTranscript;
    } finally {
      if (identical(_flushCompleter, completer)) _flushCompleter = null;
    }
  }

  Future<void> cancel() async {
    _cancelRequested = true;
    _listening = false;
    _paused = false;
    _pcmCarryByte = null;
    _sessionId++;

    final client = _activeClient;
    if (client != null) {
      _activeClient = null;
      client.close();
    }

    final pending = _flushCompleter;
    _flushCompleter = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete('');
    }

    await _audioSub?.cancel();
    _audioSub = null;
    try {
      await _recorder.stop();
    } catch (_) {}
    _workerSendPort?.send(const <String, dynamic>{'cmd': 'reset'});
  }

  Future<void> _disposeWorker() async {
    final sp = _workerSendPort;
    _workerSendPort = null;
    _loadedEngine = null;
    if (sp != null) {
      try {
        sp.send(const <String, dynamic>{'cmd': 'dispose'});
      } catch (_) {}
    }
    final pendingInit = _initCompleter;
    _initCompleter = null;
    if (pendingInit != null && !pendingInit.isCompleted) {
      pendingInit.complete(false);
    }
    final pendingFlush = _flushCompleter;
    _flushCompleter = null;
    if (pendingFlush != null && !pendingFlush.isCompleted) {
      pendingFlush.complete('');
    }
    await _workerSub?.cancel();
    _workerSub = null;
    _receivePort?.close();
    _receivePort = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
  }

  Future<void> _safeDelete(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  void dispose() {
    unawaited(cancel());
    unawaited(_disposeWorker());
    _recorder.dispose();
  }
}

class _CancelledException implements Exception {
  const _CancelledException();
}

void _sttIsolateEntry(SendPort mainPort) {
  final port = ReceivePort();
  mainPort.send(port.sendPort);

  final worker = _SherpaWorker(mainPort);
  port.listen((dynamic raw) {
    if (raw is! Map) return;
    final cmd = raw['cmd'] as String? ?? '';
    switch (cmd) {
      case 'init':
        worker.init(
          engineName: raw['engine'] as String? ?? '',
          modelDir: raw['modelDir'] as String? ?? '',
          vadPath: raw['vadPath'] as String? ?? '',
          dllDir: raw['dllDir'] as String? ?? '',
          threads: raw['threads'] as int? ?? 2,
        );
        break;
      case 'start':
        worker.start();
        break;
      case 'audio':
        final ttd = raw['pcm'] as TransferableTypedData?;
        if (ttd != null) {
          worker.pushAudio(ttd.materialize().asFloat32List());
        }
        break;
      case 'pause':
        worker.paused = true;
        break;
      case 'resume':
        worker.paused = false;
        break;
      case 'reset':
        worker.reset();
        break;
      case 'flush':
        final seq = raw['seq'] as int? ?? 0;
        worker.flush(seq);
        break;
      case 'dispose':
        worker.dispose();
        port.close();
        break;
    }
  });
}

class _SherpaWorker {
  final SendPort _mainPort;
  static const int _sampleRate = 16000;
  static const int _vadWindow = 512;
  static const int _minPartialSamples = 5600; // 0.35s
  static const int _partialStepSamples = 1600; // 0.10s new audio
  static const int _partialIntervalMs = 360;
  static const int _maxSegmentSamples = 16000 * 10; // 10s safety cap
  static const int _fallbackSilenceCommitSamples = 8800; // 0.55s
  static const double _fallbackSpeechRms = 0.011;

  String _engineName = '';
  sherpa_onnx.OfflineRecognizer? _offlineRec;
  sherpa_onnx.OnlineRecognizer? _onlineRec;
  sherpa_onnx.OnlineStream? _onlineStream;
  sherpa_onnx.VoiceActivityDetector? _vad;

  bool paused = false;
  final List<String> _committed = [];
  String _activeText = '';
  String _lastEmitted = '';

  final List<double> _activeBuffer = [];
  final List<double> _vadCarry = [];
  int _samplesSinceDecode = 0;
  int _silenceSamples = 0;
  bool _hasSpeechInBuffer = false;
  DateTime _lastDecodeAt = DateTime.fromMillisecondsSinceEpoch(0);

  _SherpaWorker(this._mainPort);

  void init({
    required String engineName,
    required String modelDir,
    required String vadPath,
    required String dllDir,
    required int threads,
  }) {
    try {
      try {
        sherpa_onnx.initBindings();
      } catch (_) {
        sherpa_onnx.initBindings(dllDir);
      }

      dispose();
      _engineName = engineName;
      final sep = Platform.pathSeparator;

      if (engineName == WindowsSttEngine.senseVoiceRealtime.name) {
        final cfg = sherpa_onnx.OfflineRecognizerConfig(
          model: sherpa_onnx.OfflineModelConfig(
            senseVoice: sherpa_onnx.OfflineSenseVoiceModelConfig(
              model: '$modelDir${sep}model.int8.onnx',
              language: 'ko',
              useInverseTextNormalization: false,
            ),
            tokens: '$modelDir${sep}tokens.txt',
            numThreads: threads,
            debug: false,
          ),
        );
        _offlineRec = sherpa_onnx.OfflineRecognizer(cfg);

        if (vadPath.isNotEmpty) {
          try {
            final vadCfg = sherpa_onnx.VadModelConfig(
              sileroVad: sherpa_onnx.SileroVadModelConfig(
                model: vadPath,
                threshold: 0.42,
                minSilenceDuration: 0.45,
                minSpeechDuration: 0.18,
                windowSize: _vadWindow,
                maxSpeechDuration: 8.0,
              ),
              sampleRate: _sampleRate,
              numThreads: 1,
              debug: false,
            );
            _vad = sherpa_onnx.VoiceActivityDetector(
              config: vadCfg,
              bufferSizeInSeconds: 30,
            );
          } catch (_) {
            _vad = null;
          }
        }
      } else if (engineName == WindowsSttEngine.zipformerStreaming.name) {
        final cfg = sherpa_onnx.OnlineRecognizerConfig(
          model: sherpa_onnx.OnlineModelConfig(
            transducer: sherpa_onnx.OnlineTransducerModelConfig(
              encoder: '$modelDir${sep}encoder-epoch-99-avg-1.int8.onnx',
              decoder: '$modelDir${sep}decoder-epoch-99-avg-1.int8.onnx',
              joiner: '$modelDir${sep}joiner-epoch-99-avg-1.int8.onnx',
            ),
            tokens: '$modelDir${sep}tokens.txt',
            numThreads: threads.clamp(2, 4),
            debug: false,
          ),
          enableEndpoint: true,
          rule1MinTrailingSilence: 2.0,
          rule2MinTrailingSilence: 0.8,
          rule3MinUtteranceLength: 18,
        );
        _onlineRec = sherpa_onnx.OnlineRecognizer(cfg);
        _onlineStream = _onlineRec!.createStream();
      } else {
        throw Exception('지원하지 않는 실시간 엔진입니다: $engineName');
      }
      _mainPort.send(const <String, dynamic>{'type': 'ready'});
    } catch (e) {
      dispose();
      _mainPort.send(<String, dynamic>{
        'type': 'error',
        'message': '실시간 음성 엔진 초기화 실패: $e',
      });
    }
  }

  void start() {
    paused = false;
    reset();
  }

  void reset() {
    _committed.clear();
    _activeText = '';
    _lastEmitted = '';
    _activeBuffer.clear();
    _vadCarry.clear();
    _samplesSinceDecode = 0;
    _silenceSamples = 0;
    _hasSpeechInBuffer = false;
    _lastDecodeAt = DateTime.fromMillisecondsSinceEpoch(0);
    _vad?.reset();
    final online = _onlineRec;
    final stream = _onlineStream;
    if (online != null && stream != null) {
      online.reset(stream);
    }
  }

  void pushAudio(Float32List samples) {
    if (paused || samples.isEmpty) return;
    if (_engineName == WindowsSttEngine.zipformerStreaming.name) {
      _pushOnline(samples);
    } else {
      _pushSenseVoice(samples);
    }
  }

  void _pushOnline(Float32List samples) {
    final rec = _onlineRec;
    final stream = _onlineStream;
    if (rec == null || stream == null) return;
    stream.acceptWaveform(samples: samples, sampleRate: _sampleRate);
    while (rec.isReady(stream)) {
      rec.decode(stream);
    }
    final text = WindowsRealtimeSttService.cleanRealtimeText(
      rec.getResult(stream).text,
    );
    _activeText = text;
    if (rec.isEndpoint(stream)) {
      if (text.isNotEmpty) _committed.add(text);
      _activeText = '';
      rec.reset(stream);
    }
    _emitIfChanged();
  }

  void _pushSenseVoice(Float32List samples) {
    final rec = _offlineRec;
    if (rec == null) return;

    final vad = _vad;
    if (vad != null) {
      _vadCarry.addAll(samples);
      while (_vadCarry.length >= _vadWindow) {
        final frame = Float32List(_vadWindow);
        for (int i = 0; i < _vadWindow; i++) {
          frame[i] = _vadCarry[i];
        }
        _vadCarry.removeRange(0, _vadWindow);
        vad.acceptWaveform(frame);
      }

      // Commit any finished speech segments produced by Silero VAD.
      bool poppedAny = false;
      while (!vad.isEmpty()) {
        final seg = vad.front();
        vad.pop();
        poppedAny = true;
        if (seg.samples.length >= 2400) {
          final text = _decodeOffline(seg.samples);
          if (text.isNotEmpty) _committed.add(text);
        }
      }
      if (poppedAny) {
        _activeBuffer.clear();
        _activeText = '';
        _samplesSinceDecode = 0;
        _hasSpeechInBuffer = false;
        _emitIfChanged();
      }

      if (vad.isDetected()) {
        _hasSpeechInBuffer = true;
        _activeBuffer.addAll(samples);
        _samplesSinceDecode += samples.length;
        if (_activeBuffer.length > _maxSegmentSamples) {
          final text = _decodeOffline(Float32List.fromList(_activeBuffer));
          if (text.isNotEmpty) _committed.add(text);
          _activeBuffer.clear();
          _activeText = '';
          _samplesSinceDecode = 0;
          _hasSpeechInBuffer = false;
          _emitIfChanged();
        } else {
          _maybePartialDecode();
        }
      } else {
        // Keep trailing samples gently only while speech hasn't flushed yet.
        if (_hasSpeechInBuffer) {
          _activeBuffer.addAll(samples);
          _samplesSinceDecode += samples.length;
        }
      }
      return;
    }

    // Energy-based VAD fallback when Silero VAD file is unavailable.
    final rms = WindowsRealtimeSttService.computeRms(samples);
    if (rms >= _fallbackSpeechRms) {
      _hasSpeechInBuffer = true;
      _silenceSamples = 0;
      _activeBuffer.addAll(samples);
      _samplesSinceDecode += samples.length;
    } else if (_hasSpeechInBuffer) {
      _activeBuffer.addAll(samples);
      _silenceSamples += samples.length;
      _samplesSinceDecode += samples.length;
      if (_silenceSamples >= _fallbackSilenceCommitSamples) {
        final text = _decodeOffline(Float32List.fromList(_activeBuffer));
        if (text.isNotEmpty) _committed.add(text);
        _activeBuffer.clear();
        _activeText = '';
        _samplesSinceDecode = 0;
        _silenceSamples = 0;
        _hasSpeechInBuffer = false;
        _emitIfChanged();
        return;
      }
    }

    if (_hasSpeechInBuffer && _activeBuffer.length >= _maxSegmentSamples) {
      final text = _decodeOffline(Float32List.fromList(_activeBuffer));
      if (text.isNotEmpty) _committed.add(text);
      _activeBuffer.clear();
      _activeText = '';
      _samplesSinceDecode = 0;
      _silenceSamples = 0;
      _hasSpeechInBuffer = false;
      _emitIfChanged();
      return;
    }

    if (_hasSpeechInBuffer) {
      _maybePartialDecode();
    }
  }

  void _maybePartialDecode() {
    if (_activeBuffer.length < _minPartialSamples ||
        _samplesSinceDecode < _partialStepSamples) {
      return;
    }
    final now = DateTime.now();
    if (now.difference(_lastDecodeAt).inMilliseconds < _partialIntervalMs) {
      return;
    }
    _lastDecodeAt = now;
    _samplesSinceDecode = 0;
    final partial = _decodeOffline(Float32List.fromList(_activeBuffer));
    if (partial.isNotEmpty) {
      _activeText = partial;
      _emitIfChanged();
    }
  }

  String _decodeOffline(Float32List rawSamples) {
    final rec = _offlineRec;
    if (rec == null || rawSamples.length < 1600) return '';
    final normalized = WindowsRealtimeSttService.normalizePcmSamples(rawSamples);
    final stream = rec.createStream();
    try {
      stream.acceptWaveform(samples: normalized, sampleRate: _sampleRate);
      rec.decode(stream);
      final raw = rec.getResult(stream).text;
      return WindowsRealtimeSttService.cleanRealtimeText(raw);
    } finally {
      stream.free();
    }
  }

  void flush(int seq) {
    if (_engineName == WindowsSttEngine.zipformerStreaming.name) {
      final rec = _onlineRec;
      final stream = _onlineStream;
      if (rec != null && stream != null) {
        // Feed 0.4s trailing zeros so the transducer emits final trailing syllables.
        stream.acceptWaveform(
          samples: Float32List(6400),
          sampleRate: _sampleRate,
        );
        stream.inputFinished();
        while (rec.isReady(stream)) {
          rec.decode(stream);
        }
        final tail = WindowsRealtimeSttService.cleanRealtimeText(
          rec.getResult(stream).text,
        );
        if (tail.isNotEmpty) _committed.add(tail);
        _activeText = '';
        rec.reset(stream);
      }
    } else {
      final vad = _vad;
      bool committedFromVad = false;
      if (vad != null) {
        vad.flush();
        while (!vad.isEmpty()) {
          final seg = vad.front();
          vad.pop();
          committedFromVad = true;
          if (seg.samples.length >= 1600) {
            final text = _decodeOffline(seg.samples);
            if (text.isNotEmpty) _committed.add(text);
          }
        }
        vad.reset();
      }
      if (!committedFromVad && _activeBuffer.length >= 2400) {
        final buf = Float32List.fromList(_activeBuffer);
        if (WindowsRealtimeSttService.computeRms(buf) >= 0.006) {
          final tail = _decodeOffline(buf);
          if (tail.isNotEmpty) _committed.add(tail);
        }
      }
      _activeBuffer.clear();
      _vadCarry.clear();
      _activeText = '';
      _hasSpeechInBuffer = false;
    }

    final combined =
        WindowsRealtimeSttService.combineSegments(_committed, _activeText);
    _lastEmitted = combined;
    _mainPort.send(<String, dynamic>{
      'type': 'flushed',
      'seq': seq,
      'text': combined,
    });
  }

  void _emitIfChanged() {
    final combined =
        WindowsRealtimeSttService.combineSegments(_committed, _activeText);
    if (combined == _lastEmitted || combined.isEmpty) return;
    _lastEmitted = combined;
    _mainPort.send(<String, dynamic>{
      'type': 'transcript',
      'text': combined,
    });
  }

  void dispose() {
    _vad?.free();
    _vad = null;
    _onlineStream?.free();
    _onlineStream = null;
    _onlineRec?.free();
    _onlineRec = null;
    _offlineRec?.free();
    _offlineRec = null;
  }
}
