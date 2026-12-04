import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import '../../core/models/bible_book.dart';
import '../../core/services/blank_engine.dart';
import '../../core/services/karaoke_engine.dart';
import '../../core/services/speech_service.dart';
import '../../core/state/app_controller.dart';
import 'timed_result_screen.dart';

class TimedScreen extends StatefulWidget {
  final AppController controller;

  const TimedScreen({super.key, required this.controller});

  @override
  State<TimedScreen> createState() => _TimedScreenState();
}

class _TimedScreenState extends State<TimedScreen>
    with SingleTickerProviderStateMixin {
  final SpeechService _speech = SpeechService();
  late final Ticker _ticker;
  late final List<VerseEntry> _verses;
  late final TimedKaraokeSchedule _schedule;
  late final List<Set<int>> _blankSets;
  late final List<GlobalKey> _rowKeys;

  double _elapsedMs = 0;
  int _activeVi = 0;
  bool _finished = false;
  String _spokenTranscript = '';
  bool _micActive = false;

  @override
  void initState() {
    super.initState();
    final s = widget.controller.settings;
    _verses = widget.controller.selectedVerses;
    _schedule = KaraokeEngine.buildSchedule(
      _verses,
      s.timedTotalSeconds * 1000.0,
    );
    _blankSets = _verses.map((v) {
      if (s.timedDisplayMode != TimedDisplayMode.blanks) return <int>{};
      return BlankEngine.pickBlankIndices(
        BlankEngine.splitWords(v.text),
        s.blankLevel,
        seedOffset: v.verseNum,
      );
    }).toList();
    _rowKeys = List.generate(_verses.length, (_) => GlobalKey());

    _ticker = createTicker(_onTick)..start();
    _startMicLoop();
  }

  Future<void> _startMicLoop() async {
    final ok = await _speech.startListening(
      onResult: (text, _) {
        if (!mounted || _finished) return;
        setState(() => _spokenTranscript = text);
      },
    );
    if (mounted) setState(() => _micActive = ok);
  }

  void _onTick(Duration elapsed) {
    if (_finished) return;
    final ms = elapsed.inMilliseconds.toDouble();
    if (ms >= _schedule.totalDurationMs) {
      _finishNow();
      return;
    }

    int nextVi = _activeVi;
    while (nextVi < _schedule.verses.length - 1 &&
        ms >= _schedule.verses[nextVi].endMs) {
      nextVi++;
    }
    final changedVerse = nextVi != _activeVi;
    setState(() {
      _elapsedMs = ms;
      _activeVi = nextVi;
    });

    if (changedVerse &&
        widget.controller.settings.timedViewMode == TimedViewMode.cumulative) {
      final ctx = _rowKeys[nextVi].currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.45,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
        );
      }
    }
  }

  Future<void> _finishNow() async {
    if (_finished) return;
    _finished = true;
    _ticker.stop();
    await _speech.stop();
    if (!mounted) return;
    final report = KaraokeEngine.gradePassage(
      _verses,
      _spokenTranscript,
      elapsedSeconds: (_elapsedMs / 1000).round(),
    );
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => TimedResultScreen(
          controller: widget.controller,
          report: report,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _ticker.dispose();
    _speech.cancel();
    super.dispose();
  }

  String _fmt(int sec) {
    final mm = (sec ~/ 60).toString().padLeft(2, '0');
    final ss = (sec % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  InlineSpan _buildWordSpan(
    WordTiming wt,
    bool isBlank,
    ColorScheme cs,
  ) {
    if (wt.isSep) {
      return const TextSpan(text: '\n');
    }
    if (isBlank) {
      final sung = _elapsedMs >= wt.endMs;
      final current = !sung && _elapsedMs >= wt.startMs;
      return TextSpan(
        text: '${'_' * wt.text.length.clamp(2, 5)} ',
        style: TextStyle(
          fontWeight: FontWeight.w800,
          color: sung || current ? cs.primary : cs.outline,
          backgroundColor: current
              ? cs.primaryContainer
              : (sung ? cs.primaryContainer.withValues(alpha: 0.45) : null),
        ),
      );
    }

    return TextSpan(
      children: [
        for (final syl in wt.syllables)
          TextSpan(
            text: syl.char,
            style: TextStyle(
              fontWeight:
                  _elapsedMs >= syl.startMs ? FontWeight.w800 : FontWeight.w500,
              color: _elapsedMs >= syl.startMs
                  ? cs.primary
                  : cs.onSurfaceVariant,
              backgroundColor: (_elapsedMs >= syl.startMs &&
                      _elapsedMs < syl.endMs)
                  ? cs.primaryContainer
                  : null,
            ),
          ),
        const TextSpan(text: ' '),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = widget.controller.settings;
    final book = widget.controller.currentBook;
    final totalMs = _schedule.totalDurationMs;
    final remainSec =
        ((totalMs - _elapsedMs) / 1000).ceil().clamp(0, s.timedTotalSeconds);
    final pct = totalMs > 0 ? (_elapsedMs / totalMs).clamp(0.0, 1.0) : 0.0;
    final isCum = s.timedViewMode == TimedViewMode.cumulative;

    return Scaffold(
      appBar: AppBar(
        title: Text(
            '${book.name} · ${isCum ? "전체 누적 노래방" : "한 절씩 노래방"} (${_activeVi + 1}/${_verses.length})'),
        actions: [
          Container(
            margin: const EdgeInsets.only(right: 12),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: remainSec <= 10
                  ? cs.errorContainer
                  : (remainSec <= 30
                      ? Colors.amber.withValues(alpha: 0.25)
                      : cs.primaryContainer),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '남은 ${_fmt(remainSec)}',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                color: remainSec <= 10 ? cs.onErrorContainer : cs.primary,
              ),
            ),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                LinearProgressIndicator(
                  value: pct,
                  minHeight: 8,
                  borderRadius: BorderRadius.circular(999),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: Card(
                    child: isCum
                        ? ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: _schedule.verses.length,
                            itemBuilder: (context, vi) {
                              final vs = _schedule.verses[vi];
                              final isActive = vi == _activeVi;
                              final isDone = vi < _activeVi;
                              return Container(
                                key: _rowKeys[vi],
                                margin: const EdgeInsets.only(bottom: 10),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 10),
                                decoration: BoxDecoration(
                                  color: isActive
                                      ? cs.surfaceContainerHighest
                                          .withValues(alpha: 0.65)
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border(
                                    left: BorderSide(
                                      width: 3.5,
                                      color: isActive
                                          ? cs.primary
                                          : Colors.transparent,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.baseline,
                                  textBaseline: TextBaseline.alphabetic,
                                  children: [
                                    SizedBox(
                                      width: 42,
                                      child: Text(
                                        '${vs.verseNum}${book.itemUnit}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w800,
                                          color: isActive || isDone
                                              ? cs.primary
                                              : cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: RichText(
                                        text: TextSpan(
                                          style: const TextStyle(
                                            fontSize: 19,
                                            height: 1.7,
                                          ),
                                          children: [
                                            for (final wt in vs.words)
                                              _buildWordSpan(
                                                wt,
                                                _blankSets[vi]
                                                    .contains(wt.wordIdx),
                                                cs,
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          )
                        : Center(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Chip(
                                    label: Text(
                                      _schedule.verses[_activeVi].label,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w800),
                                    ),
                                  ),
                                  const SizedBox(height: 18),
                                  RichText(
                                    textAlign: TextAlign.center,
                                    text: TextSpan(
                                      style: const TextStyle(
                                        fontSize: 24,
                                        height: 1.75,
                                      ),
                                      children: [
                                        for (final wt
                                            in _schedule.verses[_activeVi].words)
                                          _buildWordSpan(
                                            wt,
                                            _blankSets[_activeVi]
                                                .contains(wt.wordIdx),
                                            cs,
                                          ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.mic_rounded,
                        size: 18,
                        color: _micActive ? cs.error : cs.outline,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _spokenTranscript.isEmpty
                              ? (_micActive
                                  ? '노래방 색 변화에 맞춰 끝까지 암송해 주세요…'
                                  : '마이크 없이 페이스 연습 중입니다.')
                              : _spokenTranscript,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('중단'),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _finishNow,
                        icon: const Icon(Icons.check_circle_outline_rounded),
                        label: const Text('지금 끝내고 일괄 채점하기'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
