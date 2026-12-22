import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_fitness/core/db/app_database.dart';
import 'package:my_fitness/features/plan/plan_repository.dart';
import 'package:my_fitness/features/stats/body_repository.dart';
import 'package:my_fitness/features/sync/sync_providers.dart';
import 'package:my_fitness/features/sync/sync_service.dart';
import 'package:my_fitness/features/workout/workout_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import 'sync_test.dart' show FakeRemote;

/// 可以在上传途中插入动作、按条件拒绝某些行的假云端。
class HookRemote extends FakeRemote {
  Future<void> Function(String table)? duringUpsert;
  Future<void> Function(String table)? afterUpsert;
  bool Function(String table, Map<String, dynamic> row)? reject;
  String code = '22003';

  @override
  Future<void> upsert(String table, List<Map<String, dynamic>> rows) async {
    if (reject != null && rows.any((r) => reject!(table, r))) {
      throw PostgrestException(message: 'rejected', code: code);
    }
    await duringUpsert?.call(table);
    await super.upsert(table, rows);
    await afterUpsert?.call(table);
  }
}

const bench = '378a864f-f8d0-5178-9e5e-6fa9bc25d173';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late HookRemote remote;
  late AppDatabase phone, web;
  late SyncService phoneSync, webSync;
  late WorkoutRepository onPhone, onWeb;
  late DateTime clock;

  setUp(() {
    remote = HookRemote();
    clock = DateTime.utc(2026, 12, 22, 9);
    phone = AppDatabase.forTesting(NativeDatabase.memory());
    web = AppDatabase.forTesting(NativeDatabase.memory());
    phoneSync = SyncService(phone, remote, userId: () => 'u1', requestTimeout: const Duration(milliseconds: 200));
    webSync = SyncService(web, remote, userId: () => 'u1');
    onPhone = WorkoutRepository(phone, userId: () => 'u1', now: () => clock);
    onWeb = WorkoutRepository(web, userId: () => 'u1', now: () => clock);
  });
  tearDown(() async {
    await phone.close();
    await web.close();
  });

  Future<(String, String)> oneSet({double kg = 80}) async {
    final w = await onPhone.startWorkout();
    final we = await onPhone.addExercise(w.id, bench, defaultSets: 1);
    final s = (await onPhone.loadWorkout(w.id))!.exercises.single.sets.single.id;
    await onPhone.updateSet(s, weightKg: kg, reps: 8);
    expect(we, isNotEmpty);
    return (w.id, s);
  }

  Future<WorkoutSet> setOf(WorkoutRepository repo, String workoutId) async =>
      (await repo.loadWorkout(workoutId))!.exercises.single.sets.single;

  group('上传途中打的勾', () {
    // 服务器记下的时间总比打勾晚：以前下一轮拉取会用云端旧内容把勾盖掉
    Future<void> check({required Duration tickAfter}) async {
      final (w, s) = await oneSet();
      remote.serverNow = clock;
      await phoneSync.syncNow();
      clock = clock.add(const Duration(minutes: 1));
      await onPhone.updateSet(s, weightKg: 82.5);
      remote.duringUpsert = (t) async {
        if (t != 'workout_sets') return;
        remote.duringUpsert = null;
        clock = clock.add(tickAfter);
        await onPhone.setCompleted(s, true);
        remote.serverNow = clock.add(const Duration(seconds: 5));
      };
      await phoneSync.syncNow();
      expect((await setOf(onPhone, w)).dirty, isTrue, reason: '新打的勾还没上传，不能标成已同步');
      await phoneSync.syncNow();
      final row = await setOf(onPhone, w);
      expect(row.completed, isTrue);
      expect(row.weightKg, 82.5);
      expect(remote.tables['workout_sets']![s]!['completed'], true);
      await phoneSync.syncNow();
      expect((await setOf(onPhone, w)).completed, isTrue);
      expect(await phoneSync.hasDirty(), isFalse);
    }

    test('过一秒打勾，不会被退回', () => check(tickAfter: const Duration(seconds: 1)));
    test('同一秒内打勾，不会被退回，也不会漏传', () => check(tickAfter: Duration.zero));

    test('手机时间比服务器慢很多：上传后再打勾也不会被退回', () async {
      final (w, s) = await oneSet();
      remote.serverNow = clock.add(const Duration(minutes: 10));
      await onPhone.updateSet(s, reps: 9);
      await phoneSync.syncNow();
      await onPhone.updateSet(s, reps: 10); // 第一次更新后服务器时间比手机快 10 分钟
      await phoneSync.syncNow();
      clock = clock.add(const Duration(seconds: 20));
      await onPhone.setCompleted(s, true);
      await phoneSync.syncNow();
      expect((await setOf(onPhone, w)).completed, isTrue);
      expect(remote.tables['workout_sets']![s]!['completed'], true);
    });

    test('请求超时但其实已到云端：之后打的勾照样保留', () async {
      final (w, s) = await oneSet();
      final hang = Completer<void>();
      remote.afterUpsert = (t) => t == 'workout_sets' ? hang.future : Future.value();
      await expectLater(phoneSync.syncNow(), throwsA(isA<TimeoutException>()));
      remote.afterUpsert = null;
      remote.tables['workout_sets']![s]!['updated_at'] = '2026-12-22T09:30:00+00:00';
      clock = clock.add(const Duration(minutes: 1));
      await onPhone.setCompleted(s, true);
      await phoneSync.syncNow();
      expect((await setOf(onPhone, w)).completed, isTrue);
      expect(remote.tables['workout_sets']![s]!['completed'], true);
      hang.complete();
    });

    test('别的设备更晚的改动仍然会覆盖本机较早的改动', () async {
      final (w, s) = await oneSet();
      await phoneSync.syncNow();
      await webSync.syncNow();
      await onPhone.updateSet(s, weightKg: 81);
      clock = clock.add(const Duration(minutes: 2));
      await onWeb.updateSet(s, weightKg: 90);
      remote.serverNow = clock;
      await webSync.syncNow();
      await phoneSync.syncNow();
      expect((await setOf(onPhone, w)).weightKg, 90);
    });
  });

  test('网络卡死：到时间就放弃，下一轮能正常同步', () async {
    await oneSet();
    final hang = Completer<void>();
    remote.duringUpsert = (_) => hang.future;
    await expectLater(phoneSync.syncNow(), throwsA(isA<TimeoutException>()));
    remote.duringUpsert = null;
    await phoneSync.syncNow();
    expect(await phoneSync.hasDirty(), isFalse);
    hang.complete();
  });

  group('有一条数据云端不收', () {
    test('只留下这一条，其余照常同步；改正后自动补上', () async {
      final w = await onPhone.startWorkout();
      final we = await onPhone.addExercise(w.id, bench, defaultSets: 0);
      final sets = [for (var i = 0; i < 9; i++) await onPhone.addSet(we)];
      for (final s in sets) {
        await onPhone.updateSet(s, weightKg: 60, reps: 8);
      }
      await onPhone.updateSet(sets[4], weightKg: 5000);
      await BodyRepository(phone, userId: () => 'u1', now: () => clock).setWeight(clock, 70);
      remote.reject = (t, r) => t == 'workout_sets' && ((r['weight_kg'] as num?) ?? 0) > 1000;

      Object? error;
      await phoneSync.syncNow().then<void>((_) {}, onError: (Object e) => error = e);
      expect(error, isA<SyncRejectedException>().having((e) => e.count, 'count', 1));
      expect(describeSyncError(error!), allOf(contains('1 条'), contains('训练里的组')));
      expect(remote.tables['workout_sets'], hasLength(8));
      expect(remote.tables['body_metrics'], hasLength(1)); // 排在后面的表没被卡住
      expect(await phoneSync.lastSyncAt(), isNotNull);

      await onPhone.updateSet(sets[4], weightKg: 50);
      await phoneSync.syncNow();
      expect(remote.tables['workout_sets'], hasLength(9));
      expect(await phoneSync.hasDirty(), isFalse);
    });

    test('很多条都不收：不会没完没了地试', () async {
      final w = await onPhone.startWorkout();
      await onPhone.addExercise(w.id, bench, defaultSets: 200);
      var tries = 0;
      remote.reject = (t, r) {
        if (t == 'workout_sets') tries++;
        return t == 'workout_sets';
      };
      await expectLater(phoneSync.syncNow(), throwsA(isA<SyncRejectedException>()));
      expect(tries, lessThan(100));
    });

    test('重量、体重超出云端能存的范围时按上限存', () async {
      final (w, s) = await oneSet();
      await onPhone.updateSet(s, weightKg: 999999);
      expect((await setOf(onPhone, w)).weightKg, WorkoutRepository.maxWeightKg);
      final body = BodyRepository(phone, userId: () => 'u1', now: () => clock);
      await body.setWeight(clock, 7250);
      expect((await body.all()).single.weightKg, BodyRepository.maxWeightKg);
    });

    test('登录失效不是某一行的问题：整轮停下', () async {
      await oneSet();
      remote
        ..code = 'PGRST301'
        ..reject = (_, _) => true;
      await expectLater(phoneSync.syncNow(), throwsA(isA<PostgrestException>()));
    });
  });

  group('备份导入到另一个账号', () {
    late AppDatabase other;
    late SyncService otherSync;
    late WorkoutRepository otherWorkouts;
    setUp(() {
      other = AppDatabase.forTesting(NativeDatabase.memory());
      otherSync = SyncService(other, remote, userId: () => 'u2');
      otherWorkouts = WorkoutRepository(other, userId: () => 'u2', now: () => clock);
      // 云端的权限规则：不能改别人名下的行
      remote
        ..code = '42501'
        ..reject = (t, r) => remote.tables[t]?[r['id']] != null && remote.tables[t]![r['id']]!['user_id'] != r['user_id'];
    });
    tearDown(() => other.close());

    test('变成新账号自己的一份，能正常同步；重复导入不重复；原账号不受影响', () async {
      final plans = PlanRepository(phone, userId: () => 'u1', now: () => clock);
      final gone = await plans.createTemplate('删掉的模板');
      final t = await plans.createTemplate('推日');
      await plans.addTemplateExercise(t, bench);
      final p = await plans.createPlan('推拉腿', 3);
      await plans.setPlanDay(p, 0, t);
      final w = await plans.startFromTemplate(onPhone, t, planId: p);
      final s = (await onPhone.loadWorkout(w.id))!.exercises.single.sets.first;
      await onPhone.updateSet(s.id, weightKg: 60, reps: 8);
      await onPhone.setCompleted(s.id, true);
      await onPhone.finishWorkout(w.id);
      clock = clock.add(const Duration(hours: 1));
      final w2 = await plans.startFromTemplate(onPhone, gone);
      await onPhone.addExercise(w2.id, bench, defaultSets: 1);
      final s2 = (await onPhone.loadWorkout(w2.id))!.exercises.single.sets.first;
      await onPhone.updateSet(s2.id, weightKg: 40, reps: 8);
      await onPhone.setCompleted(s2.id, true);
      await onPhone.finishWorkout(w2.id);
      await plans.deleteTemplate(gone);
      await phoneSync.syncNow();
      final backup = await phoneSync.exportAll();
      final before = remote.tables['workouts']!.length;

      await otherSync.importAll(backup);
      await otherSync.importAll(backup);
      await otherSync.syncNow();
      expect(await otherSync.hasDirty(), isFalse);

      final list = await otherWorkouts.watchCompleted().first;
      expect(list, hasLength(2));
      expect(list.map((v) => v.volume), [320, 480]);
      final otherPlans = PlanRepository(other, userId: () => 'u2', now: () => clock);
      final tpl = (await otherPlans.watchTemplates().first).single;
      expect(tpl.template.name, '推日');
      expect(tpl.template.id, isNot(t));
      expect(tpl.exercises.single.exerciseId, bench);
      expect((await otherPlans.watchPlans().first).single.dayAt(0)?.templateId, tpl.template.id);
      expect(list.last.workout.sourceTemplateId, tpl.template.id);
      expect(list.first.workout.sourceTemplateId, isNull); // 来源模板不在备份里 → 留空
      expect(remote.tables['workouts'], hasLength(before + 2));
      expect(remote.tables['workouts']![w.id]!['user_id'], 'u1');
    });

    test('导回自己的账号：id 不变', () async {
      final (w, _) = await oneSet();
      final backup = await phoneSync.exportAll();
      await webSync.importAll(backup);
      expect(await onWeb.loadWorkout(w), isNotNull);
    });
  });

  group('训练由哪台设备在练', () {
    test('在手机上开始：手机负责，网页拉到数据也不负责', () async {
      final (w, _) = await oneSet();
      await phoneSync.syncNow();
      await webSync.syncNow();
      expect(await onPhone.ownsWorkout(w), isTrue);
      expect(await onWeb.ownsWorkout(w), isFalse);
      await phoneSync.syncNow(); // 拉回自己推上去的内容，不算别的设备改的
      await phoneSync.syncNow();
      expect(await onPhone.ownsWorkout(w), isTrue);
    });

    test('换到网页上接着练：网页负责，手机同步后就不再负责', () async {
      final (w, s) = await oneSet();
      await phoneSync.syncNow();
      await webSync.syncNow();
      clock = clock.add(const Duration(minutes: 3));
      remote.serverNow = clock;
      await onWeb.setCompleted(s, true);
      expect(await onWeb.ownsWorkout(w), isTrue);
      await webSync.syncNow();
      await phoneSync.syncNow();
      expect(await onPhone.ownsWorkout(w), isFalse);
    });

    test('丢了同步记录后完整重拉，内容没变就不算别的设备改的', () async {
      final (w, _) = await oneSet();
      await phoneSync.syncNow();
      await phoneSync.syncNow();
      await phone.customStatement("DELETE FROM sync_states WHERE key LIKE 'cursor:%'");
      await phoneSync.syncNow();
      expect(await onPhone.ownsWorkout(w), isTrue);
    });
  });
}
