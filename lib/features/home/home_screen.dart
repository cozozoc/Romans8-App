import 'package:material_ui/material_ui.dart';
import '../../core/models/bible_book.dart';
import '../../core/services/karaoke_engine.dart';
import '../../core/state/app_controller.dart';
import '../memorize/memorize_screen.dart';
import '../timed/timed_screen.dart';

class HomeScreen extends StatelessWidget {
  final AppController controller;

  const HomeScreen({super.key, required this.controller});

  String _formatClock(int totalSec) {
    final mm = (totalSec ~/ 60).toString().padLeft(2, '0');
    final ss = (totalSec % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final theme = Theme.of(context);
        final cs = theme.colorScheme;
        final book = controller.currentBook;
        final s = controller.settings;
        final verses = controller.selectedVerses;
        final totalSec = s.timedTotalSeconds;
        final totalSyl = verses.fold<int>(
          0,
          (sum, v) => sum + KaraokeEngine.countSyllables(v.text),
        );
        final avgSec =
            verses.isEmpty ? '0.0' : (totalSec / verses.length).toStringAsFixed(1);
        final sylPerSec =
            totalSec > 0 ? (totalSyl / totalSec).toStringAsFixed(1) : '0.0';

        return Scaffold(
          appBar: AppBar(
            title: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: cs.primary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  child: Icon(Icons.menu_book_rounded,
                      size: 20, color: cs.onPrimary),
                ),
                const SizedBox(width: 10),
                const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('말씀암송',
                        style: TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w800)),
                    Text('Android · iOS · Windows Native',
                        style: TextStyle(fontSize: 11)),
                  ],
                ),
              ],
            ),
            actions: [
              IconButton(
                tooltip: s.darkMode ? '라이트 모드' : '다크 모드',
                onPressed: controller.toggleDarkMode,
                icon: Icon(s.darkMode
                    ? Icons.light_mode_rounded
                    : Icons.dark_mode_rounded),
              ),
              const SizedBox(width: 6),
            ],
          ),
          body: !controller.ready
              ? const Center(child: CircularProgressIndicator())
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 820),
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 36),
                      children: [
                        // 1. 본문 & 범위 카드
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(18),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(Icons.auto_stories_rounded,
                                        size: 20, color: cs.primary),
                                    const SizedBox(width: 8),
                                    Text('암송 본문 및 범위',
                                        style: theme.textTheme.titleMedium
                                            ?.copyWith(
                                                fontWeight: FontWeight.w800)),
                                    const Spacer(),
                                    Chip(
                                      label: Text(
                                        '${verses.length}${book.itemUnit}',
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 12),
                                      ),
                                      visualDensity: VisualDensity.compact,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                DropdownButtonFormField<String>(
                                  initialValue: book.key,
                                  isExpanded: true,
                                  decoration: InputDecoration(
                                    labelText: '본문 선택 (총 ${controller.books.length}권)',
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                  items: controller.books
                                      .map((b) => DropdownMenuItem(
                                            value: b.key,
                                            child: Text(
                                              '${b.name} (${b.verses.length}${b.itemUnit})',
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ))
                                      .toList(),
                                  onChanged: (v) {
                                    if (v != null) controller.selectBook(v);
                                  },
                                ),
                                const SizedBox(height: 12),
                                Row(
                                  children: [
                                    Expanded(
                                      child: DropdownButtonFormField<int>(
                                        initialValue: s.startVerse,
                                        decoration: InputDecoration(
                                          labelText: '시작 ${book.itemUnit}',
                                          border: OutlineInputBorder(
                                            borderRadius:
                                                BorderRadius.circular(12),
                                          ),
                                        ),
                                        items: [
                                          for (int v = book.startVerse;
                                              v <= book.endVerse;
                                              v++)
                                            DropdownMenuItem(
                                              value: v,
                                              child: Text('$v${book.itemUnit}'),
                                            ),
                                        ],
                                        onChanged: (v) {
                                          if (v == null) return;
                                          final ev = s.endVerse < v
                                              ? v
                                              : s.endVerse;
                                          controller.updateSettings(
                                              s.copyWith(
                                                  startVerse: v, endVerse: ev));
                                        },
                                      ),
                                    ),
                                    const Padding(
                                      padding:
                                          EdgeInsets.symmetric(horizontal: 10),
                                      child: Text('~',
                                          style: TextStyle(
                                              fontSize: 18,
                                              fontWeight: FontWeight.bold)),
                                    ),
                                    Expanded(
                                      child: DropdownButtonFormField<int>(
                                        initialValue: s.endVerse,
                                        decoration: InputDecoration(
                                          labelText: '끝 ${book.itemUnit}',
                                          border: OutlineInputBorder(
                                            borderRadius:
                                                BorderRadius.circular(12),
                                          ),
                                        ),
                                        items: [
                                          for (int v = s.startVerse;
                                              v <= book.endVerse;
                                              v++)
                                            DropdownMenuItem(
                                              value: v,
                                              child: Text('$v${book.itemUnit}'),
                                            ),
                                        ],
                                        onChanged: (v) {
                                          if (v == null) return;
                                          controller.updateSettings(
                                              s.copyWith(endVerse: v));
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 14),
                                Text('빈칸 난이도 (Lv.${s.blankLevel} · ${s.blankLevel * 20}%)',
                                    style: theme.textTheme.labelLarge
                                        ?.copyWith(fontWeight: FontWeight.w700)),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    for (int lv = 1; lv <= 5; lv++)
                                      ChoiceChip(
                                        label: Text('Lv.$lv'),
                                        selected: s.blankLevel == lv,
                                        onSelected: (_) => controller
                                            .updateSettings(
                                                s.copyWith(blankLevel: lv)),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 16),
                                SizedBox(
                                  width: double.infinity,
                                  child: FilledButton.icon(
                                    icon: const Icon(Icons.play_arrow_rounded),
                                    label: const Text('빈칸 · 음성 암송 시작'),
                                    onPressed: verses.isEmpty
                                        ? null
                                        : () {
                                            Navigator.of(context).push(
                                              MaterialPageRoute(
                                                builder: (_) => MemorizeScreen(
                                                    controller: controller),
                                              ),
                                            );
                                          },
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),

                        // 2. 시간 제한 완주 암송 (노래방 + 전체 누적 보기) 카드
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(18),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(Icons.timer_rounded,
                                        size: 20, color: cs.primary),
                                    const SizedBox(width: 8),
                                    Text('시간 제한 완주 암송',
                                        style: theme.textTheme.titleMedium
                                            ?.copyWith(
                                                fontWeight: FontWeight.w800)),
                                    const Spacer(),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: cs.primaryContainer,
                                        borderRadius:
                                            BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        '노래방 · 일괄 채점',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w800,
                                          color: cs.onPrimaryContainer,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    for (final sec in [300, 360, 420, 480])
                                      ChoiceChip(
                                        label: Text(sec == 360
                                            ? '6분 (기본)'
                                            : '${sec ~/ 60}분'),
                                        selected: totalSec == sec,
                                        onSelected: (_) =>
                                            controller.updateSettings(
                                          s.copyWith(
                                            timedMinutes: sec ~/ 60,
                                            timedSeconds: sec % 60,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 14),
                                Text('본문 표시',
                                    style: theme.textTheme.labelLarge
                                        ?.copyWith(fontWeight: FontWeight.w700)),
                                const SizedBox(height: 6),
                                SegmentedButton<TimedDisplayMode>(
                                  segments: const [
                                    ButtonSegment(
                                      value: TimedDisplayMode.full,
                                      label: Text('가사 전체 보기'),
                                    ),
                                    ButtonSegment(
                                      value: TimedDisplayMode.blanks,
                                      label: Text('빈칸 난이도 적용'),
                                    ),
                                  ],
                                  selected: {s.timedDisplayMode},
                                  onSelectionChanged: (set) => controller
                                      .updateSettings(s.copyWith(
                                          timedDisplayMode: set.first)),
                                ),
                                const SizedBox(height: 12),
                                Text('화면 방식',
                                    style: theme.textTheme.labelLarge
                                        ?.copyWith(fontWeight: FontWeight.w700)),
                                const SizedBox(height: 6),
                                SegmentedButton<TimedViewMode>(
                                  segments: const [
                                    ButtonSegment(
                                      value: TimedViewMode.single,
                                      label: Text('한 절씩 보기'),
                                    ),
                                    ButtonSegment(
                                      value: TimedViewMode.cumulative,
                                      label: Text('전체 누적 보기'),
                                    ),
                                  ],
                                  selected: {s.timedViewMode},
                                  onSelectionChanged: (set) => controller
                                      .updateSettings(
                                          s.copyWith(timedViewMode: set.first)),
                                ),
                                const SizedBox(height: 12),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 10),
                                  decoration: BoxDecoration(
                                    color: cs.surfaceContainerHighest
                                        .withValues(alpha: 0.55),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    '총 ${verses.length}${book.itemUnit} · 목표 ${_formatClock(totalSec)} · ${book.itemUnit}당 평균 $avgSec초 · 초당 약 $sylPerSec음절',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 14),
                                SizedBox(
                                  width: double.infinity,
                                  child: FilledButton.icon(
                                    icon: const Icon(Icons.mic_rounded),
                                    label: Text(
                                        '시간 제한 완주 시작 (${_formatClock(totalSec)})'),
                                    onPressed: verses.isEmpty
                                        ? null
                                        : () {
                                            Navigator.of(context).push(
                                              MaterialPageRoute(
                                                builder: (_) => TimedScreen(
                                                    controller: controller),
                                              ),
                                            );
                                          },
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
        );
      },
    );
  }
}
