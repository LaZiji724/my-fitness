import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:my_fitness/app/router.dart';
import 'package:my_fitness/core/db/database_provider.dart';
import 'package:my_fitness/features/workout/workout_providers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_fitness/core/db/app_database.dart';
import 'package:my_fitness/features/workout/auto_end.dart';
import 'package:my_fitness/features/workout/workout_owner.dart';
import 'package:my_fitness/features/workout/workout_repository.dart';

void main() {
  late AppDatabase db;
  late DateTime clock;
  late WorkoutRepository repo;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    clock = DateTime(2026, 11, 8, 9, 0, 0);
    repo = WorkoutRepository(db, userId: () => 'u1', now: () => clock);
  });
  tearDown(() => db.close());

  /// 开始训练并加一个动作 [sets] 组，勾选前 [done] 组。
  Future<WorkoutView> setup({int sets = 2, int done = 2}) async {
    final w = await repo.startWorkout();
    final weId = await repo.addExercise(w.id, 'ex-bench', defaultSets: sets, exactSets: true);
    var view = (await repo.loadWorkout(w.id))!;
    for (final s in view.exercises.single.sets) {
      await repo.updateSet(s.id, weightKg: 60, reps: 10);
    }
    view = (await repo.loadWorkout(w.id))!;
    for (final s in view.exercises.single.sets.take(done)) {
      clock = clock.add(const Duration(minutes: 5));
      await repo.setCompleted(s.id, true);
    }
    expect(weId, isNotEmpty);
    return (await repo.loadWorkout(w.id))!;
  }

  test('全部做完：空闲不足 5 分钟不暂停，满 5 分钟按最后一次操作结算', () async {
    final view = await setup();
    final last = clock; // 09:10 最后一次操作
    expect(autoPauseAt(view: view, now: last.add(const Duration(minutes: 4, seconds: 59))), isNull);
    expect(autoPauseAt(view: view, now: last.add(const Duration(minutes: 5))), last);
  });

  test('全部做完后还在休息：从休息结束那一刻起才计 5 分钟，时长不含空闲', () async {
    final view = await setup();
    final restEnd = clock.add(const Duration(seconds: 90));
    expect(autoPauseAt(view: view, now: restEnd, holdUntil: restEnd), isNull);
    expect(autoPauseAt(view: view, now: restEnd.add(const Duration(minutes: 4, seconds: 59)), holdUntil: restEnd), isNull);
    expect(autoPauseAt(view: view, now: restEnd.add(const Duration(minutes: 5)), holdUntil: restEnd), restEnd);
  });

  test('还有动作没做完：同样 5 分钟没操作才暂停，点过屏幕就重新计时', () async {
    final view = await setup(done: 1);
    final last = clock;
    expect(autoPauseAt(view: view, now: last.add(const Duration(minutes: 4, seconds: 59))), isNull);
    expect(autoPauseAt(view: view, now: last.add(const Duration(minutes: 5))), last);
    final touch = last.add(const Duration(minutes: 3));
    expect(autoPauseAt(view: view, now: last.add(const Duration(minutes: 5)), lastTouch: touch), isNull);
    expect(autoPauseAt(view: view, now: touch.add(const Duration(minutes: 5)), lastTouch: touch), touch);
  });

  test('一组都没完成：也是 5 分钟', () async {
    final view = await setup(done: 0);
    final last = view.workout.updatedAt;
    expect(autoPauseAt(view: view, now: last.add(const Duration(minutes: 4))), isNull);
    expect(autoPauseAt(view: view, now: last.add(const Duration(minutes: 5))), last);
  });

  test('自动暂停：时长只算到最后一次操作，没做完的组和动作都保留', () async {
    final w = await repo.startWorkout();
    final bench = await repo.addExercise(w.id, 'ex-bench', defaultSets: 3, exactSets: true);
    await repo.addExercise(w.id, 'ex-squat', defaultSets: 2, exactSets: true);
    final sets = (await repo.loadWorkout(w.id))!.exercises.firstWhere((b) => b.exercise.id == bench).sets;
    await repo.updateSet(sets.first.id, weightKg: 60, reps: 10);
    clock = clock.add(const Duration(minutes: 10));
    await repo.setCompleted(sets.first.id, true);
    final end = clock; // 最后一次操作
    clock = end.add(const Duration(minutes: 5)); // 过了 5 分钟才被发现

    final s = await repo.pauseWorkout(w.id, endedAt: end);
    expect(s!.paused, isTrue);
    expect(s.auto, isTrue);
    expect(s.duration, const Duration(minutes: 10));
    expect(s.setCount, 1);
    expect(s.unfinished, 4);

    final saved = (await repo.loadWorkout(w.id))!;
    expect(saved.workout.endedAt, end);
    expect(saved.exercises, hasLength(2)); // 一个没做的深蹲也还在
    expect(saved.exercises.expand((b) => b.sets), hasLength(5));
    expect(saved.unfinishedCount, 4);
    expect(await repo.activeWorkout(), isNull);

    // 回来继续：原样接着练，时长不含暂停的时间
    clock = clock.add(const Duration(minutes: 30));
    final resumed = await repo.resumeWorkout(w.id);
    expect(resumed, isNotNull);
    expect(clock.difference(resumed!.startedAt), const Duration(minutes: 10));
    final again = (await repo.loadWorkout(w.id))!;
    expect(again.exercises.expand((b) => b.sets), hasLength(5));
    expect(again.exercises.expand((b) => b.sets).where((x) => x.completed), hasLength(1));
  });

  test('自动暂停：一组都没做也不丢弃，回来还能继续', () async {
    final w = await repo.startWorkout();
    await repo.addExercise(w.id, 'ex-bench', defaultSets: 3, exactSets: true);
    final end = clock;
    clock = clock.add(const Duration(minutes: 5));
    final s = await repo.pauseWorkout(w.id, endedAt: end);
    expect(s, isNotNull);
    expect(s!.setCount, 0);
    final saved = (await repo.loadWorkout(w.id))!;
    expect(saved.workout.deletedAt, isNull);
    expect(saved.hasCompleted, isFalse);
    expect(saved.exercises.single.sets, hasLength(3));
    expect(await repo.resumeWorkout(w.id), isNotNull);
  });

  test('手动结束：没做的组也留着，点「继续」后未完成的仍未完成', () async {
    final view = await setup(done: 1);
    final before = view.unfinishedCount;
    expect(before, greaterThan(0));
    final s = await repo.finishWorkout(view.workout.id);
    expect(s!.paused, isFalse);
    final saved = (await repo.loadWorkout(view.workout.id))!;
    expect(saved.unfinishedCount, before);
    expect(saved.exercises.expand((b) => b.sets).where((x) => x.completed).length, 1);
    await repo.resumeWorkout(view.workout.id);
    final again = (await repo.loadWorkout(view.workout.id))!;
    expect(again.unfinishedCount, before);
    expect(again.exercises.expand((b) => b.sets).where((x) => x.completed).length, 1);
  });

  test('同一天继续训练：动作和组保留，计时接着走，不含中间停掉的时间', () async {
    final view = await setup();
    final id = view.workout.id;
    final end = clock; // 09:10，已练 10 分钟
    await repo.finishWorkout(id);
    clock = end.add(const Duration(hours: 2)); // 11:10 回来继续
    final resumed = await repo.resumeWorkout(id);
    expect(resumed, isNotNull);
    expect(resumed!.endedAt, isNull);
    expect(clock.difference(resumed.startedAt), const Duration(minutes: 10));
    expect((await repo.activeWorkout())?.id, id);
    final again = (await repo.loadWorkout(id))!;
    expect(again.exercises.single.sets.where((s) => s.completed).length, 2);

    // 再练 5 分钟结束：总时长 15 分钟
    clock = clock.add(const Duration(minutes: 5));
    final s = await repo.finishWorkout(id);
    expect(s!.duration, const Duration(minutes: 15));
  });

  test('不能继续：不是今天的训练 / 已有进行中的训练', () async {
    final view = await setup();
    final id = view.workout.id;
    await repo.finishWorkout(id);

    await repo.startWorkout(); // 又开了一次新的
    expect(await repo.resumeWorkout(id), isNull);
    final other = (await repo.activeWorkout())!;
    await repo.discardWorkout(other.id);

    clock = clock.add(const Duration(days: 2));
    expect(await repo.resumeWorkout(id), isNull); // 前天的训练，进入「过去」，不能继续
  });

  test('昨天的训练也能继续，继续后仍算在昨天；前天的不行', () async {
    final view = await setup();
    final id = view.workout.id;
    await repo.finishWorkout(id);
    final dayKey = (await repo.loadWorkout(id))!.workout.localDate;
    expect(dayKey, '2026-11-08');

    clock = DateTime(2026, 11, 9, 0, 30); // 第二天凌晨回来
    final resumed = await repo.resumeWorkout(id);
    expect(resumed, isNotNull);
    expect(resumed!.localDate, dayKey); // 日期不变，仍是昨天
    expect(clock.difference(resumed.startedAt), const Duration(minutes: 10));

    // 在今天练完：日期仍是昨天，时长 10 + 5 分钟
    clock = clock.add(const Duration(minutes: 5));
    final s = await repo.finishWorkout(id);
    expect(s!.duration, const Duration(minutes: 15));
    expect((await repo.loadWorkout(id))!.workout.localDate, dayKey);

    // 到了前天（再过一天），不能继续
    clock = DateTime(2026, 11, 10, 8, 0);
    expect(await repo.resumeWorkout(id), isNull);
  });

  test('canResumeDate：只认今天和昨天（跨月、跨年也对）', () {
    final now = DateTime(2027, 1, 1, 9);
    expect(WorkoutRepository.canResumeDate('2027-01-01', now), isTrue);
    expect(WorkoutRepository.canResumeDate('2026-12-31', now), isTrue);
    expect(WorkoutRepository.canResumeDate('2026-12-30', now), isFalse);
    expect(WorkoutRepository.canResumeDate('2027-01-02', now), isFalse);
  });

  hostTests();

  test('最后一次操作存在本机：重新打开应用后仍能读回', () async {
    final store = WorkoutActivityStore(db);
    final t = DateTime(2026, 11, 8, 9, 30);
    await store.save('w1', touch: t, hold: t.add(const Duration(minutes: 1)));
    final got = await store.load('w1');
    expect(got.touch, t);
    expect(got.hold, t.add(const Duration(minutes: 1)));
    await store.clear('w1');
    expect((await store.load('w1')).touch, isNull);
  });
}

class _Host {
  static Widget build({
    required AppDatabase db,
    required WorkoutRepository repo,
    required DateTime Function() clock,
    required GoRouter router,
    Future<void> Function()? refresh,
  }) =>
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          workoutRepositoryProvider.overrideWithValue(repo),
          routerProvider.overrideWithValue(router),
          clockProvider.overrideWithValue(clock),
          autoPauseRefreshProvider.overrideWithValue(refresh ?? () async {}),
        ],
        child: AutoEndHost(
          checkEvery: const Duration(seconds: 1),
          child: MaterialApp.router(routerConfig: router),
        ),
      );
}

void hostTests() {
  testWidgets('应用在前台：5 分钟没操作 → 自动暂停，时长不含空闲，没做的组保留，并跳到总结页', (tester) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    var now = DateTime(2026, 11, 8, 9, 0);
    final repo = WorkoutRepository(db, userId: () => 'u1', now: () => now);
    final w = await repo.startWorkout();
    await repo.addExercise(w.id, 'ex-bench', defaultSets: 2, exactSets: true);
    final set = (await repo.loadWorkout(w.id))!.exercises.single.sets.first;
    await repo.updateSet(set.id, weightKg: 50, reps: 8);
    now = DateTime(2026, 11, 8, 9, 10);
    await repo.setCompleted(set.id, true); // 最后一次操作 09:10

    final router = GoRouter(initialLocation: '/workout', routes: [
      GoRoute(path: '/workout', builder: (_, _) => const Scaffold(body: Text('训练页')), routes: [
        GoRoute(path: 'summary', builder: (_, _) => const Scaffold(body: Text('总结页'))),
      ]),
      GoRoute(path: '/today', builder: (_, _) => const Scaffold(body: Text('首页'))),
    ]);
    await tester.pumpWidget(_Host.build(db: db, repo: repo, clock: () => now, router: router));
    await tester.pump(const Duration(seconds: 2));
    expect((await repo.activeWorkout())?.id, w.id); // 才过了几秒，不会暂停

    now = DateTime(2026, 11, 8, 9, 14, 50); // 空闲 4 分 50 秒，还不到
    await tester.pump(const Duration(seconds: 2));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    expect((await repo.activeWorkout())?.id, w.id);

    now = DateTime(2026, 11, 8, 9, 15, 5); // 空闲 5 分 5 秒
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(await repo.activeWorkout(), isNull);
    final saved = (await repo.loadWorkout(w.id))!.workout;
    expect(saved.endedAt, DateTime(2026, 11, 8, 9, 10));
    expect((await repo.loadWorkout(w.id))!.unfinishedCount, 1); // 没做的第 2 组还在
    expect(find.text('总结页'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 10));
  });

  group('同一个账号开着两台设备', () {
    late AppDatabase db;
    late DateTime now;
    late WorkoutRepository repo;
    late String id;
    late String setId;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      now = DateTime(2026, 12, 22, 9, 0);
      repo = WorkoutRepository(db, userId: () => 'u1', now: () => now);
      id = (await repo.startWorkout()).id;
      await repo.addExercise(id, 'ex-bench', defaultSets: 2, exactSets: true);
      setId = (await repo.loadWorkout(id))!.exercises.single.sets.first.id;
      await repo.setCompleted(setId, true);
    });
    tearDown(() => db.close());

    /// 训练改由另一台设备在练（同步时拉到它的改动就会这样）
    Future<void> handOver() =>
        WorkoutOwner.releaseIfTouched(db, 'u1', table: 'workouts', row: {'id': id});

    Future<void> idleFor(WidgetTester tester, Duration d, {Future<void> Function()? refresh}) async {
      final router = GoRouter(routes: [GoRoute(path: '/', builder: (_, _) => const Scaffold(body: Text('首页')))]);
      await tester.pumpWidget(_Host.build(db: db, repo: repo, clock: () => now, router: router, refresh: refresh));
      await tester.pump(const Duration(seconds: 2));
      now = now.add(d);
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(seconds: 2));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 10));
    }

    testWidgets('不是这台设备在练：看起来一小时没动也不替它暂停', (tester) async {
      await handOver();
      await idleFor(tester, const Duration(hours: 1));
      expect((await repo.activeWorkout())?.id, id);
    });

    testWidgets('不是这台设备在练：6 小时都没动静才帮忙收尾', (tester) async {
      await handOver();
      await idleFor(tester, const Duration(hours: 6, minutes: 1));
      expect(await repo.activeWorkout(), isNull);
      expect((await repo.loadWorkout(id))!.workout.endedAt, DateTime(2026, 12, 22, 9, 0));
    });

    testWidgets('这台设备在练：暂停前先同步，发现刚换到别的设备上练就不暂停', (tester) async {
      var refreshed = 0;
      await idleFor(tester, const Duration(minutes: 6), refresh: () async {
        refreshed++;
        await handOver();
      });
      expect(refreshed, 1);
      expect((await repo.activeWorkout())?.id, id);
    });

    testWidgets('这台设备在练、没网：照常 5 分钟自动暂停', (tester) async {
      await idleFor(tester, const Duration(minutes: 6));
      expect(await repo.activeWorkout(), isNull);
    });
  });
}
