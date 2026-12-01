import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:my_fitness/core/db/app_database.dart';
import 'package:my_fitness/core/db/database_provider.dart';
import 'package:my_fitness/core/theme/app_theme.dart';
import 'package:my_fitness/features/auth/auth_providers.dart';
import 'package:my_fitness/features/calendar/calendar_math.dart';
import 'package:my_fitness/features/calendar/calendar_page.dart';
import 'package:my_fitness/features/exercises/exercise.dart';
import 'package:my_fitness/features/exercises/exercise_repository.dart';
import 'package:my_fitness/features/plan/plan_edit_page.dart';
import 'package:my_fitness/features/plan/plan_page.dart';
import 'package:my_fitness/features/plan/plan_providers.dart';
import 'package:my_fitness/features/plan/plan_repository.dart';
import 'package:my_fitness/features/plan/template_edit_page.dart';
import 'package:my_fitness/features/sync/sync_providers.dart';
import 'package:my_fitness/features/plan/today_overrides.dart';
import 'package:my_fitness/features/today/today_page.dart';
import 'package:my_fitness/features/today/today_preview_page.dart';
import 'package:my_fitness/features/workout/workout_providers.dart';
import 'package:my_fitness/features/workout/workout_repository.dart';

import 'exercises_test.dart' show loadSeed;

class _IdleSync extends SyncController {
  @override
  SyncStatus build() => SyncStatus(lastSync: DateTime(2026, 11, 2, 8));
  @override
  Future<void> requestSync() async {}
}

class _FakeRepo implements ExerciseRepository {
  _FakeRepo(this.items);
  final List<Exercise> items;
  @override
  Future<List<Exercise>> loadAll() async => items;
}

void main() {
  test('monthCells：周一起始，补齐整周', () {
    final cells = monthCells(DateTime(2026, 11));
    expect(cells.length % 7, 0);
    // 2026-11-01 是周日 → 前面 6 个空格
    expect(cells.take(6).every((c) => c == null), isTrue);
    expect(cells[6], DateTime(2026, 11, 1));
    expect(cells.whereType<DateTime>(), hasLength(30));
    final feb = monthCells(DateTime(2026, 2)); // 2026-02-01 周日，28 天
    expect(feb.whereType<DateTime>(), hasLength(28));
    expect(feb.length, 35);
  });

  test('streakLength：前后连着练的总天数，可跨月', () {
    final days = {DateTime(2026, 10, 31), DateTime(2026, 11, 1), DateTime(2026, 11, 2), DateTime(2026, 11, 5)};
    bool trained(DateTime d) => days.contains(DateTime(d.year, d.month, d.day));
    expect(streakLength(DateTime(2026, 11, 1), trained), 3);
    expect(streakLength(DateTime(2026, 10, 31), trained), 3);
    expect(streakLength(DateTime(2026, 11, 5), trained), 1);
    expect(streakLength(DateTime(2026, 11, 3), trained), 0);
  });

  late AppDatabase db;
  late WorkoutRepository workouts;
  late PlanRepository plans;
  final all = loadSeed();
  final bench = all.firstWhere((e) => e.nameZh.contains('卧推'));
  final today = DateTime(2026, 11, 2);

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    workouts = WorkoutRepository(db, userId: () => 'u1', now: () => DateTime(2026, 11, 2, 9));
    plans = PlanRepository(db, userId: () => 'u1', now: () => DateTime(2026, 11, 2, 9));
  });
  tearDown(() => db.close());

  Widget host(Widget home) {
    final router = GoRouter(
      initialLocation: '/start',
      routes: [
        GoRoute(path: '/start', builder: (_, _) => home),
        GoRoute(path: '/workout', builder: (_, _) => const Scaffold(body: Text('训练页'))),
        GoRoute(path: '/plan/:id', builder: (_, s) => PlanEditPage(planId: s.pathParameters['id']!)),
        GoRoute(
          path: '/template/:id',
          builder: (_, s) => TemplateEditPage(templateId: s.pathParameters['id']!),
          routes: [
            GoRoute(
              path: 'exercise/:entryId',
              builder: (_, s) => TemplateEntryDetailPage(
                templateId: s.pathParameters['id']!,
                entryId: s.pathParameters['entryId']!,
              ),
            ),
          ],
        ),
        GoRoute(
          path: '/today/preview',
          builder: (_, _) => const TodayPreviewPage(),
          routes: [
            GoRoute(
              path: 'exercise/:entryId',
              builder: (_, s) => TemplateEntryDetailPage(entryId: s.pathParameters['entryId']!, todayOnly: true),
            ),
          ],
        ),
        GoRoute(path: '/exercise/:slug', builder: (_, s) => Scaffold(body: Text('动作详情 ${s.pathParameters['slug']}'))),
        GoRoute(path: '/me', builder: (_, _) => const SizedBox()),
        GoRoute(path: '/calendar', builder: (_, _) => const Text('日历页')),
      ],
    );
    return ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        workoutRepositoryProvider.overrideWithValue(workouts),
        planRepositoryProvider.overrideWithValue(plans),
        todayOverridesRepositoryProvider.overrideWithValue(TodayOverridesRepository(db, userId: () => 'u1')),
        exerciseRepositoryProvider.overrideWithValue(_FakeRepo(all)),
        profileSummaryProvider.overrideWithValue(null),
        todayProvider.overrideWithValue(today),
        syncControllerProvider.overrideWith(_IdleSync.new),
      ],
      child: MaterialApp.router(theme: AppTheme.light(), routerConfig: router),
    );
  }

  /// 卸载页面并让 drift 关闭流时排的 0 秒定时器跑完，否则测试会报「还有定时器」。
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 10));
  }

  Future<void> setViewport(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  testWidgets('计划页：空状态 → 新建模板 → 进入模板编辑', (tester) async {
    await setViewport(tester);
    await tester.pumpWidget(host(const PlanPage()));
    await tester.pumpAndSettle();
    expect(find.text('还没有当前计划'), findsOneWidget);

    await tester.tap(find.text('模板').first);
    await tester.pumpAndSettle();
    expect(find.text('还没有模板'), findsOneWidget);

    await tester.tap(find.text('新建模板'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '推日');
    await tester.tap(find.text('创建'));
    await tester.pumpAndSettle();

    expect(find.text('推日'), findsWidgets);
    expect(find.text('还没有动作'), findsOneWidget);
    final list = await plans.listTemplates();
    expect(list.single.template.name, '推日');
    await unmount(tester);
  });

  testWidgets('模板编辑：点动作改组数，列表文案同步更新', (tester) async {
    await setViewport(tester);
    final id = await plans.createTemplate('推日');
    await plans.addTemplateExercise(id, bench.id);
    await tester.pumpWidget(host(TemplateEditPage(templateId: id)));
    await tester.pumpAndSettle();
    expect(find.text('3 组  8–12 次  休息 90 秒'), findsOneWidget);

    await tester.tap(find.byTooltip('编辑 ${bench.nameZh}'));
    await tester.pumpAndSettle();
    expect(find.text('只改今天这次训练，不会改动模板'), findsNothing);
    await tester.tap(find.bySemanticsLabel('组数 增加'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('4 组  8–12 次  休息 90 秒'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('模板页：点动作本体打开可调设置的详情（没有添加动作），改动直接存进模板', (tester) async {
    await setViewport(tester);
    final id = await plans.createTemplate('推日');
    await plans.addTemplateExercise(id, bench.id);
    await tester.pumpWidget(host(TemplateEditPage(templateId: id)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(bench.nameZh));
    await tester.pumpAndSettle();
    expect(find.text('动作设置'), findsOneWidget);
    expect(find.text('改动自动保存到模板'), findsOneWidget);
    expect(find.text('添加动作'), findsNothing);
    expect(find.text('完成'), findsNothing);
    // 模板里是 8–12 次的范围，分别调下限和上限
    expect(find.text('次数下限'), findsOneWidget);
    expect(find.text('次数上限'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('组数 增加'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('热身'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('次数上限 增加'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('组间休息 增加'));
    await tester.pumpAndSettle();
    var e = (await plans.getTemplate(id))!.exercises.single;
    expect(e.targetSets, 4);
    expect(e.section, 'warmup');
    expect(e.repsMin, 8);
    expect(e.repsMax, 13);
    expect(e.restSec, 105);

    // 返回模板页，列表文案同步更新
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('4 组  8–13 次  休息 105 秒'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('详情页里没碰次数范围时保持 8–12 不变；只有单个次数时上下限一起变', (tester) async {
    await setViewport(tester);
    final id = await plans.createTemplate('推日');
    await plans.addTemplateExercise(id, bench.id);
    await plans.addTemplateExercise(id, bench.id,
        dose: const ExerciseDose(section: WorkoutSection.main, timed: false, sets: 3, reps: 10, seconds: 30));
    final entries = (await plans.getTemplate(id))!.exercises;
    await tester.pumpWidget(host(TemplateEntryDetailPage(templateId: id, entryId: entries[1].id)));
    await tester.pumpAndSettle();
    expect(find.text('每组次数'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('每组次数 增加'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('负重 增加'));
    await tester.pumpAndSettle();
    final after = (await plans.getTemplate(id))!.exercises;
    expect(after[0].repsMin, 8);
    expect(after[0].repsMax, 12);
    expect(after[1].repsMin, 11);
    expect(after[1].repsMax, 11);
    expect(after[1].targetWeightKg, isNotNull);
    await unmount(tester);
  });

  test('saveDoseChange：只把变了的项交给保存，切换计量方式时换成对应的量', () async {
    final calls = <Map<String, Object?>>[];
    Future<void> update({
      int? targetSets,
      int? repsMin,
      int? repsMax,
      int? restSec,
      int? warmupSets,
      int? targetDurationSec,
      bool clearDuration = false,
      String? section,
      double? targetWeightKg,
      bool clearWeight = false,
    }) async =>
        calls.add({
          'sets': ?targetSets,
          'min': ?repsMin,
          'max': ?repsMax,
          'rest': ?restSec,
          'warm': ?warmupSets,
          'dur': ?targetDurationSec,
          if (clearDuration) 'clearDur': true,
          'sec': ?section,
          'w': ?targetWeightKg,
          if (clearWeight) 'clearW': true,
        });
    const base = ExerciseDose(
        section: WorkoutSection.main,
        timed: false,
        sets: 3,
        reps: 8,
        repsMax: 12,
        seconds: 30,
        restSec: 90,
        warmupSets: 0);

    await saveDoseChange(update, base, base);
    expect(calls, isEmpty);

    await saveDoseChange(update, base, base.copyWith(timed: true));
    expect(calls.single, {'dur': 30});
    calls.clear();

    await saveDoseChange(update, base.copyWith(timed: true), base);
    expect(calls.single, {'clearDur': true, 'min': 8, 'max': 12});
    calls.clear();

    await saveDoseChange(update, base, base.copyWith(weightKg: 20, warmupSets: 2, restSec: 60));
    expect(calls, [
      {'w': 20.0},
      {'warm': 2},
      {'rest': 60},
    ]);
    calls.clear();

    await saveDoseChange(update, base.copyWith(weightKg: 20), base.copyWith(clearWeight: true));
    // copyWith 的 clearWeight 把负重清空
    expect(calls.single, {'clearW': true});
  });

  Future<(String, String)> planToday() async {
    final t = await plans.createTemplate('推日');
    await plans.addTemplateExercise(t, bench.id);
    final p = await plans.createPlan('推拉腿', 3, startDate: today);
    await plans.setPlanDay(p, 0, t);
    return (t, p);
  }

  testWidgets('首页预览：点动作进入详情调整，只记到今天，模板不变', (tester) async {
    await setViewport(tester);
    final (t, _) = await planToday();
    await tester.pumpWidget(host(const TodayPreviewPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text(bench.nameZh));
    await tester.pumpAndSettle();
    expect(find.text('只改今天这次训练，不会改动模板'), findsOneWidget);
    expect(find.text('添加动作'), findsNothing);
    await tester.tap(find.bySemanticsLabel('组数 增加'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('拉伸放松'));
    await tester.pumpAndSettle();
    expect((await plans.getTemplate(t))!.exercises.single.targetSets, 3);
    expect((await plans.getTemplate(t))!.exercises.single.section, 'main');
    final edits = await TodayOverridesRepository(db, userId: () => 'u1').load(today, t);
    final o = edits.doses.values.single;
    expect(o.targetSets, 4);
    expect(o.section, 'cooldown');

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('4 组  8–12 次  休息 90 秒'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('首页：黑卡显示「预览」，点卡片其他地方进入预览页，按钮仍直接开练', (tester) async {
    await setViewport(tester);
    await planToday();
    await tester.pumpWidget(host(const TodayPage()));
    await tester.pumpAndSettle();
    expect(find.text('预览'), findsOneWidget);

    await tester.tap(find.text('推日'));
    await tester.pumpAndSettle();
    expect(find.text(bench.nameZh), findsOneWidget);
    expect(find.text('3 组  8–12 次  休息 90 秒'), findsOneWidget);
    expect(find.text('开始训练'), findsOneWidget);
    expect(find.text('训练页'), findsNothing);
    await unmount(tester);

    await tester.pumpWidget(host(const TodayPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始训练'));
    await tester.pumpAndSettle();
    expect(find.text('训练页'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('首页最近训练分成今天和过去：只有今天的有「继续」，点后回到那次训练', (tester) async {
    await setViewport(tester);
    Future<String> finished(WorkoutRepository repo, {int minutes = 30}) async {
      final w = await repo.startWorkout();
      final weId = await repo.addExercise(w.id, bench.id, defaultSets: 0);
      final sid = await repo.addSet(weId);
      await repo.updateSet(sid, weightKg: 60, reps: 8);
      await repo.setCompleted(sid, true);
      await repo.finishWorkout(w.id);
      return w.id;
    }

    final pastRepo = WorkoutRepository(db, userId: () => 'u1', now: () => DateTime(2026, 10, 30, 9));
    await finished(pastRepo);
    final todayId = await finished(workouts);

    await tester.pumpWidget(host(const TodayPage()));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('过去'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('过去'), findsOneWidget);
    expect(find.text('继续'), findsOneWidget); // 过去的那次没有按钮

    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    expect(find.text('训练页'), findsOneWidget);
    final active = await workouts.activeWorkout();
    expect(active?.id, todayId);
    await unmount(tester);
  });

  testWidgets('首页最近训练：昨天的也有「继续」，更早的没有；继续后仍算在昨天', (tester) async {
    await setViewport(tester);
    Future<String> finished(WorkoutRepository repo) async {
      final w = await repo.startWorkout();
      final weId = await repo.addExercise(w.id, bench.id, defaultSets: 0);
      final sid = await repo.addSet(weId);
      await repo.updateSet(sid, weightKg: 60, reps: 8);
      await repo.setCompleted(sid, true);
      await repo.finishWorkout(w.id);
      return w.id;
    }

    await finished(WorkoutRepository(db, userId: () => 'u1', now: () => DateTime(2026, 10, 30, 9)));
    final yesterdayId = await finished(WorkoutRepository(db, userId: () => 'u1', now: () => DateTime(2026, 11, 1, 20)));

    await tester.pumpWidget(host(const TodayPage()));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('过去'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('昨天'), findsOneWidget);
    expect(find.text('过去'), findsOneWidget);
    expect(find.text('继续'), findsOneWidget); // 前天以前的那次没有按钮

    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();
    expect(find.text('训练页'), findsOneWidget);
    final active = await workouts.activeWorkout();
    expect(active?.id, yesterdayId);
    expect(active?.localDate, '2026-11-01'); // 在今天继续，仍算在昨天
    await unmount(tester);
  });

  testWidgets('首页预览：改今天的组数只影响今天这次训练，模板和计划不变', (tester) async {
    await setViewport(tester);
    final (t, _) = await planToday();
    await tester.pumpWidget(host(const TodayPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('推日'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('编辑 ${bench.nameZh}'));
    await tester.pumpAndSettle();
    expect(find.text('只改今天这次训练，不会改动模板'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('组数 增加'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('组间休息 增加'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('4 组  8–12 次  休息 105 秒'), findsOneWidget);

    // 模板里的量一点没变
    final tpl = (await plans.getTemplate(t))!;
    expect(tpl.exercises.single.targetSets, 3);
    expect(tpl.exercises.single.restSec, isNull);

    // 开始训练按今天改过的量
    await tester.tap(find.text('开始训练'));
    await tester.pumpAndSettle();
    expect(find.text('训练页'), findsOneWidget);
    final active = (await workouts.loadWorkout((await workouts.activeWorkout())!.id))!;
    expect(active.exercises.single.sets, hasLength(4));
    expect(active.exercises.single.exercise.restSec, 105);
    // 模板依旧没变
    expect((await plans.getTemplate(t))!.exercises.single.targetSets, 3);
    await unmount(tester);
  });

  testWidgets('首页：改过今天后黑卡组数同步，「恢复为模板原来的量」可还原', (tester) async {
    await setViewport(tester);
    final (t, _) = await planToday();
    await tester.pumpWidget(host(const TodayPage()));
    await tester.pumpAndSettle();
    expect(find.text('1 个动作'), findsOneWidget);
    expect(find.text('3 组'), findsOneWidget);
    expect(find.textContaining('分钟'), findsWidgets); // 黑卡上有「预估 x 分钟」

    await tester.tap(find.text('推日'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('编辑 ${bench.nameZh}'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('组数 增加'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('恢复为模板原来的量'));
    await tester.pumpAndSettle();
    expect(find.text('3 组  8–12 次  休息 90 秒'), findsOneWidget);
    expect(find.text('恢复为模板原来的量'), findsNothing);
    expect((await plans.getTemplate(t))!.exercises.single.targetSets, 3);
    await unmount(tester);
  });

  testWidgets('用模板开始训练会进入训练页', (tester) async {
    await setViewport(tester);
    final id = await plans.createTemplate('推日');
    await plans.addTemplateExercise(id, bench.id);
    await tester.pumpWidget(host(TemplateEditPage(templateId: id)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('用这个模板开始训练'));
    await tester.pumpAndSettle();
    expect(find.text('训练页'), findsOneWidget);
    expect((await workouts.activeWorkout())?.sourceTemplateId, id);
    await unmount(tester);
  });

  testWidgets('计划编辑：为某天选模板后显示模板名', (tester) async {
    await setViewport(tester);
    final t = await plans.createTemplate('腿日');
    await plans.addTemplateExercise(t, bench.id);
    final p = await plans.createPlan('三分化', 3);
    await tester.pumpWidget(host(PlanEditPage(planId: p)));
    await tester.pumpAndSettle();
    expect(find.text('休息'), findsNWidgets(3));

    await tester.tap(find.text('第 2 天'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('腿日'));
    await tester.pumpAndSettle();
    expect(find.text('腿日'), findsOneWidget);
    expect(find.text('休息'), findsNWidgets(2));
    expect(find.text('当前计划，点击停用'), findsOneWidget); // 第一个计划自动成为当前
    await unmount(tester);
  });

  testWidgets('首页：今日有计划 → 显示模板并按它开始训练', (tester) async {
    await setViewport(tester);
    final t = await plans.createTemplate('推日');
    await plans.addTemplateExercise(t, bench.id);
    final p = await plans.createPlan('推拉腿', 3, startDate: today);
    await plans.setPlanDay(p, 0, t);

    await tester.pumpWidget(host(const TodayPage()));
    await tester.pumpAndSettle();
    expect(find.text('今日计划  推拉腿'), findsOneWidget);
    expect(find.text('推日'), findsOneWidget);
    expect(find.text('1 个动作'), findsOneWidget);
    expect(find.text('3 组'), findsOneWidget);

    await tester.tap(find.text('开始训练'));
    await tester.pumpAndSettle();
    expect(find.text('训练页'), findsOneWidget);
    final active = (await workouts.loadWorkout((await workouts.activeWorkout())!.id))!;
    expect(active.workout.name, '推日');
    expect(active.workout.planId, p);
    expect(active.exercises.single.sets, hasLength(3));
    await unmount(tester);
  });

  testWidgets('首页：无计划时开始空白训练；有进行中的训练显示继续', (tester) async {
    await setViewport(tester);
    await tester.pumpWidget(host(const TodayPage()));
    await tester.pumpAndSettle();
    expect(find.text('今日训练'), findsOneWidget);
    expect(find.text('还没有训练记录'), findsOneWidget);
    expect(find.text('开始你的第一次吧'), findsOneWidget);
    await tester.tap(find.text('开始训练'));
    await tester.pumpAndSettle();
    expect(find.text('训练页'), findsOneWidget);
    expect(await workouts.activeWorkout(), isNotNull);
    await unmount(tester);
  });

  testWidgets('日历：有训练的日子可点开看明细', (tester) async {
    await setViewport(tester);
    final w = await workouts.startWorkout();
    final we = await workouts.addExercise(w.id, bench.id, defaultSets: 0);
    final s = await workouts.addSet(we);
    await workouts.updateSet(s, weightKg: 80, reps: 5);
    await workouts.setCompleted(s, true);
    await workouts.finishWorkout(w.id);

    await tester.pumpWidget(host(const CalendarPage()));
    await tester.pumpAndSettle();
    expect(find.text('2026年11月'), findsOneWidget);
    expect(find.text('1 次  400 kg'), findsOneWidget);

    // 选中的就是今天（11/2），明细里有动作名和最佳组
    expect(find.text(bench.nameZh), findsOneWidget);
    expect(find.text('80 kg × 5'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('11月5日'));
    await tester.pumpAndSettle();
    expect(find.text('这天没有训练记录'), findsOneWidget);

    await tester.tap(find.byTooltip('上个月'));
    await tester.pumpAndSettle();
    expect(find.text('2026年10月'), findsOneWidget);
    expect(find.text('0 次  0 kg'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('日历：连续练的天合并成长框，长框右上角写「连续N天」', (tester) async {
    await setViewport(tester);
    // 11/1(周日)、11/2、11/3 连着练，11/5 单独练
    for (final day in [1, 2, 3, 5]) {
      final repo = WorkoutRepository(db, userId: () => 'u1', now: () => DateTime(2026, 11, day, 9));
      final w = await repo.startWorkout();
      final we = await repo.addExercise(w.id, bench.id, defaultSets: 0);
      final s = await repo.addSet(we);
      await repo.updateSet(s, weightKg: 80, reps: 5);
      await repo.setCompleted(s, true);
      await repo.finishWorkout(w.id);
    }
    await tester.pumpWidget(host(const CalendarPage()));
    await tester.pumpAndSettle();
    // 11/2、11/3 在同一行连成一段，总共连续 3 天（含跨行的 11/1）
    expect(find.byKey(const Key('calendar-streak-2026-11-03')), findsOneWidget);
    expect(find.text('连续3天'), findsOneWidget);
    // 只占一格的不写字
    expect(find.textContaining('连续'), findsOneWidget);
    await unmount(tester);
  });

  // ------------------------------------------------------------ 2.4.0：删除与拖动排序

  final squat = all.firstWhere((e) => e.nameZh.contains('深蹲'));

  /// 长按 [name] 这张卡片，往下（负数往上）拖 [dy] 像素后松手。
  Future<void> longPressDrag(WidgetTester tester, String name, double dy) async {
    final g = await tester.startGesture(tester.getCenter(find.text(name)));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    for (var i = 0; i < 10; i++) {
      await g.moveBy(Offset(0, dy / 10));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await tester.pumpAndSettle();
  }

  Future<(String, String, String)> twoExerciseTemplate() async {
    final t = await plans.createTemplate('推日');
    await plans.addTemplateExercise(t, bench.id);
    await plans.addTemplateExercise(t, squat.id);
    final v = (await plans.getTemplate(t))!.exercises;
    return (t, v[0].id, v[1].id);
  }

  testWidgets('模板页：长按动作往下拖，顺序保存进模板', (tester) async {
    await setViewport(tester);
    final (t, benchId, squatId) = await twoExerciseTemplate();
    await tester.pumpWidget(host(TemplateEditPage(templateId: t)));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text(bench.nameZh)).dy, lessThan(tester.getTopLeft(find.text(squat.nameZh)).dy));

    await longPressDrag(tester, bench.nameZh, 140);

    expect(tester.getTopLeft(find.text(squat.nameZh)).dy, lessThan(tester.getTopLeft(find.text(bench.nameZh)).dy));
    final saved = (await plans.getTemplate(t))!.exercises..sort((a, b) => a.position.compareTo(b.position));
    expect(saved.map((e) => e.id), [squatId, benchId]);
    expect(saved.every((e) => e.dirty), isTrue); // 标记待同步
    await unmount(tester);
  });

  testWidgets('模板页：轻点卡片仍是看详情，不会误触拖动', (tester) async {
    await setViewport(tester);
    final (t, benchId, _) = await twoExerciseTemplate();
    await tester.pumpWidget(host(TemplateEditPage(templateId: t)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(bench.nameZh));
    await tester.pumpAndSettle();
    expect(find.text('动作设置'), findsOneWidget);
    final saved = (await plans.getTemplate(t))!.exercises;
    expect(saved.firstWhere((e) => e.id == benchId).position, 0);
    await unmount(tester);
  });

  testWidgets('模板页：拖过分区标题，动作换到那个分区', (tester) async {
    await setViewport(tester);
    final t = await plans.createTemplate('推日');
    await plans.addTemplateExercise(t, bench.id);
    await plans.addTemplateExercise(t, squat.id);
    final v = (await plans.getTemplate(t))!.exercises;
    await plans.updateTemplateExercise(v[0].id, section: 'warmup'); // 热身：卧推；正式：深蹲
    await tester.pumpWidget(host(TemplateEditPage(templateId: t)));
    await tester.pumpAndSettle();
    expect(find.text('热身'), findsOneWidget);

    // 把深蹲往上拖过「正式训练」标题，落进热身
    await longPressDrag(tester, squat.nameZh, -110);

    final saved = (await plans.getTemplate(t))!.exercises;
    expect(saved.firstWhere((e) => e.id == v[1].id).section, 'warmup');
    expect(saved.firstWhere((e) => e.id == v[0].id).section, 'warmup');
    await unmount(tester);
  });

  test('模板排序：只改变了的行，分区跟着变', () async {
    final (t, benchId, squatId) = await twoExerciseTemplate();
    await db.customStatement('UPDATE template_exercises SET dirty = 0');
    await plans.reorderTemplateExercises(t, [(id: benchId, section: 'main'), (id: squatId, section: 'main')]);
    expect((await plans.getTemplate(t))!.exercises.any((e) => e.dirty), isFalse); // 没变就不动

    await plans.reorderTemplateExercises(t, [(id: squatId, section: 'warmup'), (id: benchId, section: 'main')]);
    final v = (await plans.getTemplate(t))!.exercises;
    expect(v.firstWhere((e) => e.id == squatId).section, 'warmup');
    expect(v.firstWhere((e) => e.id == squatId).position, 0);
    expect(v.firstWhere((e) => e.id == benchId).position, 1);
  });

  testWidgets('首页预览：点 ✕ 只去掉今天的动作，模板不变，开练也不含它', (tester) async {
    await setViewport(tester);
    final t = await plans.createTemplate('推日');
    await plans.addTemplateExercise(t, bench.id);
    await plans.addTemplateExercise(t, squat.id);
    final p = await plans.createPlan('推拉腿', 3, startDate: today);
    await plans.setPlanDay(p, 0, t);
    await tester.pumpWidget(host(const TodayPage()));
    await tester.pumpAndSettle();
    expect(find.text('2 个动作'), findsOneWidget);
    expect(find.text('6 组'), findsOneWidget);
    await tester.tap(find.text('推日'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('移除动作'), findsNWidgets(2));
    await tester.tap(find.byTooltip('移除动作').first);
    await tester.pumpAndSettle();
    expect(find.text(bench.nameZh), findsNothing);
    expect(find.text(squat.nameZh), findsOneWidget);
    expect(find.text('恢复为模板原来的量'), findsOneWidget);

    // 模板里两个动作都还在
    expect((await plans.getTemplate(t))!.exercises, hasLength(2));

    await tester.tap(find.text('开始训练'));
    await tester.pumpAndSettle();
    final active = (await workouts.loadWorkout((await workouts.activeWorkout())!.id))!;
    expect(active.exercises, hasLength(1));
    expect(active.exercises.single.exercise.exerciseId, squat.id);
    expect((await plans.getTemplate(t))!.exercises, hasLength(2));
    await unmount(tester);
  });

  testWidgets('首页预览：全部去掉后可恢复', (tester) async {
    await setViewport(tester);
    final (t, _) = await planToday();
    await tester.pumpWidget(host(const TodayPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('推日'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('移除动作'));
    await tester.pumpAndSettle();
    expect(find.text('今天的动作都去掉了'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '开始训练')).onPressed, isNull);

    await tester.tap(find.text('恢复为模板原来的量'));
    await tester.pumpAndSettle();
    expect(find.text(bench.nameZh), findsOneWidget);
    expect((await plans.getTemplate(t))!.exercises, hasLength(1));
    await unmount(tester);
  });

  testWidgets('首页预览：长按拖动只改今天的顺序，不动模板', (tester) async {
    await setViewport(tester);
    final t = await plans.createTemplate('推日');
    await plans.addTemplateExercise(t, bench.id);
    await plans.addTemplateExercise(t, squat.id);
    final p = await plans.createPlan('推拉腿', 3, startDate: today);
    await plans.setPlanDay(p, 0, t);
    final before = (await plans.getTemplate(t))!.exercises.map((e) => (e.id, e.position, e.section)).toList();
    await db.customStatement('UPDATE template_exercises SET dirty = 0');

    await tester.pumpWidget(host(const TodayPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('推日'));
    await tester.pumpAndSettle();

    await longPressDrag(tester, bench.nameZh, 140);
    expect(tester.getTopLeft(find.text(squat.nameZh)).dy, lessThan(tester.getTopLeft(find.text(bench.nameZh)).dy));

    // 模板顺序、待同步标记都没变
    final tpl = (await plans.getTemplate(t))!.exercises;
    expect(tpl.map((e) => (e.id, e.position, e.section)).toList(), before);
    expect(tpl.any((e) => e.dirty), isFalse);

    // 开练按今天的顺序：深蹲在前
    await tester.tap(find.text('开始训练'));
    await tester.pumpAndSettle();
    final active = (await workouts.loadWorkout((await workouts.activeWorkout())!.id))!;
    expect(active.exercises.map((e) => e.exercise.exerciseId), [squat.id, bench.id]);
    await unmount(tester);
  });

  test('今天的修改：移除/排序/运动量叠加；旧格式仍能读', () async {
    final (t, benchId, squatId) = await twoExerciseTemplate();
    final repo = TodayOverridesRepository(db, userId: () => 'u1');
    final day = DateTime(2026, 11, 2);
    await repo.save(day, t, benchId, const DoseOverride(targetSets: 5));
    await repo.reorder(day, t, [(id: squatId, section: 'main'), (id: benchId, section: 'main')],
        currentSections: {squatId: 'main', benchId: 'main'});
    var e = await repo.load(day, t);
    var view = applyTodayEdits((await plans.getTemplate(t))!, e);
    final sorted = sortedBySection(view.exercises, (x) => x.section, (x) => x.position);
    expect(sorted.map((x) => x.id), [squatId, benchId]);
    expect(sorted.last.targetSets, 5);

    await repo.remove(day, t, benchId);
    e = await repo.load(day, t);
    view = applyTodayEdits((await plans.getTemplate(t))!, e);
    expect(view.exercises.map((x) => x.id), [squatId]);
    expect(e.doses, isEmpty);
    expect(e.order, [squatId]);

    // 旧格式：直接是 id → 运动量
    await db.customStatement("UPDATE sync_states SET value = '{\"$benchId\":{\"sets\":4}}' WHERE key LIKE 'today_override:%'");
    e = await repo.load(day, t);
    expect(e.doses[benchId]!.targetSets, 4);
    expect(e.removed, isEmpty);
    expect(e.order, isNull);

    await repo.clear(day, t);
    expect((await repo.load(day, t)).isEmpty, isTrue);
  });
}
