import 'package:material_ui/material_ui.dart';
import '../../core/models/bible_book.dart';
import '../../core/services/blank_engine.dart';
import '../../core/services/karaoke_engine.dart';
import '../../core/services/speech_service.dart';
import '../../core/state/app_controller.dart';

class MemorizeScreen extends StatefulWidget {
  final AppController controller;

  const MemorizeScreen({super.key, required this.controller});

  @override
  State<MemorizeScreen> createState() => _MemorizeScreenState();
}

class _MemorizeScreenState extends State<MemorizeScreen> {
  final SpeechService _speech = SpeechService();
  int _idx = 0;
  bool _revealAll = false;
  final Set<int> _revealedWords = {};
  bool _listening = false;
  bool _processing = false;
  String _statusMsg = '';
  double? _downloadProgress;
  String _spoken = '';
  double? _lastAccuracy;

  List<VerseEntry> get _verses => widget.controller.selectedVerses;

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
      _lastAccuracy = null;
    });
  }

  Future<void> _toggleMic() async {
    if (_processing) return;
    final cur = _verses[_idx];

    if (_listening) {
      setState(() {
        _listening = false;
        _processing = _speech.isBatchWhisper;
      });
      final text = await _speech.stopAndTranscribe(
        promptHint: cur.text,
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
      double? acc;
      if (finalText.isNotEmpty) {
        final report =
            KaraokeEngine.gradePassage([cur], finalText, elapsedSeconds: 0);
        acc = report.results.isNotEmpty ? report.results.first.accuracy : 0.0;
      }
      setState(() {
        _processing = false;
        _downloadProgress = null;
        _statusMsg = finalText.isEmpty ? '인식된 음성이 없습니다. 다시 시도해 주세요.' : '';
        _spoken = finalText;
        _lastAccuracy = acc;
        if (acc != null && acc >= 0.78) {
          _revealAll = true;
        }
      });
      return;
    }

    setState(() {
      _spoken = '';
      _lastAccuracy = null;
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
          final acc =
              report.results.isNotEmpty ? report.results.first.accuracy : 0.0;
          setState(() {
            _spoken = text;
            _lastAccuracy = acc;
            if (acc >= 0.78) {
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final book = widget.controller.currentBook;
    final s = widget.controller.settings;
    if (_verses.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(book.name)),
        body: const Center(child: Text('선택한 범위에 구절이 없습니다.')),
      );
    }
    final cur = _verses[_idx];
    final words = BlankEngine.splitWords(cur.text);
    final blanks = BlankEngine.pickBlankIndices(
      words,
      s.blankLevel,
      seedOffset: cur.verseNum,
    );
    final bookmarked = widget.controller.isBookmarked(book.key, cur.verseNum);

    return Scaffold(
      appBar: AppBar(
        title: Text('${cur.label} (${_idx + 1}/${_verses.length})'),
        actions: [
          IconButton(
            tooltip: bookmarked ? '북마크 해제' : '북마크 저장',
            onPressed: () async {
              await widget.controller.toggleBookmark(book.key, cur.verseNum);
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
                const SizedBox(height: 14),
                Expanded(
                  child: Card(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(22),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Chip(
                                label: Text(cur.label,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w800)),
                                visualDensity: VisualDensity.compact,
                              ),
                              const SizedBox(width: 8),
                              Chip(
                                label: Text('Lv.${s.blankLevel}'),
                                visualDensity: VisualDensity.compact,
                              ),
                              const Spacer(),
                              TextButton.icon(
                                onPressed: () =>
                                    setState(() => _revealAll = !_revealAll),
                                icon: Icon(_revealAll
                                    ? Icons.visibility_off_rounded
                                    : Icons.visibility_rounded),
                                label: Text(_revealAll ? '빈칸 가리기' : '정답 보기'),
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
                                  const SizedBox(width: double.infinity, height: 4)
                                else if (blanks.contains(i) &&
                                    !_revealAll &&
                                    !_revealedWords.contains(i))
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
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                            color: cs.primary
                                                .withValues(alpha: 0.45)),
                                      ),
                                      child: Text(
                                        '_' * words[i].length.clamp(2, 6),
                                        style: TextStyle(
                                          fontSize: 20,
                                          fontWeight: FontWeight.w700,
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
                                        fontWeight: blanks.contains(i)
                                            ? FontWeight.w800
                                            : FontWeight.w500,
                                        color: blanks.contains(i)
                                            ? cs.primary
                                            : cs.onSurface,
                                      ),
                                    ),
                                  ),
                            ],
                          ),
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
                      color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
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
                                child: CircularProgressIndicator(strokeWidth: 2),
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
                            if (_lastAccuracy != null) ...[
                              const SizedBox(width: 8),
                              Chip(
                                label: Text(
                                  '${(_lastAccuracy! * 100).round()}%',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w800),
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
                            ? FilledButton.styleFrom(backgroundColor: cs.error)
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
    );
  }
}
