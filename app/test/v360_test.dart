import 'package:drift/drift.dart' as drift show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:my_fitness/core/db/app_database.dart';
import 'package:my_fitness/core/db/database_provider.dart';
import 'package:my_fitness/core/theme/app_theme.dart';
import 'package:my_fitness/core/theme/theme_mode.dart';
import 'package:my_fitness/core/widgets/swipe_to_delete.dart';
import 'package:my_fitness/features/exercises/exercise.dart';
import 'package:my_fitness/features/exercises/exercise_history.dart';
import 'package:my_fitness/features/exercises/exercise_motion.dart';
import 'package:my_fitness/features/exercises/exercise_repository.dart';
import 'package:my_fitness/features/stats/stats_math.dart';
import 'package:my_fitness/features/workout/summary_compare.dart';
import 'package:my_fitness/features/workout/workout_page.dart';
import 'package:my_fitness/features/workout/workout_providers.dart';
import 'package:my_fitness/features/workout/workout_record_page.dart';
import 'package:my_fitness/features/workout/workout_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'exercises_test.dart' show loadSeed;

class _FakeRepo implements ExerciseRepository {
  _FakeRepo(this.items);
  final List<Exercise> items;
  @override
  Future<List<Exercise>> loadAll() async => items;
}

void main() {
  final all = loadSeed();
  final bench = all.firstWhere((e) => e.nameZh == '杠铃卧推');
  final squat = all.firstWhere((e) => e.nameZh == '杠铃深蹲');
  final pullUp = all.firstWhere((e) => e.nameZh == '引体向上');

  late AppDatabase db;
  late DateTime now;
  late WorkoutRepository repo;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    now = DateTime(2026, 11, 2, 18);
    repo = WorkoutRepository(db, userId: () => 'u', now: () => now);
  });
  tearDown(() => db.close());

  /// 练一次：每个动作一串 (公斤, 次数)，全部完成。
  Future<String> train(DateTime day, Map<Exercise, List<(double?, int)>> plan, {String? name = '推日'}) async {
    now = day;
    final w = await repo.startWorkout(name: name);
    for (final e in plan.entries) {
      final we = await repo.addExercise(w.id, e.key.id, defaultSets: 0, exactSets: true);
      for (final (kg, reps) in e.value) {
        final s = await repo.addSet(we);
        await repo.updateSet(s, weightKg: kg, reps: reps);
        await repo.setCompleted(s, true);
      }
    }
    now = day.add(const Duration(minutes: 50));
    await repo.finishWorkout(w.id);
    return w.id;
  }

  Future<void> pump(WidgetTester tester, Widget page, {double textScale = 1}) async {
    tester.view.physicalSize = const Size(393 * 2, 852 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final router = GoRouter(initialLocation: '/home', routes: [
      GoRoute(path: '/home', builder: (_, _) => const Scaffold(body: Text('首页'))),
      GoRoute(path: '/page', builder: (_, _) => page),
    ]);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        workoutRepositoryProvider.overrideWithValue(repo),
        exerciseRepositoryProvider.overrideWithValue(_FakeRepo(all)),
      ],
      child: MaterialApp.router(theme: AppTheme.light(), routerConfig: router),
    ));
    router.push('/page');
    await tester.pumpAndSettle();
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 10));
  }

  group('动作历史', () {
    test('只含这个动作已完成的组，从旧到新；曲线取每次最大值，热身不算', () async {
      await train(DateTime(2026, 11, 2, 18), {bench: [(60, 8), (65, 8)], squat: [(100, 5)]});
      final second = await train(DateTime(2026, 11, 5, 18), {bench: [(100, 1), (70, 8)]});
      final warm = (await repo.loadWorkout(second))!.exercises.single.sets.first;
      await repo.updateSet(warm.id, kind: 'warmup');

      final s = await repo.exerciseSessions(bench.id);
      expect(s.map((e) => e.workout.localDate), ['2026-11-02', '2026-11-05']);
      expect(historyPoints(s, HistoryMetric.weight).map((p) => p.value), [65, 70]);
      expect(historyPoints(s, HistoryMetric.volume).map((p) => p.value), [60 * 8 + 65 * 8, 70 * 8]);
      expect(metricsFor(bench, s), [HistoryMetric.weight, HistoryMetric.volume]);
    });

    test('自重动作看最多次数', () async {
      await train(DateTime(2026, 11, 2, 18), {pullUp: [(null, 8), (null, 10)]});
      final s = await repo.exerciseSessions(pullUp.id);
      expect(metricsFor(pullUp, s), [HistoryMetric.reps]);
      expect(historyPoints(s, HistoryMetric.reps).single.value, 10);
    });

    testWidgets('显示最好成绩、进步和每次记录', (tester) async {
      for (var i = 0; i < 5; i++) {
        await train(DateTime(2026, 11, 2 + i, 18), {bench: [(60.0 + i * 2.5, 8)]});
      }
      await pump(tester, Scaffold(body: ListView(children: [ExerciseHistoryCard(exercise: bench)])));
      expect(find.text('最近一次比第一次 +10 kg'), findsOneWidget);
      expect(find.text('70×8'), findsOneWidget);
      expect(find.text('60×8'), findsNothing);
      await tester.tap(find.text('显示全部 5 次'));
      await tester.pumpAndSettle();
      expect(find.text('60×8'), findsOneWidget);
      await unmount(tester);
    });
  });

  group('修改历史训练', () {
    test('改数值、加组、删组、删动作；没动过的组不会重新上传', () async {
      final id = await train(DateTime(2026, 11, 2, 18), {bench: [(60, 8), (65, 8), (70, 8)], squat: [(100, 5)]});
      final before = (await repo.loadWorkout(id))!;
      final b = before.exercises.first;
      await db.update(db.workoutSets).write(const WorkoutSetsCompanion(dirty: drift.Value(false)));
      now = DateTime(2026, 11, 10);
      SetEdit keep(WorkoutSet s, {double? kg}) =>
          SetEdit(id: s.id, kind: s.kind, completed: s.completed, weightKg: kg ?? s.weightKg, reps: s.reps);
      await repo.saveHistoryEdit(id, {
        b.exercise.id: [
          keep(b.sets[0]),
          keep(b.sets[1], kg: 67.5),
          const SetEdit(kind: 'normal', completed: true, weightKg: 72.5, reps: 6),
        ],
      });
      final after = (await repo.loadWorkout(id))!;
      expect(after.exercises.single.sets.map((s) => (s.weightKg, s.reps)), [(60.0, 8), (67.5, 8), (72.5, 6)]);
      expect(after.exercises.single.sets.map((s) => s.dirty), [false, true, true]);
      expect(after.workout.localDate, '2026-11-02');
      expect(after.workout.endedAt, before.workout.endedAt);
    });

    test('进行中的训练不会被当成历史来改', () async {
      final w = await repo.startWorkout();
      await repo.addExercise(w.id, bench.id);
      await repo.saveHistoryEdit(w.id, {});
      expect((await repo.loadWorkout(w.id))!.exercises, hasLength(1));
    });

    test('改历史不会把别的设备正在练的训练抢过来', () async {
      final id = await train(DateTime(2026, 11, 2, 18), {bench: [(60, 8), (65, 8)], squat: [(100, 5)]});
      final live = await repo.startWorkout();
      await db.customStatement('DELETE FROM sync_states'); // 当作是另一台设备在练
      final b = (await repo.loadWorkout(id))!.exercises.first;
      final s = b.sets.first;
      await repo.saveHistoryEdit(id, {
        b.exercise.id: [SetEdit(id: s.id, kind: s.kind, completed: true, weightKg: 62.5, reps: 8)],
      });
      expect((await repo.loadWorkout(id))!.exercises.single.sets.single.weightKg, 62.5);
      expect(await repo.ownsWorkout(live.id), isFalse);
    });

    testWidgets('页面里改重量和次数，保存后写入', (tester) async {
      final id = await train(DateTime(2026, 11, 2, 18), {bench: [(60, 8)]});
      await pump(tester, WorkoutRecordPage(workoutId: id));
      expect(find.text('保存修改'), findsNothing);
      await tester.tap(find.bySemanticsLabel(RegExp('第 1 组重量')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('7'));
      await tester.tap(find.text('5'));
      await tester.tap(find.byKey(const Key('set-pad-reps')));
      await tester.pump();
      await tester.tap(find.text('6'));
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect((await repo.loadWorkout(id))!.exercises.single.sets.single.weightKg, 60, reason: '没点保存前不写入');
      await tester.tap(find.text('保存修改'));
      await tester.pumpAndSettle();
      final s = (await repo.loadWorkout(id))!.exercises.single.sets.single;
      expect((s.weightKg, s.reps), (75.0, 6));
      expect(find.text('首页'), findsOneWidget);
      await unmount(tester);
    });

    testWidgets('改了没保存就返回会提醒，选不保存则不写入', (tester) async {
      final id = await train(DateTime(2026, 11, 2, 18), {bench: [(60, 8)]});
      await pump(tester, WorkoutRecordPage(workoutId: id));
      await tester.tap(find.text('添加一组'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('修改还没保存'), findsOneWidget);
      await tester.tap(find.text('不保存'));
      await tester.pumpAndSettle();
      expect(find.text('首页'), findsOneWidget);
      expect((await repo.loadWorkout(id))!.exercises.single.sets, hasLength(1));
      await unmount(tester);
    });

    testWidgets('删除整次训练要先确认', (tester) async {
      final id = await train(DateTime(2026, 11, 2, 18), {bench: [(60, 8)]});
      await pump(tester, WorkoutRecordPage(workoutId: id));
      await tester.tap(find.byTooltip('删除这次训练'));
      await tester.pumpAndSettle();
      expect(await repo.loadWorkout(id), isNotNull);
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(await repo.loadWorkout(id), isNull);
      expect(find.text('首页'), findsOneWidget);
      await unmount(tester);
    });
  });

  group('和上次比', () {
    test('找同名的上一次，跳过别的训练；没有就返回 null', () async {
      final a = await train(DateTime(2026, 11, 2, 18), {bench: [(60, 8)]});
      await train(DateTime(2026, 11, 3, 18), {squat: [(100, 5)]}, name: '腿日');
      final c = await train(DateTime(2026, 11, 5, 18), {bench: [(65, 8)]});
      expect((await repo.previousSimilar(c))!.workout.id, a);
      expect(await repo.previousSimilar(a), isNull);
    });

    test('最好的一组：重量变了说重量，重量一样说次数', () async {
      final a = (await repo.loadWorkout(await train(DateTime(2026, 11, 2), {bench: [(60, 8), (65, 6)]})))!;
      final b = (await repo.loadWorkout(await train(DateTime(2026, 11, 3), {bench: [(67.5, 5)]})))!;
      final d = (await repo.loadWorkout(await train(DateTime(2026, 11, 4), {bench: [(67.5, 8)]})))!;
      WorkoutSet top(WorkoutView v) => topSet(v.exercises.single)!;
      expect(topSetChange(top(b), top(a)).text, '+2.5 kg');
      expect(topSetChange(top(d), top(b)).text, '+3 次');
      expect(topSetChange(top(a), top(b)), (text: '−2.5 kg', up: false));
    });
  });

  group('数据页同期对比', () {
    final week = windowFor(StatRange.week, DateTime(2026, 12, 23)); // 12/21 周一

    test('本周没过完：只和上周同样的几天比；今天没练时今天不算', () {
      final trained = comparisonWindow(StatRange.week, week, DateTime(2026, 12, 23), trainedToday: true);
      expect(trained.partial, isTrue);
      expect(trained.window, StatWindow(DateTime(2026, 12, 14), DateTime(2026, 12, 17)));
      final not = comparisonWindow(StatRange.week, week, DateTime(2026, 12, 23), trainedToday: false);
      expect(not.window, StatWindow(DateTime(2026, 12, 14), DateTime(2026, 12, 16)));
    });

    test('翻看以前的周：和前一整周比', () {
      final r = comparisonWindow(StatRange.week, week, DateTime(2027, 1, 5), trainedToday: false);
      expect(r.partial, isFalse);
      expect(r.window, StatWindow(DateTime(2026, 12, 14), DateTime(2026, 12, 21)));
    });

    test('3 月 31 日和 2 月比：不会算到 3 月里去', () {
      final m = windowFor(StatRange.month, DateTime(2026, 3, 31));
      final r = comparisonWindow(StatRange.month, m, DateTime(2026, 3, 31), trainedToday: true);
      expect(r.window, StatWindow(DateTime(2026, 2), DateTime(2026, 3)));
    });
  });

  testWidgets('训练中一个键盘填完重量和次数', (tester) async {
    final w = await repo.startWorkout();
    final we = await repo.addExercise(w.id, bench.id, defaultSets: 0);
    await repo.addSet(we);
    await pump(tester, const WorkoutPage());
    await tester.tap(find.bySemanticsLabel(RegExp('第 1 组重量')));
    await tester.pumpAndSettle();
    for (final k in ['8', '2', '.', '5']) {
      await tester.tap(find.text(k).last);
    }
    await tester.tap(find.byKey(const Key('set-pad-reps')));
    await tester.pump();
    await tester.tap(find.text('9'));
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    final s = (await repo.loadWorkout(w.id))!.exercises.single.sets.single;
    expect((s.weightKg, s.reps), (82.5, 9));
    await unmount(tester);
  });

  testWidgets('系统字体放大 1.6 倍：训练页休息中不溢出，「跳过」在屏幕里', (tester) async {
    final w = await repo.startWorkout(name: '推日');
    final we = await repo.addExercise(w.id, bench.id, defaultSets: 0);
    final s = await repo.addSet(we);
    await repo.updateSet(s, weightKg: 102.5, reps: 12);
    await repo.addSet(we);
    await pump(tester, const WorkoutPage(), textScale: 1.6);
    await tester.tap(find.bySemanticsLabel('完成第 1 组').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.text('跳过')).right, lessThan(393));
    await unmount(tester);
  });

  testWidgets('左滑删除：收起时不画红色底', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: SwipeToDelete(onDelete: () {}, child: const SizedBox(height: 80, width: 300))),
    ));
    expect(find.text('删除'), findsNothing);
    await tester.drag(find.byType(SwipeToDelete), const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(find.text('删除'), findsOneWidget);
  });

  testWidgets('动作演示：自动换图，点一下暂停', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: Scaffold(body: ExerciseMotion(exercise: bench))));
    double second() => tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity).at(1)).opacity;
    expect(second(), 0);
    await tester.pump(ExerciseMotion.hold);
    expect(second(), 1);
    await tester.tap(find.byType(ExerciseMotion));
    await tester.pump(ExerciseMotion.hold * 3);
    expect(second(), 1);
  });

  test('外观选择记在本机，下次打开还是它', () async {
    final a = ProviderContainer();
    addTearDown(a.dispose);
    expect(a.read(themeModeProvider), ThemeMode.system);
    await a.read(themeModeProvider.notifier).set(ThemeMode.dark);
    final b = ProviderContainer();
    addTearDown(b.dispose);
    b.read(themeModeProvider);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(b.read(themeModeProvider), ThemeMode.dark);
  });
}
