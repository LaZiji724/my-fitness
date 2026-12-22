// ignore_for_file: prefer_initializing_formals
import 'dart:async';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import 'package:my_fitness/core/db/app_database.dart';
import 'package:my_fitness/features/exercises/exercise.dart';
import 'package:my_fitness/features/plan/plan_math.dart';
import 'package:my_fitness/features/workout/workout_repository.dart';

/// 分区顺序：热身 → 正式训练 → 放松；同一分区内保持原顺序。
const kSectionOrder = ['warmup', 'main', 'cooldown'];

List<T> sortedBySection<T>(Iterable<T> items, String Function(T) section, int Function(T) position) {
  int rank(String s) {
    final i = kSectionOrder.indexOf(s);
    return i < 0 ? 1 : i;
  }

  final list = items.toList();
  list.sort((a, b) {
    final r = rank(section(a)).compareTo(rank(section(b)));
    return r != 0 ? r : position(a).compareTo(position(b));
  });
  return list;
}

class TemplateView {
  const TemplateView(this.template, this.exercises);
  final Template template;
  final List<TemplateExercise> exercises;
}

class PlanView {
  const PlanView(this.plan, this.days);
  final Plan plan;

  /// 长度恒等于 plan.cycleDays；没有绑定模板的天为 null（休息日）。
  final List<PlanDay?> days;

  PlanDay? dayAt(int index) => index >= 0 && index < days.length ? days[index] : null;
}

/// 模板与计划的本地存取。所有删除都是软删除，方便以后同步。
class PlanRepository {
  PlanRepository(
    this._db, {
    required String Function() userId,
    DateTime Function()? now,
  })  : _userId = userId,
        _now = now ?? DateTime.now;

  final AppDatabase _db;
  final String Function() _userId;
  final DateTime Function() _now;
  static const _uuid = Uuid();

  // ------------------------------------------------------------------ 模板

  Stream<List<TemplateView>> watchTemplates() {
    final changes = _db.tableUpdates(TableUpdateQuery.onAllTables([_db.templates, _db.templateExercises]));
    return _reloading(changes, () => _loadTemplates());
  }

  Future<List<TemplateView>> _loadTemplates() async {
    final ts = await (_db.select(_db.templates)
          ..where((t) => t.deletedAt.isNull() & t.userId.equals(_userId()))
          ..orderBy([(t) => OrderingTerm.asc(t.sortOrder), (t) => OrderingTerm.desc(t.createdAt)]))
        .get();
    if (ts.isEmpty) return const [];
    final es = await (_db.select(_db.templateExercises)
          ..where((e) => e.templateId.isIn(ts.map((t) => t.id)) & e.deletedAt.isNull())
          ..orderBy([(e) => OrderingTerm.asc(e.position)]))
        .get();
    return [for (final t in ts) TemplateView(t, es.where((e) => e.templateId == t.id).toList())];
  }

  Stream<TemplateView?> watchTemplate(String id) =>
      watchTemplates().map((all) => all.where((t) => t.template.id == id).firstOrNull);

  Future<List<TemplateView>> listTemplates() => _loadTemplates();

  Future<TemplateView?> getTemplate(String id) async =>
      (await _loadTemplates()).where((t) => t.template.id == id).firstOrNull;

  Future<String> createTemplate(String name) async {
    final t = _now();
    final id = _uuid.v4();
    await _db.into(_db.templates).insert(TemplatesCompanion.insert(
          id: id,
          createdAt: t,
          updatedAt: t,
          userId: _userId(),
          name: name.trim().isEmpty ? '未命名模板' : name.trim(),
        ));
    return id;
  }

  Future<void> renameTemplate(String id, String name) async {
    final t = _now();
    await (_db.update(_db.templates)..where((x) => x.id.equals(id))).write(TemplatesCompanion(
      name: Value(name.trim().isEmpty ? '未命名模板' : name.trim()),
      updatedAt: Value(t),
      dirty: const Value(true),
    ));
  }

  Future<void> deleteTemplate(String id) async {
    final t = _now();
    await _db.transaction(() async {
      await (_db.update(_db.templateExercises)
            ..where((e) => e.templateId.equals(id) & e.deletedAt.isNull()))
          .write(TemplateExercisesCompanion(deletedAt: Value(t), updatedAt: Value(t), dirty: const Value(true)));
      await (_db.update(_db.templates)..where((x) => x.id.equals(id))).write(
          TemplatesCompanion(deletedAt: Value(t), updatedAt: Value(t), dirty: const Value(true)));
      // 计划里引用它的天变成休息日
      await (_db.update(_db.planDays)..where((d) => d.templateId.equals(id) & d.deletedAt.isNull()))
          .write(PlanDaysCompanion(templateId: const Value(null), updatedAt: Value(t), dirty: const Value(true)));
    });
  }

  /// 往模板里加一个动作。传入 [dose]（详情页里设置的模块、计量方式、组数、次数 / 秒数、负重）时照它写；
  /// 否则传入 [exercise] 时按它当前的记录方式和建议量预填：按时间的写每组秒数，按次数的写次数范围。
  Future<void> addTemplateExercise(
    String templateId,
    String exerciseId, {
    Exercise? exercise,
    ExerciseDose? dose,
  }) async {
    final t = _now();
    final timed = dose?.timed ?? exercise?.isTimed ?? false;
    final reps = dose?.reps ?? exercise?.defaultReps;
    final existing = await (_db.select(_db.templateExercises)
          ..where((e) => e.templateId.equals(templateId) & e.deletedAt.isNull()))
        .get();
    await _db.into(_db.templateExercises).insert(TemplateExercisesCompanion.insert(
          id: _uuid.v4(),
          createdAt: t,
          updatedAt: t,
          userId: _userId(),
          templateId: templateId,
          exerciseId: exerciseId,
          position: existing.length,
          section: Value(dose?.section.key ?? 'main'),
          targetSets: Value((dose?.sets ?? exercise?.defaultSets ?? 3).clamp(1, 50)),
          repsMin: timed ? const Value(null) : Value(reps ?? 8),
          repsMax: timed ? const Value(null) : Value(reps ?? 12),
          targetDurationSec: timed ? Value(dose?.seconds ?? exercise?.defaultSeconds ?? 30) : const Value(null),
          targetWeightKg: Value(dose?.weightKg),
          restSec: Value(dose?.restSec?.clamp(0, 3600)),
        ));
    await _touchTemplate(templateId, t);
  }

  Future<void> updateTemplateExercise(
    String id, {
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
  }) async {
    final t = _now();
    await (_db.update(_db.templateExercises)..where((e) => e.id.equals(id))).write(
      TemplateExercisesCompanion(
        section: section == null ? const Value.absent() : Value(section),
        targetSets: targetSets == null ? const Value.absent() : Value(targetSets.clamp(1, 50)),
        repsMin: repsMin == null ? const Value.absent() : Value(repsMin.clamp(1, 999)),
        repsMax: repsMax == null ? const Value.absent() : Value(repsMax.clamp(1, 999)),
        restSec: restSec == null ? const Value.absent() : Value(restSec.clamp(0, 3600)),
        warmupSets: warmupSets == null ? const Value.absent() : Value(warmupSets.clamp(0, 10)),
        targetDurationSec: clearDuration
            ? const Value(null)
            : (targetDurationSec == null ? const Value.absent() : Value(targetDurationSec.clamp(1, 36000))),
        targetWeightKg: clearWeight
            ? const Value(null)
            : (targetWeightKg == null ? const Value.absent() : Value(targetWeightKg.clamp(0, 1000).toDouble())),
        updatedAt: Value(t),
        dirty: const Value(true),
      ),
    );
  }

  Future<void> removeTemplateExercise(String id) async {
    final t = _now();
    await (_db.update(_db.templateExercises)..where((e) => e.id.equals(id))).write(
        TemplateExercisesCompanion(deletedAt: Value(t), updatedAt: Value(t), dirty: const Value(true)));
  }

  /// 按拖动后的顺序保存模板里的动作：[order] 是排好的 (动作 id, 所在分区)，位置就是下标。
  /// 只改真的变了的行（并标记待同步），模板里没出现在 [order] 里的动作不动。
  Future<void> reorderTemplateExercises(String templateId, List<({String id, String section})> order) async {
    final t = _now();
    await _db.transaction(() async {
      final rows = await (_db.select(_db.templateExercises)
            ..where((e) => e.templateId.equals(templateId) & e.deletedAt.isNull()))
          .get();
      final byId = {for (final r in rows) r.id: r};
      var changed = false;
      for (final (i, slot) in order.indexed) {
        final row = byId[slot.id];
        if (row == null || (row.position == i && row.section == slot.section)) continue;
        changed = true;
        await (_db.update(_db.templateExercises)..where((e) => e.id.equals(slot.id))).write(
          TemplateExercisesCompanion(
            position: Value(i),
            section: Value(slot.section),
            updatedAt: Value(t),
            dirty: const Value(true),
          ),
        );
      }
      if (changed) await _touchTemplate(templateId, t);
    });
  }

  Future<void> _touchTemplate(String id, DateTime t) =>
      (_db.update(_db.templates)..where((x) => x.id.equals(id)))
          .write(TemplatesCompanion(updatedAt: Value(t), dirty: const Value(true)));

  /// 把一次已完成的训练存成模板：每个动作的组数取完成的正式组数。
  Future<String> templateFromWorkout(WorkoutView view, String name) async {
    final id = await createTemplate(name);
    final t = _now();
    var pos = 0;
    for (final b in view.exercises) {
      final working = b.sets.where((s) => s.completed && s.kind != 'warmup').toList();
      if (working.isEmpty) continue;
      final reps = working.map((s) => s.reps ?? 0).where((r) => r > 0).toList()..sort();
      await _db.into(_db.templateExercises).insert(TemplateExercisesCompanion.insert(
            id: _uuid.v4(),
            createdAt: t,
            updatedAt: t,
            userId: _userId(),
            templateId: id,
            exerciseId: b.exercise.exerciseId,
            position: pos++,
            targetSets: Value(working.length.clamp(1, 50)),
            repsMin: Value(reps.isEmpty ? null : reps.first),
            repsMax: Value(reps.isEmpty ? null : reps.last),
            restSec: Value(b.exercise.restSec),
            section: Value(b.exercise.section),
          ));
    }
    return id;
  }

  /// 按模板开始一次训练：组数、次数与休息时间来自模板，模板没写重量时借用上次的记录。
  /// 整个过程放在一个事务里：快速连点两下也只会开始一次，动作不会加两遍。
  /// [adjust] 可在开练前改写要练的量（首页预览里对今天的修改），不会写回模板。
  Future<Workout> startFromTemplate(
    WorkoutRepository workouts,
    String templateId, {
    String? planId,
    Map<String, Exercise>? exercises,
    TemplateView Function(TemplateView view)? adjust,
  }) =>
      _db.transaction(() async {
        var tv = await getTemplate(templateId);
        if (tv == null) throw StateError('模板不存在');
        // 首页「今天这次」的临时修改只在这里叠加到本次训练上，模板本身不动
        if (adjust != null) tv = adjust(tv);
        final existing = await workouts.activeWorkout();
        if (existing != null) return existing;
        String? programId;
        if (planId != null) {
          programId = (await (_db.select(_db.plans)..where((p) => p.id.equals(planId))).getSingleOrNull())?.sourceProgramId;
        }
        final w = await workouts.startWorkout(
            name: tv.template.name, templateId: templateId, planId: planId, programId: programId);
        for (final e in sortedBySection(tv.exercises, (e) => e.section, (e) => e.position)) {
          final ex = exercises?[e.exerciseId];
          await workouts.addExercise(
            w.id,
            e.exerciseId,
            tracking: ex?.trackingType,
            fallbackReps: ex?.defaultReps,
            fallbackSeconds: ex?.defaultSeconds,
            section: e.section,
            defaultSets: e.targetSets,
            exactSets: true,
            defaultReps: e.repsMin,
            restSec: e.restSec,
            warmupSets: e.warmupSets,
            defaultDurationSec: e.targetDurationSec,
            defaultWeightKg: e.targetWeightKg,
            note: e.note,
          );
        }
        return w;
      });

  // ------------------------------------------------------------------ 计划

  Future<List<PlanView>> _loadPlans() async {
    final ps = await (_db.select(_db.plans)
          ..where((p) => p.deletedAt.isNull() & p.userId.equals(_userId()))
          ..orderBy([(p) => OrderingTerm.desc(p.isActive), (p) => OrderingTerm.desc(p.createdAt)]))
        .get();
    if (ps.isEmpty) return const [];
    final ds = await (_db.select(_db.planDays)
          ..where((d) => d.planId.isIn(ps.map((p) => p.id)) & d.deletedAt.isNull()))
        .get();
    return [
      for (final p in ps)
        PlanView(p, [
          for (var i = 0; i < p.cycleDays; i++)
            ds.where((d) => d.planId == p.id && d.dayIndex == i).firstOrNull,
        ]),
    ];
  }

  Stream<List<PlanView>> watchPlans() {
    final changes = _db.tableUpdates(TableUpdateQuery.onAllTables([_db.plans, _db.planDays]));
    return _reloading(changes, _loadPlans);
  }

  Future<PlanView?> getPlan(String id) async =>
      (await _loadPlans()).where((p) => p.plan.id == id).firstOrNull;

  Future<String> createPlan(String name, int cycleDays, {DateTime? startDate, String? sourceProgramId}) async {
    final t = _now();
    final id = _uuid.v4();
    final hasActive = (await _loadPlans()).any((p) => p.plan.isActive);
    await _db.into(_db.plans).insert(PlansCompanion.insert(
          id: id,
          createdAt: t,
          updatedAt: t,
          userId: _userId(),
          name: name.trim().isEmpty ? '未命名计划' : name.trim(),
          cycleDays: cycleDays.clamp(1, 28),
          startDate: WorkoutRepository.dateKey(startDate ?? t),
          isActive: Value(!hasActive),
          sourceProgramId: Value(sourceProgramId),
        ));
    return id;
  }

  Future<void> renamePlan(String id, String name) async {
    final t = _now();
    await (_db.update(_db.plans)..where((p) => p.id.equals(id))).write(PlansCompanion(
      name: Value(name.trim().isEmpty ? '未命名计划' : name.trim()),
      updatedAt: Value(t),
      dirty: const Value(true),
    ));
  }

  /// 改循环天数；缩短时超出的天被丢弃。
  Future<void> setCycleDays(String id, int cycleDays) async {
    final t = _now();
    final n = cycleDays.clamp(1, 28);
    await _db.transaction(() async {
      await (_db.update(_db.plans)..where((p) => p.id.equals(id)))
          .write(PlansCompanion(cycleDays: Value(n), updatedAt: Value(t), dirty: const Value(true)));
      await (_db.update(_db.planDays)
            ..where((d) => d.planId.equals(id) & d.dayIndex.isBiggerOrEqualValue(n) & d.deletedAt.isNull()))
          .write(PlanDaysCompanion(deletedAt: Value(t), updatedAt: Value(t), dirty: const Value(true)));
    });
  }

  /// 设置计划第 [dayIndex] 天的模板；[templateId] 为 null 表示休息。
  Future<void> setPlanDay(String planId, int dayIndex, String? templateId) async {
    final t = _now();
    final existing = await (_db.select(_db.planDays)
          ..where((d) => d.planId.equals(planId) & d.dayIndex.equals(dayIndex) & d.deletedAt.isNull()))
        .getSingleOrNull();
    if (existing != null) {
      await (_db.update(_db.planDays)..where((d) => d.id.equals(existing.id))).write(PlanDaysCompanion(
        templateId: Value(templateId),
        updatedAt: Value(t),
        dirty: const Value(true),
      ));
    } else {
      await _db.into(_db.planDays).insert(PlanDaysCompanion.insert(
            id: _uuid.v4(),
            createdAt: t,
            updatedAt: t,
            userId: _userId(),
            planId: planId,
            dayIndex: dayIndex,
            templateId: Value(templateId),
          ));
    }
  }

  /// 设为当前计划，并从今天开始作为第 1 天。同一时刻只有一个当前计划。
  ///
  /// 来自计划库的计划是「周一到周日」的固定周安排，所以起点对齐到所在周的周一，保证每节课落在设定的星期几。
  Future<void> activatePlan(String id, {DateTime? startFrom}) async {
    final t = _now();
    final plan = await (_db.select(_db.plans)..where((p) => p.id.equals(id))).getSingleOrNull();
    final start = plan?.sourceProgramId != null ? mondayOf(startFrom ?? t) : (startFrom ?? t);
    await _db.transaction(() async {
      await (_db.update(_db.plans)
            ..where((p) => p.isActive.equals(true) & p.deletedAt.isNull() & p.userId.equals(_userId())))
          .write(PlansCompanion(isActive: const Value(false), updatedAt: Value(t), dirty: const Value(true)));
      await (_db.update(_db.plans)..where((p) => p.id.equals(id))).write(PlansCompanion(
        isActive: const Value(true),
        startDate: Value(WorkoutRepository.dateKey(start)),
        updatedAt: Value(t),
        dirty: const Value(true),
      ));
    });
  }

  Future<void> deactivatePlan(String id) async {
    final t = _now();
    await (_db.update(_db.plans)..where((p) => p.id.equals(id)))
        .write(PlansCompanion(isActive: const Value(false), updatedAt: Value(t), dirty: const Value(true)));
  }

  Future<void> deletePlan(String id) async {
    final t = _now();
    await _db.transaction(() async {
      await (_db.update(_db.planDays)..where((d) => d.planId.equals(id) & d.deletedAt.isNull()))
          .write(PlanDaysCompanion(deletedAt: Value(t), updatedAt: Value(t), dirty: const Value(true)));
      await (_db.update(_db.plans)..where((p) => p.id.equals(id))).write(PlansCompanion(
          isActive: const Value(false), deletedAt: Value(t), updatedAt: Value(t), dirty: const Value(true)));
    });
  }

  // ------------------------------------------------------------------ 工具

  /// 先推一次当前数据，之后每次相关表变化都重新加载并推送。
  Stream<T> _reloading<T>(Stream<Set<TableUpdate>> changes, Future<T> Function() load) {
    late final StreamController<T> controller;
    StreamSubscription<Set<TableUpdate>>? sub;
    var seq = 0;

    Future<void> emit() async {
      final mine = ++seq;
      try {
        final v = await load();
        if (!controller.isClosed && mine == seq) controller.add(v);
      } catch (e, st) {
        if (!controller.isClosed) controller.addError(e, st);
      }
    }

    controller = StreamController<T>(
      onListen: () {
        sub = changes.listen((_) => emit());
        emit();
      },
      onCancel: () => sub?.cancel(),
    );
    return controller.stream;
  }
}
