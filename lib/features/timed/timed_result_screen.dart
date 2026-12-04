import 'package:material_ui/material_ui.dart';
import '../../core/services/karaoke_engine.dart';
import '../../core/state/app_controller.dart';
import 'timed_screen.dart';

class TimedResultScreen extends StatefulWidget {
  final AppController controller;
  final PassageGradeReport report;

  const TimedResultScreen({
    super.key,
    required this.controller,
    required this.report,
  });

  @override
  State<TimedResultScreen> createState() => _TimedResultScreenState();
}

class _TimedResultScreenState extends State<TimedResultScreen> {
  bool _wrongOnly = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final r = widget.report;
    final pct = (r.overallAccuracy * 100).round();
    final items = _wrongOnly
        ? r.results.where((x) => !x.passed).toList()
        : r.results;

    return Scaffold(
      appBar: AppBar(title: const Text('완주 일괄 채점 결과')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '전체 정확도 $pct%',
                                style: Theme.of(context)
                                    .textTheme
                                    .headlineSmall
                                    ?.copyWith(
                                      fontWeight: FontWeight.w800,
                                      color: cs.primary,
                                    ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '통과 ${r.passedCount} / ${r.results.length}구절 · 소요 ${r.elapsedSeconds}초',
                              ),
                            ],
                          ),
                        ),
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment(value: false, label: Text('전체')),
                            ButtonSegment(value: true, label: Text('보완 필요')),
                          ],
                          selected: {_wrongOnly},
                          onSelectionChanged: (set) =>
                              setState(() => _wrongOnly = set.first),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: items.isEmpty
                      ? const Center(child: Text('보완이 필요한 구절이 없습니다! 🎉'))
                      : ListView.separated(
                          itemCount: items.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, i) {
                            final item = items[i];
                            final vPct = (item.accuracy * 100).round();
                            return Card(
                              child: ListTile(
                                title: Row(
                                  children: [
                                    Text(
                                      item.verse.label,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w800),
                                    ),
                                    const Spacer(),
                                    Chip(
                                      label: Text(
                                        item.passed ? '통과 $vPct%' : '보완 $vPct%',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          color: item.passed
                                              ? cs.primary
                                              : cs.error,
                                        ),
                                      ),
                                      visualDensity: VisualDensity.compact,
                                    ),
                                  ],
                                ),
                                subtitle: Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(item.verse.text),
                                ),
                              ),
                            );
                          },
                        ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('홈으로'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        icon: const Icon(Icons.replay_rounded),
                        label: const Text('다시 완주 도전'),
                        onPressed: () {
                          Navigator.of(context).pushReplacement(
                            MaterialPageRoute(
                              builder: (_) =>
                                  TimedScreen(controller: widget.controller),
                            ),
                          );
                        },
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
