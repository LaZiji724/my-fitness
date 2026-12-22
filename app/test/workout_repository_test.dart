import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_fitness/core/db/app_database.dart';
import 'package:my_fitness/features/plan/plan_repository.dart';
import 'package:my_fitness/features/workout/workout_math.dart';
import 'package:my_fitness/features/workout/workout_repository.dart';

void main() {
  late AppDatabase db;
  late DateTime clock;
  late WorkoutRepository repo;
  const bench = 'ex-bench';
  const squat = 'ex-squat';

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    clock = DateTime(2026, 11, 2, 18, 0);
    repo = WorkoutRepository(db, userId: () => 'u1', now: () => clock);
  });
  tearDown(() => db.close());

  /// 记录并完成一次训练：每个 (重量, 次数) 一组，全部勾选完成。
  Future<WorkoutSummary?> doWorkout(String exerciseId, List<(double, int)> sets, {int minutes = 45}) async {
    final w = await repo.startWorkout();
    final weId = await repo.addExercise(w.id, exerciseId, defaultSets: 0);
    for (final (kg, reps) in sets) {
      final id = await repo.addSet(weId);
      await repo.updateSet(id, weightKg: kg, reps: reps);
      await repo.setCompleted(id, true);
    }
    clock = clock.add(Duration(minutes: minutes));
    final summary = await repo.finishWorkout(w.id);
    clock = clock.add(const Duration(days: 2));
    return summary;
  }

  test('开始训练：重复开始返回同一个进行中的训练，并记录本地日期', () async {
    final a = await repo.startWorkout();
    final b = await repo.startWorkout();
    expect(b.id, a.id);
    expect(a.localDate, '2026-11-02');
    expect((await repo.activeWorkout())?.id, a.id);
  });

  test('加动作默认 3 组空白；加组会复制上一组的重量和次数', () async {
    final w = await repo.startWorkout();
    final weId = await repo.addExercise(w.id, bench);
    var view = (await repo.loadWorkout(w.id))!;
    expect(view.exercises.single.sets.length, 3);

    final first = view.exercises.single.sets.first;
    await repo.updateSet(first.id, weightKg: 60, reps: 10);
    await repo.removeSet(view.exercises.single.sets[1].id);
    await repo.removeSet(view.exercises.single.sets[2].id);
    await repo.addSet(weId);
    view = (await repo.loadWorkout(w.id))!;
    expect(view.exercises.single.sets.length, 2);
    expect(view.exercises.single.sets.last.weightKg, 60);
    expect(view.exercises.single.sets.last.reps, 10);
    expect(view.exercises.single.sets.last.setIndex, 1); // 被删掉的第 2、3 组不占序号
  });

  test('完成训练：只统计已完成的组，没做的组留着', () async {
    final w = await repo.startWorkout();
    final weId = await repo.addExercise(w.id, bench, defaultSets: 0);
    final s1 = await repo.addSet(weId);
    final s2 = await repo.addSet(weId);
    final s3 = await repo.addSet(weId);
    await repo.updateSet(s1, weightKg: 60, reps: 10);
    await repo.updateSet(s2, weightKg: 80, reps: 5);
    await repo.updateSet(s3, weightKg: 90, reps: 3);
    await repo.setCompleted(s1, true);
    await repo.setCompleted(s2, true);
    clock = clock.add(const Duration(minutes: 50));

    final summary = (await repo.finishWorkout(w.id))!;
    expect(summary.volume, 60 * 10 + 80 * 5);
    expect(summary.setCount, 2);
    expect(summary.duration, const Duration(minutes: 50));
    expect(await repo.activeWorkout(), isNull);
    final done = (await repo.loadWorkout(w.id))!;
    expect(done.exercises.single.sets.length, 3); // 没做的组也留着，继续训练时接着练
    expect(done.exercises.single.sets.where((s) => s.completed).length, 2);
    expect(done.workout.endedAt, isNotNull);
  });

  test('一个组都没完成：整次训练作废', () async {
    final w = await repo.startWorkout();
    await repo.addExercise(w.id, bench);
    expect(await repo.finishWorkout(w.id), isNull);
    expect(await repo.loadWorkout(w.id), isNull);
    expect(await repo.activeWorkout(), isNull);
  });

  test('上次成绩：新训练里再加同一动作，自动预填上次的重量与次数', () async {
    await doWorkout(bench, [(60, 10), (70, 8), (80, 5)]);
    final w = await repo.startWorkout();
    await repo.addExercise(w.id, bench);
    final sets = (await repo.loadWorkout(w.id))!.exercises.single.sets;
    expect(sets.map((s) => s.weightKg), [60, 70, 80]);
    expect(sets.map((s) => s.reps), [10, 8, 5]);
    expect(sets.every((s) => !s.completed), isTrue);
  });

  test('PR：第一次练不算，之后超过历史才算', () async {
    final first = await doWorkout(bench, [(80, 5)]);
    expect(first!.prs, isEmpty);
    final second = await doWorkout(bench, [(80, 5)]);
    expect(second!.prs, isEmpty);
    final third = await doWorkout(bench, [(85, 5)]);
    expect(third!.prs[bench], contains(PrKind.weight));
  });

  test('历史最佳不含当前训练；不同动作互不影响', () async {
    await doWorkout(bench, [(100, 5)]);
    await doWorkout(squat, [(140, 5)]);
    expect((await repo.bestBefore(bench)).maxWeightKg, 100);
    expect((await repo.bestBefore(squat)).maxWeightKg, 140);
    expect((await repo.bestBefore('ex-unknown')).maxWeightKg, 0);
  });

  test('放弃训练：软删除，不再是进行中', () async {
    final w = await repo.startWorkout();
    await repo.addExercise(w.id, bench);
    await repo.discardWorkout(w.id);
    expect(await repo.activeWorkout(), isNull);
    final row = await (db.select(db.workouts)..where((t) => t.id.equals(w.id))).getSingle();
    expect(row.deletedAt, isNotNull);
    expect(row.dirty, isTrue);
  });

  test('改动都会标记待同步并更新时间', () async {
    final w = await repo.startWorkout();
    final weId = await repo.addExercise(w.id, bench, defaultSets: 1);
    final set = (await repo.loadWorkout(w.id))!.exercises.single.sets.single;
    clock = clock.add(const Duration(minutes: 3));
    await repo.updateSet(set.id, weightKg: 50, reps: 12);
    await repo.setCompleted(set.id, true);
    final row = await (db.select(db.workoutSets)..where((t) => t.id.equals(set.id))).getSingle();
    expect(row.dirty, isTrue);
    expect(row.updatedAt, clock);
    expect(row.completedAt, clock);
    expect(weId, isNotEmpty);
  });

  test('watchActive：进行中的训练变化会推送新视图', () async {
    final stream = repo.watchActive();
    final events = <int?>[];
    final sub = stream.listen((v) => events.add(v?.exercises.length));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final w = await repo.startWorkout();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await repo.addExercise(w.id, bench);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await sub.cancel();
    expect(events.first, isNull);
    expect(events.last, 1);
  });

  group('带入上次的量', () {
    late PlanRepository plans;
    setUp(() => plans = PlanRepository(db, userId: () => 'u1', now: () => clock));

    Future<List<String>> setsOf(String workoutId) async =>
        [for (final s in (await repo.loadWorkout(workoutId))!.exercises.single.sets) '${s.kind}:${s.weightKg}x${s.reps}'];

    test('模板或今日预览里改的次数生效，不被上次的次数盖掉；重量沿用上次', () async {
      await doWorkout(bench, [(60.0, 8)]);
      final t = await plans.createTemplate('推日');
      await plans.addTemplateExercise(t, bench);
      final te = (await plans.getTemplate(t))!.exercises.single;
      await plans.updateTemplateExercise(te.id, repsMin: 15, repsMax: 15, targetSets: 3);
      final w = await plans.startFromTemplate(repo, t);
      expect(await setsOf(w.id), ['normal:60.0x15', 'normal:60.0x15', 'normal:60.0x15']);
    });

    test('上次热身没打勾：这次热身组不会带出正式组的重量', () async {
      final t = await plans.createTemplate('推日');
      await plans.addTemplateExercise(t, bench);
      final te = (await plans.getTemplate(t))!.exercises.single;
      await plans.updateTemplateExercise(te.id, warmupSets: 2, targetSets: 3, repsMin: 5, repsMax: 5);
      final w = await plans.startFromTemplate(repo, t);
      for (final s in (await repo.loadWorkout(w.id))!.exercises.single.sets.skip(2)) {
        await repo.updateSet(s.id, weightKg: 100);
        await repo.setCompleted(s.id, true);
      }
      await repo.finishWorkout(w.id);
      clock = clock.add(const Duration(days: 3));
      final next = await plans.startFromTemplate(repo, t);
      expect(await setsOf(next.id), ['warmup:nullx5', 'warmup:nullx5', 'normal:100.0x5', 'normal:100.0x5', 'normal:100.0x5']);
    });

    test('快速连点两下「开始」：只开始一次，动作不会加两遍', () async {
      final t = await plans.createTemplate('推日');
      await plans.addTemplateExercise(t, bench);
      final r = await Future.wait([plans.startFromTemplate(repo, t), plans.startFromTemplate(repo, t)]);
      expect(r[0].id, r[1].id);
      expect(await db.select(db.workouts).get(), hasLength(1));
      expect((await repo.loadWorkout(r[0].id))!.exercises, hasLength(1));
    });
  });

  test('删掉中间的动作再加新的：新动作排在最后，不会撞号', () async {
    final w = await repo.startWorkout();
    final a = await repo.addExercise(w.id, 'a', defaultSets: 1);
    await repo.addExercise(w.id, 'b', defaultSets: 1);
    await repo.addExercise(w.id, 'c', defaultSets: 1);
    await repo.removeExercise(a);
    await repo.addExercise(w.id, 'd', defaultSets: 1);
    expect((await repo.loadWorkout(w.id))!.exercises.map((b) => b.exercise.exerciseId), ['b', 'c', 'd']);
  });

  test('撤销删除：动作和组原样回来，之前单独删掉的组不会跟着回来', () async {
    final w = await repo.startWorkout();
    final we = await repo.addExercise(w.id, bench, defaultSets: 3);
    final sets = (await repo.loadWorkout(w.id))!.exercises.single.sets;
    await repo.updateSet(sets[0].id, weightKg: 60, reps: 8);
    await repo.setCompleted(sets[0].id, true);
    await repo.removeSet(sets[2].id);

    final removed = await repo.removeExercise(we);
    expect((await repo.loadWorkout(w.id))!.exercises, isEmpty);
    await repo.restoreExercise(we, removed);
    var back = (await repo.loadWorkout(w.id))!.exercises.single.sets;
    expect(back.map((s) => s.id), [sets[0].id, sets[1].id]);
    expect(back.first.completed, isTrue);

    await repo.restoreSet(sets[2].id);
    back = (await repo.loadWorkout(w.id))!.exercises.single.sets;
    expect(back, hasLength(3));
  });
}
