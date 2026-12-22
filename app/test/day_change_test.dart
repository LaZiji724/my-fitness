import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_fitness/app/day_change_host.dart';
import 'package:my_fitness/core/db/app_database.dart';
import 'package:my_fitness/core/db/database_provider.dart';
import 'package:my_fitness/core/theme/app_theme.dart';
import 'package:my_fitness/features/auth/auth_providers.dart';
import 'package:my_fitness/features/calendar/calendar_page.dart';
import 'package:my_fitness/features/exercises/exercise_repository.dart';
import 'package:my_fitness/features/exercises/exercise.dart';
import 'package:my_fitness/features/plan/plan_providers.dart';
import 'package:my_fitness/features/stats/stats_math.dart';
import 'package:my_fitness/features/stats/stats_providers.dart';
import 'package:my_fitness/features/workout/workout_providers.dart';

class _NoExercises implements ExerciseRepository {
  @override
  Future<List<Exercise>> loadAll() async => const [];
}

void main() {
  late AppDatabase db;
  late DateTime now;
  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    now = DateTime(2026, 12, 31, 23, 50); // 周四，跨年
  });
  tearDown(() => db.close());

  Widget host(Widget child) => ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          currentUserIdProvider.overrideWithValue('u1'),
          exerciseRepositoryProvider.overrideWithValue(_NoExercises()),
          clockProvider.overrideWithValue(() => now),
        ],
        child: DayChangeHost(child: MaterialApp(theme: AppTheme.light(), home: child)),
      );

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 10));
  }

  testWidgets('应用一直开着过了零点：今天自动变成新的一天', (tester) async {
    await tester.pumpWidget(host(Consumer(builder: (_, ref, _) => Text('${ref.watch(todayProvider)}'))));
    expect(find.text('2026-12-31 00:00:00.000'), findsOneWidget);
    now = DateTime(2027, 1, 1, 0, 0, 5);
    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
    expect(find.text('2027-01-01 00:00:00.000'), findsOneWidget);
    await close(tester);
  });

  testWidgets('放在后台过夜，第二天切回来立刻更新', (tester) async {
    await tester.pumpWidget(host(Consumer(builder: (_, ref, _) => Text('${ref.watch(todayProvider)}'))));
    now = DateTime(2027, 1, 1, 7);
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused,
        AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    expect(find.text('2027-01-01 00:00:00.000'), findsOneWidget);
    await close(tester);
  });

  testWidgets('日历：选着今天时跟到新的一天和新的月份', (tester) async {
    await tester.pumpWidget(host(const CalendarPage()));
    await tester.pumpAndSettle();
    expect(find.textContaining('2026年12月'), findsWidgets);
    now = DateTime(2027, 1, 1, 0, 1);
    await tester.pump(const Duration(seconds: 21));
    await tester.pumpAndSettle();
    expect(find.textContaining('2027年1月'), findsWidgets);
    await close(tester);
  });

  test('数据页：看着本周时跟到新的一周；翻到以前的周时不动', () {
    now = DateTime(2027, 1, 3, 23); // 周日
    final c = ProviderContainer(overrides: [clockProvider.overrideWithValue(() => now)]);
    addTearDown(c.dispose);
    final sub = c.listen(statsViewProvider, (_, _) {});
    addTearDown(sub.close);
    expect(c.read(statsViewProvider).window, windowFor(StatRange.week, DateTime(2027, 1, 3)));
    now = DateTime(2027, 1, 4, 7);
    c.invalidate(todayProvider);
    c.read(todayProvider);
    expect(c.read(statsViewProvider).window, windowFor(StatRange.week, DateTime(2027, 1, 4)));

    c.read(statsViewProvider.notifier).shift(-2);
    final old = c.read(statsViewProvider).window;
    now = DateTime(2027, 1, 11, 7);
    c.invalidate(todayProvider);
    c.read(todayProvider);
    expect(c.read(statsViewProvider).window, old);
  });
}
