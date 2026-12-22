import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:my_fitness/core/db/app_database.dart';
import 'package:my_fitness/core/theme/app_theme.dart';
import 'package:my_fitness/core/widgets/app_ui.dart';
import 'package:my_fitness/features/exercises/exercise_history.dart' show setText;
import 'package:my_fitness/features/workout/workout_math.dart';
import 'package:my_fitness/features/workout/workout_providers.dart';
import 'package:my_fitness/features/workout/workout_repository.dart';

typedef SummaryCompare = ({WorkoutView now, WorkoutView before});

/// 这次训练和上一次同样的训练；没有上一次时为 null。
final summaryCompareProvider = FutureProvider.autoDispose.family<SummaryCompare?, String>((ref, workoutId) async {
  final repo = ref.watch(workoutRepositoryProvider);
  final now = await repo.loadWorkout(workoutId);
  final before = await repo.previousSimilar(workoutId);
  return now == null || before == null ? null : (now: now, before: before);
});

/// 一个动作里最好的一组：先比重量，再比次数，按时间的比秒数。热身和没做完的不算。
WorkoutSet? topSet(ExerciseBlock b) {
  WorkoutSet? best;
  for (final s in b.sets.where((s) => s.completed && s.kind != 'warmup')) {
    if (best == null || _compare(s, best) > 0) best = s;
  }
  return best;
}

int _compare(WorkoutSet a, WorkoutSet b) {
  for (final (x, y) in [(a.weightKg ?? 0, b.weightKg ?? 0), (a.reps ?? 0, b.reps ?? 0), (a.durationSec ?? 0, b.durationSec ?? 0)]) {
    final r = x.compareTo(y);
    if (r != 0) return r;
  }
  return 0;
}

/// 最好的一组比上次多了多少：重量变了说重量，重量一样说次数，按时间的说秒数。
({String text, bool up}) topSetChange(WorkoutSet now, WorkoutSet before) {
  ({String text, bool up}) change(num d, String unit) =>
      (text: '${d > 0 ? '+' : '−'}${formatWeight(d.abs().toDouble())} $unit', up: d > 0);
  final kg = (now.weightKg ?? 0) - (before.weightKg ?? 0);
  if (kg != 0) return change(kg, 'kg');
  if (now.reps != null && before.reps != null && now.reps != before.reps) return change(now.reps! - before.reps!, '次');
  if (now.reps == null && now.durationSec != null && before.durationSec != null && now.durationSec != before.durationSec) {
    return change(now.durationSec! - before.durationSec!, '秒');
  }
  return (text: '持平', up: false);
}

/// 训练完成页的「和上次比」：总量，以及每个动作最好的一组。
class SummaryCompareCard extends ConsumerWidget {
  const SummaryCompareCard({super.key, required this.workoutId});
  final String workoutId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final data = ref.watch(summaryCompareProvider(workoutId)).value;
    if (data == null) return const SizedBox.shrink();
    final byId = ref.watch(exerciseByIdProvider);
    final now = data.now, before = data.before;
    final day = DateTime.parse(before.workout.localDate);
    final last = {for (final b in before.exercises) b.exercise.exerciseId: ?topSet(b)};

    String signed(num d, String text) => d == 0 ? '持平' : '${d > 0 ? '+' : '−'}$text';
    final dv = now.volume - before.volume;
    final ds = now.setCount - before.setCount;
    int minutes(WorkoutView v) => v.workout.endedAt == null ? 0 : v.workout.endedAt!.difference(v.workout.startedAt).inMinutes;
    final dm = minutes(now) - minutes(before);

    Widget total(String label, String value) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: AppText.caption.copyWith(color: c.text3)),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(value, style: AppText.label.copyWith(color: c.text, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle('和上次比', trailing: Text('上次 ${day.month}月${day.day}日', style: AppText.label.copyWith(color: c.text2))),
        const SizedBox(height: AppSpace.s12),
        AppCard(
          child: Column(
            children: [
              Row(
                children: [
                  total('总容量', signed(dv, dv.abs() >= 1000 ? '${(dv.abs() / 1000).toStringAsFixed(2)} 吨' : '${dv.abs().round()} kg')),
                  total('完成组数', signed(ds, '${ds.abs()} 组')),
                  total('时长', signed(dm, '${dm.abs()} 分钟')),
                ],
              ),
              const SizedBox(height: AppSpace.s12),
              const HairDivider(),
              const SizedBox(height: AppSpace.s4),
              for (final b in now.exercises)
                if (topSet(b) case final top?)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(byId[b.exercise.exerciseId]?.nameZh ?? '动作',
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.label.copyWith(color: c.text)),
                        ),
                        const SizedBox(width: AppSpace.s12),
                        Text(setText(top), style: AppText.numSmall.copyWith(color: c.text2, fontWeight: FontWeight.w500)),
                        SizedBox(
                          width: scaledForText(context, 76),
                          child: Builder(builder: (_) {
                            final prev = last[b.exercise.exerciseId];
                            final ch = prev == null ? (text: '上次没练', up: false) : topSetChange(top, prev);
                            return Text(ch.text,
                                textAlign: TextAlign.right,
                                style: AppText.label.copyWith(
                                  color: ch.up ? c.text : c.text3,
                                  fontWeight: ch.up ? FontWeight.w700 : FontWeight.w400,
                                ));
                          }),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }
}
