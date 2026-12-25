import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../core/models/bible_book.dart';
import '../../core/services/blank_engine.dart';
import '../../core/services/karaoke_engine.dart';
import '../../core/services/speech_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_theme.dart';

class MemorizeScreen extends StatefulWidget {
  final AppController controller;
  final List<VerseEntry>? overrideVerses;
  final String? titleOverride;

  const MemorizeScreen({
    super.key,
    required this.controller,
    this.overrideVerses,
    this.titleOverride,
  });

  @override
  State<MemorizeScreen> createState() => _MemorizeScreenState();
}

class _MemorizeScreenState extends State<MemorizeScreen> {
  final SpeechService _speech = SpeechService();
  int _idx = 0;
  bool _revealAll = false;
  bool _showChoseong = false;
  final Set<int> _revealedWords = {};
  bool _listening = false;
  bool _processing = false;
  String _statusMsg = '';
  double? _downloadProgress;
  String _spoken = '';
  VerseGradeResult? _lastResult;
  late int _blankLevel;

  List<VerseEntry> get _verses =>
      widget.overrideVerses ?? widget.controller.selectedVerses;

  String _bookKeyFor(VerseEntry v) =>
      v.bookKey.isNotEmpty ? v.bookKey : widget.controller.currentBook.key;

  @override
  void initState() {
    super.initState();
    _blankLevel = widget.controller.settings.blankLevel;
  }

  @override
  void dispose() {
    _speech.cancel();
    _speech.dispose();
    super.dispose();
  }

  void _goTo(int nextIdx) {
    if (nextIdx < 0 || nextIdx >= _verses.length || _processing) return;
    _speech.stop();
    setState(() {
      _idx = nextIdx;
      _revealAll = false;
      _revealedWords.clear();
      _listening = false;
      _statusMsg = '';
      _downloadProgress = null;
      _spoken = '';
      _lastResult = null;
    });
  }

  void _setBlankLevel(int lv) {
    setState(() {
      _blankLevel = lv;
      _revealedWords.clear();
      _revealAll = false;
    });
    final s = widget.controller.settings;
    widget.controller.updateSettings(s.copyWith(blankLevel: lv));
  }

  Future<void> _showVersePicker() async {
    if (_verses.length <= 1 || _processing) return;
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final success = AppTheme.successColor(Theme.of(ctx).brightness);
        return DraggableScrollableSheet(
          initialChildSize: 0.6,
          minChildSize: 0.35,
          maxChildSize: 0.9,
          expand: false,
          builder: (_, scrollCtrl) {
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                  child: Row(
                    children: [
                      Text(
                        '구절 바로 이동 (${_verses.length}구절)',
                        style: Theme.of(ctx)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    controller: scrollCtrl,
                    itemCount: _verses.length,
                    itemBuilder: (_, i) {
                      final v = _verses[i];
                      final bk = _bookKeyFor(v);
                      final best = widget.controller.bestAccuracyFor(
                        bk,
                        v.verseNum,
                      );
                      final starred =
                          widget.controller.isBookmarked(bk, v.verseNum);
                      final isCurrent = i == _idx;
                      return ListTile(
                        selected: isCurrent,
                        leading: CircleAvatar(
                          radius: 15,
                          backgroundColor: isCurrent
                              ? cs.primary
                              : cs.surfaceContainerHighest,
                          child: Text(
                            '${i + 1}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: isCurrent
                                  ? cs.onPrimary
                                  : cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                        title: Text(
                          v.label,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          v.text,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (best != null)
                              Container(
                                margin: const EdgeInsets.only(right: 6),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: (best >=
                                              AppController.masteryThresholdPct
                                          ? success
                                          : cs.outline)
                                      .withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '$best%',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color:
                                        best >= AppController.masteryThresholdPct
                                            ? success
                                            : cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            if (starred)
                              const Icon(Icons.star_rounded,
                                  size: 18, color: Colors.amber),
                          ],
                        ),
                        onTap: () => Navigator.of(ctx).pop(i),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
    if (picked != null && picked != _idx && mounted) {
      _goTo(picked);
    }
  }

  Future<void> _toggleMic() async {
    if (_processing) return;
    final cur = _verses[_idx];
    final bk = _bookKeyFor(cur);

    if (_listening) {
      setState(() {
        _listening = false;
        _processing = _speech.isBatchWhisper;
      });
      final text = await _speech.stopAndTranscribe(
        onStatus: (p, msg) {
          if (!mounted) return;
          setState(() {
            _downloadProgress = p;
            _statusMsg = msg;
          });
        },
      );
      if (!mounted) return;
      final finalText = text.isNotEmpty ? text : _spoken;
      VerseGradeResult? grade;
      if (finalText.isNotEmpty) {
        final report =
            KaraokeEngine.gradePassage([cur], finalText, elapsedSeconds: 0);
        if (report.results.isNotEmpty) {
          grade = report.results.first;
          await widget.controller
              .recordVerseAccuracy(bk, cur.verseNum, grade.accuracy);
        }
      }
      if (!mounted) return;
      setState(() {
        _processing = false;
        _downloadProgress = null;
        if (finalText.isEmpty && _statusMsg.isEmpty) {
          _statusMsg = '인식된 음성이 없습니다. 다시 시도해 주세요.';
        } else if (finalText.isNotEmpty) {
          _statusMsg = '';
        }
        _spoken = finalText;
        _lastResult = grade;
        if (grade != null && grade.accuracy >= 0.78) {
          _revealAll = true;
        }
      });
      return;
    }

    setState(() {
      _spoken = '';
      _lastResult = null;
      _statusMsg = _speech.isBatchWhisper ? '로컬 Whisper 준비 중…' : '';
      _downloadProgress = null;
    });
    try {
      final ok = await _speech.startListening(
        onStatus: (p, msg) {
          if (!mounted) return;
          setState(() {
            _downloadProgress = p;
            _statusMsg = msg;
          });
        },
        onResult: (text, isFinal) {
          if (!mounted) return;
          final report =
              KaraokeEngine.gradePassage([cur], text, elapsedSeconds: 0);
          final grade =
              report.results.isNotEmpty ? report.results.first : null;
          if (isFinal && grade != null) {
            widget.controller
                .recordVerseAccuracy(bk, cur.verseNum, grade.accuracy);
          }
          setState(() {
            _spoken = text;
            _lastResult = grade;
            if (grade != null && grade.accuracy >= 0.78) {
              _revealAll = true;
            }
            if (isFinal) _listening = false;
          });
        },
      );
      if (!mounted) return;
      if (!ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _statusMsg.isNotEmpty
                  ? _statusMsg
                  : '이 기기에서 마이크 음성 인식을 시작할 수 없습니다.',
            ),
          ),
        );
        return;
      }
      setState(() {
        _listening = true;
        _downloadProgress = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _listening = false;
        _downloadProgress = null;
        _statusMsg = '음성 준비 오류: $e';
      });
    }
  }

  String _blankDisplay(String word) {
    if (_showChoseong) {
      final ch = BlankEngine.extractChoseong(word);
      if (ch.isNotEmpty) return ch;
    }
    return '_' * word.length.clamp(2, 6);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final success = AppTheme.successColor(theme.brightness);
    final book = widget.controller.currentBook;
    if (_verses.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.titleOverride ?? book.name)),
        body: const Center(child: Text('선택한 범위에 구절이 없습니다.')),
      );
    }
    final cur = _verses[_idx.clamp(0, _verses.length - 1)];
    final curBookKey = _bookKeyFor(cur);
    final words = BlankEngine.splitWords(cur.text);
    final blanks = BlankEngine.pickBlankIndices(
      words,
      _blankLevel,
      seedOffset: cur.verseNum,
    );
    final bookmarked = widget.controller.isBookmarked(curBookKey, cur.verseNum);
    final bestPct = widget.controller.bestAccuracyFor(curBookKey, cur.verseNum);
    final lastAcc = _lastResult?.accuracy;
    final showGradeOverlay = _lastResult != null && !_listening && !_processing;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
          if (_idx > 0 && !_processing) _goTo(_idx - 1);
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight): () {
          if (_idx < _verses.length - 1 && !_processing) _goTo(_idx + 1);
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            title: Text(
              widget.titleOverride != null
                  ? '${widget.titleOverride} (${_idx + 1}/${_verses.length})'
                  : '${cur.label} (${_idx + 1}/${_verses.length})',
            ),
            actions: [
              if (_verses.length > 1)
                IconButton(
                  tooltip: '구절 목록에서 이동',
                  onPressed: _processing ? null : _showVersePicker,
                  icon: const Icon(Icons.format_list_numbered_rounded),
                ),
              IconButton(
                tooltip: bookmarked ? '북마크 해제' : '북마크 저장',
                onPressed: () async {
                  await widget.controller
                      .toggleBookmark(curBookKey, cur.verseNum);
                  if (mounted) setState(() {});
                },
                icon: Icon(
                  bookmarked ? Icons.star_rounded : Icons.star_border_rounded,
                  color: bookmarked ? Colors.amber : null,
                ),
              ),
            ],
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    LinearProgressIndicator(
                      value: (_idx + 1) / _verses.length,
                      borderRadius: BorderRadius.circular(999),
                      minHeight: 7,
                    ),
                    const SizedBox(height: 12),
                    Expanded(
                      child: Card(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(22),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Chip(
                                    label: Text(
                                      cur.label,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w800),
                                    ),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  if (bestPct != null)
                                    Chip(
                                      label: Text(
                                        '최고 $bestPct%',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w800,
                                          color: bestPct >=
                                                  AppController
                                                      .masteryThresholdPct
                                              ? success
                                              : cs.onSurfaceVariant,
                                        ),
                                      ),
                                      visualDensity: VisualDensity.compact,
                                    ),
                                  FilterChip(
                                    label: const Text('초성 힌트'),
                                    selected: _showChoseong,
                                    onSelected: (v) =>
                                        setState(() => _showChoseong = v),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  TextButton.icon(
                                    onPressed: () => setState(
                                        () => _revealAll = !_revealAll),
                                    icon: Icon(_revealAll
                                        ? Icons.visibility_off_rounded
                                        : Icons.visibility_rounded),
                                    label: Text(_revealAll ? '빈칸 가리기' : '정답 보기'),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (int lv = 1; lv <= 5; lv++)
                                    ChoiceChip(
                                      label: Text('Lv.$lv'),
                                      selected: _blankLevel == lv,
                                      visualDensity: VisualDensity.compact,
                                      onSelected: (_) => _setBlankLevel(lv),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 18),
                              Wrap(
                                spacing: 8,
                                runSpacing: 12,
                                children: [
                                  for (int i = 0; i < words.length; i++)
                                    if (words[i] == '/')
                                      const SizedBox(
                                          width: double.infinity, height: 4)
                                    else if (blanks.contains(i) &&
                                        !_revealAll &&
                                        !_revealedWords.contains(i) &&
                                        !showGradeOverlay)
                                      InkWell(
                                        borderRadius: BorderRadius.circular(10),
                                        onTap: () => setState(
                                            () => _revealedWords.add(i)),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 12, vertical: 6),
                                          decoration: BoxDecoration(
                                            color: cs.primaryContainer
                                                .withValues(alpha: 0.65),
                                            borderRadius:
                                                BorderRadius.circular(10),
                                            border: Border.all(
                                              color: cs.primary
                                                  .withValues(alpha: 0.45),
                                            ),
                                          ),
                                          child: Text(
                                            _blankDisplay(words[i]),
                                            style: TextStyle(
                                              fontSize: 20,
                                              fontWeight: FontWeight.w700,
                                              color: cs.primary,
                                            ),
                                          ),
                                        ),
                                      )
                                    else if (blanks.contains(i) &&
                                        !_revealAll &&
                                        !showGradeOverlay)
                                      InkWell(
                                        borderRadius: BorderRadius.circular(8),
                                        onTap: () => setState(
                                            () => _revealedWords.remove(i)),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                              vertical: 4, horizontal: 2),
                                          child: Text(
                                            words[i],
                                            style: TextStyle(
                                              fontSize: 21,
                                              height: 1.55,
                                              fontWeight: FontWeight.w800,
                                              color: cs.primary,
                                            ),
                                          ),
                                        ),
                                      )
                                    else
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                            vertical: 4),
                                        child: Text(
                                          words[i],
                                          style: TextStyle(
                                            fontSize: 21,
                                            height: 1.55,
                                            fontWeight: showGradeOverlay
                                                ? FontWeight.w700
                                                : (blanks.contains(i)
                                                    ? FontWeight.w800
                                                    : FontWeight.w500),
                                            color: showGradeOverlay
                                                ? (_lastResult!.isWordMatched(i)
                                                    ? success
                                                    : cs.error)
                                                : (blanks.contains(i)
                                                    ? cs.primary
                                                    : cs.onSurface),
                                            decoration: showGradeOverlay &&
                                                    !_lastResult!
                                                        .isWordMatched(i)
                                                ? TextDecoration.underline
                                                : null,
                                            decorationColor: cs.error,
                                          ),
                                        ),
                                      ),
                                ],
                              ),
                              if (showGradeOverlay) ...[
                                const SizedBox(height: 14),
                                Text(
                                  '녹색: 일치 (${_lastResult!.matchedWords}단어) · 빨간 밑줄: 보완 필요 (${_lastResult!.totalWords - _lastResult!.matchedWords}단어)',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (_spoken.isNotEmpty ||
                        _listening ||
                        _processing ||
                        _statusMsg.isNotEmpty)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color:
                              cs.surfaceContainerHighest.withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                if (_processing)
                                  const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                else
                                  Icon(
                                    Icons.mic_rounded,
                                    size: 18,
                                    color: _listening ? cs.error : cs.primary,
                                  ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _statusMsg.isNotEmpty
                                        ? _statusMsg
                                        : (_spoken.isEmpty
                                            ? '말씀을 암송해 주세요…'
                                            : _spoken),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (lastAcc != null) ...[
                                  const SizedBox(width: 8),
                                  Chip(
                                    label: Text(
                                      '${(lastAcc * 100).round()}%',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        color: lastAcc >= 0.78
                                            ? success
                                            : cs.error,
                                      ),
                                    ),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ],
                              ],
                            ),
                            if (_downloadProgress != null) ...[
                              const SizedBox(height: 8),
                              LinearProgressIndicator(
                                value: _downloadProgress!.clamp(0.0, 1.0),
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ],
                          ],
                        ),
                      ),
                    Row(
                      children: [
                        OutlinedButton.icon(
                          onPressed: _idx > 0 && !_processing
                              ? () => _goTo(_idx - 1)
                              : null,
                          icon: const Icon(Icons.chevron_left_rounded),
                          label: const Text('이전'),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton.icon(
                            style: _listening
                                ? FilledButton.styleFrom(
                                    backgroundColor: cs.error)
                                : null,
                            onPressed: _processing ? null : _toggleMic,
                            icon: Icon(_listening
                                ? Icons.stop_rounded
                                : Icons.mic_rounded),
                            label: Text(
                              _processing
                                  ? '로컬 Whisper 인식 중…'
                                  : (_listening
                                      ? (_speech.isBatchWhisper
                                          ? '녹음 완료 · 채점하기'
                                          : '음성 중지')
                                      : '음성 암송 체크'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        OutlinedButton.icon(
                          onPressed: _idx < _verses.length - 1 && !_processing
                              ? () => _goTo(_idx + 1)
                              : null,
                          icon: const Icon(Icons.chevron_right_rounded),
                          label: const Text('다음'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
