// ignore_for_file: prefer_initializing_formals
import 'dart:async';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import 'package:my_fitness/core/db/app_database.dart';
import 'package:my_fitness/features/exercises/exercise.dart';
import 'package:my_fitness/features/workout/workout_math.dart';
import 'package:my_fitness/features/workout/workout_owner.dart';

/// 一个动作及其所有组。
class ExerciseBlock {
  const ExerciseBlock(this.exercise, this.sets);
  final WorkoutExercise exercise;
  final List<WorkoutSet> sets;
}

/// 一次训练的完整视图。
class WorkoutView {
  const WorkoutView(this.workout, this.exercises);
  final Workout workout;
  final List<ExerciseBlock> exercises;

  Iterable<SetEntry> get entries => exercises.expand((b) => b.sets).map(
        (s) => SetEntry(
            weightKg: s.weightKg, reps: s.reps, kind: s.kind, completed: s.completed),
      );

  double get volume => volumeOf(entries);
  int get setCount => workingSetCount(entries);

  /// 至少完成了一组（热身组也算）。一组都没做的暂停训练不进统计和日历。
  bool get hasCompleted => exercises.any((b) => b.sets.any((s) => s.completed));

  /// 还没做的组数（结束或自动暂停后都会保留，继续训练时接着做）。
  int get unfinishedCount => exercises.fold(0, (n, b) => n + b.sets.where((s) => !s.completed).length);
}

/// 训练结束时的总结。
class WorkoutSummary {
  const WorkoutSummary({
    required this.workoutId,
    required this.duration,
    required this.volume,
    required this.setCount,
    required this.exerciseCount,
    required this.prs,
    this.auto = false,
    this.paused = false,
    this.unfinished = 0,
  });

  final String workoutId;
  final Duration duration;
  final double volume;
  final int setCount;
  final int exerciseCount;

  /// 本次打破的纪录：动作 id → 纪录类型
  final Map<String, Set<PrKind>> prs;

  /// 是不是长时间没有操作、由应用自动结束的
  final bool auto;

  /// 是不是自动暂停（没做完的都还留着，今天可以接着练）
  final bool paused;

  /// 暂停时还没做的组数
  final int unfinished;
}

/// 某个动作在一次训练里做了什么（只有已完成的组）。
class ExerciseSession {
  const ExerciseSession(this.workout, this.sets);
  final Workout workout;
  final List<WorkoutSet> sets;
}

/// 修改历史训练时的一组。[id] 为空表示新加的组。
class SetEdit {
  const SetEdit({this.id, required this.kind, required this.completed, this.weightKg, this.reps, this.durationSec});
  final String? id;
  final String kind;
  final bool completed;
  final double? weightKg;
  final int? reps;
  final int? durationSec;
}

class WorkoutRepository {
  WorkoutRepository(
    this._db, {
    required String Function() userId,
    DateTime Function()? now,
  })  : _userId = userId,
        _now = now ?? DateTime.now;

  final AppDatabase _db;
  final String Function() _userId;
  final DateTime Function() _now;
  static const _uuid = Uuid();

  /// 云端能存的最大重量；手滑多按了几个 0 时按它截断，免得这一组传不上去。
  static const double maxWeightKg = 99999.99;

  static String dateKey(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  /// 这天的训练还能不能继续：只有今天和昨天的可以，更早的不行。
  static bool canResumeDate(String localDate, DateTime now) =>
      localDate == dateKey(now) || localDate == dateKey(DateTime(now.year, now.month, now.day - 1));

  /// 这台设备刚动过正在进行的训练：记下来，只有它负责长时间没操作时的自动暂停。
  Future<void> _claim() => WorkoutOwner.claim(_db, _userId());

  /// 正在进行的这次训练是不是由这台设备在练。
  Future<bool> ownsWorkout(String workoutId) => WorkoutOwner.owns(_db, _userId(), workoutId);

  // ---------------------------------------------------------------- 开始 / 恢复

  /// 当前进行中的训练（没有结束时间）。App 被杀掉后重新打开仍能恢复。
  Future<Workout?> activeWorkout() => (_db.select(_db.workouts)
        ..where((w) => w.endedAt.isNull() & w.deletedAt.isNull() & w.userId.equals(_userId()))
        ..orderBy([(w) => OrderingTerm.desc(w.startedAt)])
        ..limit(1))
      .getSingleOrNull();

  /// 开始一次训练；若已有进行中的训练则直接返回它。
  /// 查和建放在同一个事务里：快速连点两下也只会建出一次训练。
  Future<Workout> startWorkout({String? name, String? templateId, String? planId, String? programId}) =>
      _db.transaction(() async {
        final existing = await activeWorkout();
        if (existing != null) return existing;
        final t = _now();
        final row = WorkoutsCompanion.insert(
          id: _uuid.v4(),
          createdAt: t,
          updatedAt: t,
          userId: _userId(),
          startedAt: t,
          localDate: dateKey(t),
          name: Value(name),
          sourceTemplateId: Value(templateId),
          planId: Value(planId),
          sourceProgramId: Value(programId),
        );
        await _db.into(_db.workouts).insert(row);
        await _claim();
        return (_db.select(_db.workouts)..where((w) => w.id.equals(row.id.value))).getSingle();
      });

  /// 进行中训练的实时视图：任何相关表变化都会重新推送。
  Stream<WorkoutView?> watchActive() {
    late final StreamController<WorkoutView?> controller;
    StreamSubscription<Set<TableUpdate>>? sub;
    var seq = 0;

    Future<void> emit() async {
      final mine = ++seq;
      try {
        final view = await _loadActive();
        // 丢弃过期结果：更新很密集时，只保留最后一次查询
        if (!controller.isClosed && mine == seq) controller.add(view);
      } catch (e, st) {
        if (!controller.isClosed) controller.addError(e, st);
      }
    }

    controller = StreamController<WorkoutView?>(
      onListen: () {
        emit();
        sub = _db
            .tableUpdates(TableUpdateQuery.onAllTables(
                [_db.workouts, _db.workoutExercises, _db.workoutSets]))
            .listen((_) => emit());
      },
      onCancel: () => sub?.cancel(),
    );
    return controller.stream;
  }

  Future<WorkoutView?> _loadActive() async {
    final w = await activeWorkout();
    return w == null ? null : loadWorkout(w.id);
  }

  Future<WorkoutView?> loadWorkout(String workoutId) async {
    final w = await (_db.select(_db.workouts)
          ..where((t) => t.id.equals(workoutId) & t.deletedAt.isNull()))
        .getSingleOrNull();
    if (w == null) return null;
    final exercises = await (_db.select(_db.workoutExercises)
          ..where((t) => t.workoutId.equals(workoutId) & t.deletedAt.isNull())
          ..orderBy([(t) => OrderingTerm.asc(t.position)]))
        .get();
    final ids = exercises.map((e) => e.id).toList();
    final sets = ids.isEmpty
        ? <WorkoutSet>[]
        : await (_db.select(_db.workoutSets)
              ..where((t) => t.workoutExerciseId.isIn(ids) & t.deletedAt.isNull())
              ..orderBy([(t) => OrderingTerm.asc(t.setIndex)]))
            .get();
    // 分区顺序：热身 → 正式训练 → 放松（同一分区内按加入顺序）
    const order = ['warmup', 'main', 'cooldown'];
    int rank(String s) => order.contains(s) ? order.indexOf(s) : 1;
    final sorted = [...exercises]..sort((a, b) {
        final r = rank(a.section).compareTo(rank(b.section));
        return r != 0 ? r : a.position.compareTo(b.position);
      });
    return WorkoutView(
      w,
      [for (final e in sorted) ExerciseBlock(e, sets.where((s) => s.workoutExerciseId == e.id).toList())],
    );
  }

  /// 训练中给动作换分区（热身 / 正式 / 放松）。
  Future<void> setSection(String workoutExerciseId, String section) async {
    await (_db.update(_db.workoutExercises)..where((e) => e.id.equals(workoutExerciseId))).write(
        WorkoutExercisesCompanion(section: Value(section), updatedAt: Value(_now()), dirty: const Value(true)));
    await _claim();
  }

  /// 训练中改某个动作的组间休息（秒）；之后每组完成都按新的时间倒计时。
  Future<void> setRestSec(String workoutExerciseId, int restSec) async {
    await (_db.update(_db.workoutExercises)..where((e) => e.id.equals(workoutExerciseId))).write(
        WorkoutExercisesCompanion(restSec: Value(restSec.clamp(0, 3600)), updatedAt: Value(_now()), dirty: const Value(true)));
    await _claim();
  }

  /// 训练中把动作在「按次数 / 按时间」之间切换后，给还没完成的组补上对应的目标量。
  Future<void> retargetSets(String workoutExerciseId, {required bool timed, int? seconds, int? reps}) async {
    final t = _now();
    final sets = await (_db.select(_db.workoutSets)
          ..where((s) => s.workoutExerciseId.equals(workoutExerciseId) & s.deletedAt.isNull() & s.completed.equals(false)))
        .get();
    for (final s in sets) {
      await (_db.update(_db.workoutSets)..where((x) => x.id.equals(s.id))).write(WorkoutSetsCompanion(
        durationSec: timed ? Value(s.durationSec ?? seconds ?? 30) : const Value.absent(),
        reps: timed ? const Value.absent() : Value(s.reps ?? reps ?? 10),
        updatedAt: Value(t),
        dirty: const Value(true),
      ));
    }
    await _claim();
  }

  // ---------------------------------------------------------------- 动作与组

  /// 往训练里加一个动作，默认带 [defaultSets] 组，并预填“上次这个动作”的重量与次数。
  ///
  /// [exactSets] 为 true 时（来自模板、计划库）组数以 [defaultSets] 为准，写明的次数 / 秒数 / 重量也以它为准，
  /// 没写明的才借用上次；上次做的组比这次少时，多出来的组沿用上次最后一个正式组的重量。
  /// [explicitDose] 为 true 时（详情页里手动设的）次数 / 秒数同样以设的为准。
  /// [warmupSets] 个热身组排在正式组前面；[defaultDurationSec] 给按时间的动作预填每组秒数；
  /// [note] 是这个动作的要点，会显示在训练页。
  /// [tracking] 是该动作当前生效的记录方式（已含用户的次数 / 时间偏好）：按时间的只预填秒数，按次数的只预填次数；
  /// 计划里写的目标与它不一致时，改用 [fallbackReps] / [fallbackSeconds]（动作自带的建议量）。
  /// [section] 是分区：warmup 热身 / main 正式训练 / cooldown 放松。
  Future<String> addExercise(
    String workoutId,
    String exerciseId, {
    int defaultSets = 3,
    bool exactSets = false,
    int? defaultReps,
    int? restSec,
    int warmupSets = 0,
    int? defaultDurationSec,
    double? defaultWeightKg,
    String? note,
    TrackingType? tracking,
    int? fallbackReps,
    int? fallbackSeconds,
    String section = 'main',
    bool explicitDose = false,
  }) async {
    final t = _now();
    final timed = tracking == TrackingType.duration;
    final repsTracked = tracking != null && !timed;
    // 写明了的量优先于上次的记录；没写明时才是「上次 → 动作自带的建议量」
    final fixedReps = explicitDose || exactSets ? defaultReps : null;
    final fixedSeconds = explicitDose || exactSets ? defaultDurationSec : null;
    if (timed) defaultDurationSec ??= fallbackSeconds ?? 30;
    if (repsTracked) defaultReps ??= fallbackReps;
    // 排到最后一个动作后面（不能用个数：删过中间的动作后会和最后一个撞号）
    final maxPosition = _db.workoutExercises.position.max();
    final position = await (_db.selectOnly(_db.workoutExercises)
          ..addColumns([maxPosition])
          ..where(_db.workoutExercises.workoutId.equals(workoutId) &
              _db.workoutExercises.deletedAt.isNull()))
        .map((r) => (r.read(maxPosition) ?? -1) + 1)
        .getSingle();
    final last = await lastPerformance(exerciseId, excludeWorkoutId: workoutId);
    final weId = _uuid.v4();
    await _db.transaction(() async {
      await _db.into(_db.workoutExercises).insert(WorkoutExercisesCompanion.insert(
            id: weId,
            createdAt: t,
            updatedAt: t,
            userId: _userId(),
            workoutId: workoutId,
            exerciseId: exerciseId,
            position: position,
            restSec: Value(restSec),
            note: Value(note),
            section: Value(section),
          ));
      final n = exactSets || last.isEmpty ? defaultSets + warmupSets : last.length;
      final lastWarmups = last.where((s) => s.kind == 'warmup').toList();
      final lastWorking = last.where((s) => s.kind != 'warmup').toList();
      // 这次的第 i 组对应上次的哪一组。上次没打勾的组不在记录里，所以热身和正式组要各对各的，
      // 不能直接按顺序对，否则热身组会带出正式组的重量。
      WorkoutSet? previousFor(int i) {
        if (!exactSets) return i < last.length ? last[i] : null;
        if (warmupSets == 0) return i < last.length ? last[i] : lastWorking.lastOrNull;
        if (i < warmupSets) return i < lastWarmups.length ? lastWarmups[i] : null;
        final j = i - warmupSets;
        return j < lastWorking.length ? lastWorking[j] : lastWorking.lastOrNull;
      }

      for (var i = 0; i < n; i++) {
        final prev = previousFor(i);
        // 来自计划的动作：热身组固定排在最前；其余组不继承上次的「热身」类型
        final kind = warmupSets > 0 && exactSets
            ? (i < warmupSets ? 'warmup' : (i - warmupSets < lastWorking.length ? prev!.kind : 'normal'))
            : (i < last.length ? prev!.kind : 'normal');
        final warm = kind == 'warmup';
        await _db.into(_db.workoutSets).insert(WorkoutSetsCompanion.insert(
              id: _uuid.v4(),
              createdAt: t,
              updatedAt: t,
              userId: _userId(),
              workoutExerciseId: weId,
              setIndex: i,
              kind: Value(kind),
              // 指定了负重（详情页添加动作 / 模板里设了）就用它；热身组仍沿用上次的重量
              weightKg: Value(warm ? prev?.weightKg : (defaultWeightKg ?? prev?.weightKg)),
              // 写明的次数 / 秒数以写的为准，不再被上次的记录盖掉
              reps: Value(timed ? null : (fixedReps ?? prev?.reps ?? defaultReps)),
              durationSec: Value(repsTracked ? null : (fixedSeconds ?? prev?.durationSec ?? defaultDurationSec)),
            ));
      }
      await _claim();
    });
    return weId;
  }

  /// 删掉一个动作和它的组。返回一起删掉的组 id，给 [restoreExercise] 撤销用。
  Future<List<String>> removeExercise(String workoutExerciseId) async {
    final setIds = await _markExerciseDeleted(workoutExerciseId);
    await _claim();
    return setIds;
  }

  /// 只标记删除，不动「哪台设备在练」：改历史训练时也用它。
  Future<List<String>> _markExerciseDeleted(String workoutExerciseId) async {
    final t = _now();
    return _db.transaction(() async {
      final setIds = await (_db.selectOnly(_db.workoutSets)
            ..addColumns([_db.workoutSets.id])
            ..where(_db.workoutSets.workoutExerciseId.equals(workoutExerciseId) & _db.workoutSets.deletedAt.isNull()))
          .map((r) => r.read(_db.workoutSets.id)!)
          .get();
      await (_db.update(_db.workoutSets)
            ..where((s) => s.workoutExerciseId.equals(workoutExerciseId) & s.deletedAt.isNull()))
          .write(WorkoutSetsCompanion(deletedAt: Value(t), updatedAt: Value(t), dirty: const Value(true)));
      await (_db.update(_db.workoutExercises)..where((e) => e.id.equals(workoutExerciseId))).write(
          WorkoutExercisesCompanion(deletedAt: Value(t), updatedAt: Value(t), dirty: const Value(true)));
      return setIds;
    });
  }

  /// 撤销 [removeExercise]：动作和当时一起删掉的组原样回来，已完成的仍是完成。
  Future<void> restoreExercise(String workoutExerciseId, List<String> setIds) async {
    final t = _now();
    await _db.transaction(() async {
      await (_db.update(_db.workoutExercises)..where((e) => e.id.equals(workoutExerciseId))).write(
          WorkoutExercisesCompanion(deletedAt: const Value(null), updatedAt: Value(t), dirty: const Value(true)));
      await (_db.update(_db.workoutSets)..where((s) => s.id.isIn(setIds))).write(
          WorkoutSetsCompanion(deletedAt: const Value(null), updatedAt: Value(t), dirty: const Value(true)));
      await _claim();
    });
  }

  /// 加一组，默认复制上一组的重量和次数（热身组不复制类型）。
  Future<String> addSet(String workoutExerciseId) async {
    final sets = await (_db.select(_db.workoutSets)
          ..where((s) => s.workoutExerciseId.equals(workoutExerciseId) & s.deletedAt.isNull())
          ..orderBy([(s) => OrderingTerm.asc(s.setIndex)]))
        .get();
    final prev = sets.isEmpty ? null : sets.last;
    final t = _now();
    final id = _uuid.v4();
    await _db.into(_db.workoutSets).insert(WorkoutSetsCompanion.insert(
          id: id,
          createdAt: t,
          updatedAt: t,
          userId: _userId(),
          workoutExerciseId: workoutExerciseId,
          setIndex: sets.isEmpty ? 0 : sets.last.setIndex + 1,
          weightKg: Value(prev?.weightKg),
          reps: Value(prev?.reps),
          durationSec: Value(prev?.durationSec),
        ));
    await _claim();
    return id;
  }

  Future<void> updateSet(
    String setId, {
    double? weightKg,
    int? reps,
    int? durationSec,
    String? kind,
    bool clearWeight = false,
    bool clearReps = false,
  }) async {
    await (_db.update(_db.workoutSets)..where((s) => s.id.equals(setId))).write(
      WorkoutSetsCompanion(
        weightKg: clearWeight
            ? const Value(null)
            : (weightKg == null ? const Value.absent() : Value(weightKg.clamp(0, maxWeightKg).toDouble())),
        reps: clearReps ? const Value(null) : (reps == null ? const Value.absent() : Value(reps)),
        durationSec: durationSec == null ? const Value.absent() : Value(durationSec),
        kind: kind == null ? const Value.absent() : Value(kind),
        updatedAt: Value(_now()),
        dirty: const Value(true),
      ),
    );
    await _claim();
  }

  /// 勾选/取消完成。完成时记录完成时间。
  Future<void> setCompleted(String setId, bool completed) async {
    final t = _now();
    await (_db.update(_db.workoutSets)..where((s) => s.id.equals(setId))).write(
      WorkoutSetsCompanion(
        completed: Value(completed),
        completedAt: Value(completed ? t : null),
        updatedAt: Value(t),
        dirty: const Value(true),
      ),
    );
    await _claim();
  }

  Future<void> removeSet(String setId) async {
    await _markSetDeleted(setId);
    await _claim();
  }

  Future<void> _markSetDeleted(String setId) async {
    final t = _now();
    await (_db.update(_db.workoutSets)..where((s) => s.id.equals(setId))).write(
        WorkoutSetsCompanion(deletedAt: Value(t), updatedAt: Value(t), dirty: const Value(true)));
  }

  /// 撤销 [removeSet]。
  Future<void> restoreSet(String setId) async {
    await (_db.update(_db.workoutSets)..where((s) => s.id.equals(setId))).write(
        WorkoutSetsCompanion(deletedAt: const Value(null), updatedAt: Value(_now()), dirty: const Value(true)));
    await _claim();
  }

  // ---------------------------------------------------------------- 历史

  /// 某个动作的全部已完成组（只看已结束的训练）。
  Future<List<({WorkoutSet set, Workout workout})>> _completedHistory(
    String exerciseId, {
    String? excludeWorkoutId,
  }) async {
    final q = _db.select(_db.workoutSets).join([
      innerJoin(_db.workoutExercises, _db.workoutExercises.id.equalsExp(_db.workoutSets.workoutExerciseId)),
      innerJoin(_db.workouts, _db.workouts.id.equalsExp(_db.workoutExercises.workoutId)),
    ])
      ..where(_db.workoutExercises.exerciseId.equals(exerciseId) &
          _db.workoutSets.completed.equals(true) &
          _db.workoutSets.deletedAt.isNull() &
          _db.workoutExercises.deletedAt.isNull() &
          _db.workouts.deletedAt.isNull() &
          _db.workouts.endedAt.isNotNull() &
          _db.workouts.userId.equals(_userId()) &
          (excludeWorkoutId == null ? const Constant(true) : _db.workouts.id.equals(excludeWorkoutId).not()));
    final rows = await q.get();
    return [
      for (final r in rows) (set: r.readTable(_db.workoutSets), workout: r.readTable(_db.workouts)),
    ];
  }

  /// “上次这个动作”练了什么：最近一次结束的训练里该动作的已完成组，按组序。
  Future<List<WorkoutSet>> lastPerformance(String exerciseId, {String? excludeWorkoutId}) async {
    final all = await _completedHistory(exerciseId, excludeWorkoutId: excludeWorkoutId);
    if (all.isEmpty) return const [];
    final latest = all.map((e) => e.workout).reduce((a, b) => a.startedAt.isAfter(b.startedAt) ? a : b);
    return all.where((e) => e.workout.id == latest.id).map((e) => e.set).toList()
      ..sort((a, b) => a.setIndex.compareTo(b.setIndex));
  }

  /// 某个动作每次训练的已完成组，从旧到新。只查这一个动作，不会把全部训练都读一遍。
  Future<List<ExerciseSession>> exerciseSessions(String exerciseId) async {
    final byWorkout = <String, ExerciseSession>{};
    for (final e in await _completedHistory(exerciseId)) {
      byWorkout.putIfAbsent(e.workout.id, () => ExerciseSession(e.workout, [])).sets.add(e.set);
    }
    for (final s in byWorkout.values) {
      s.sets.sort((a, b) => a.setIndex.compareTo(b.setIndex));
    }
    return byWorkout.values.toList()..sort((a, b) => a.workout.startedAt.compareTo(b.workout.startedAt));
  }

  /// 上一次同样的训练：优先找同一个模板的，没有模板就找同名的。没有可比的返回 null。
  Future<WorkoutView?> previousSimilar(String workoutId) async {
    final w = await (_db.select(_db.workouts)..where((t) => t.id.equals(workoutId) & t.deletedAt.isNull())).getSingleOrNull();
    if (w == null) return null;
    final tid = w.sourceTemplateId;
    final name = w.name;
    if (tid == null && name == null) return null;
    final rows = await (_db.select(_db.workouts)
          ..where((t) =>
              t.userId.equals(_userId()) &
              t.deletedAt.isNull() &
              t.endedAt.isNotNull() &
              t.id.equals(workoutId).not() &
              t.startedAt.isSmallerThanValue(w.startedAt) &
              (tid != null ? t.sourceTemplateId.equals(tid) : t.name.equals(name!)))
          ..orderBy([(t) => OrderingTerm.desc(t.startedAt)])
          ..limit(5))
        .get();
    for (final r in rows) {
      final v = await loadWorkout(r.id);
      if (v != null && v.hasCompleted) return v;
    }
    return null;
  }

  /// 修改一次已经结束的训练。[blocks] 是改完之后还留着的动作和组；没列出来的动作、组会被删掉。
  /// 日期和时长不变，改完会照常同步到云端。
  Future<void> saveHistoryEdit(String workoutId, Map<String, List<SetEdit>> blocks) async {
    final view = await loadWorkout(workoutId);
    if (view == null || view.workout.endedAt == null) return;
    final t = _now();
    await _db.transaction(() async {
      for (final b in view.exercises) {
        final edits = blocks[b.exercise.id];
        if (edits == null || edits.isEmpty) {
          await _markExerciseDeleted(b.exercise.id);
          continue;
        }
        final kept = {for (final e in edits) ?e.id};
        for (final old in b.sets) {
          if (!kept.contains(old.id)) await _markSetDeleted(old.id);
        }
        final before = {for (final s in b.sets) s.id: s};
        var index = b.sets.isEmpty ? 0 : b.sets.last.setIndex + 1;
        for (final e in edits) {
          final old = before[e.id];
          if (old == null) {
            await _db.into(_db.workoutSets).insert(WorkoutSetsCompanion.insert(
                  id: _uuid.v4(),
                  createdAt: t,
                  updatedAt: t,
                  userId: _userId(),
                  workoutExerciseId: b.exercise.id,
                  setIndex: index++,
                  kind: Value(e.kind),
                  weightKg: Value(e.weightKg),
                  reps: Value(e.reps),
                  durationSec: Value(e.durationSec),
                  completed: Value(e.completed),
                  completedAt: Value(e.completed ? view.workout.endedAt : null),
                ));
          } else if (old.kind != e.kind ||
              old.weightKg != e.weightKg ||
              old.reps != e.reps ||
              old.durationSec != e.durationSec ||
              old.completed != e.completed) {
            await (_db.update(_db.workoutSets)..where((s) => s.id.equals(old.id))).write(WorkoutSetsCompanion(
              kind: Value(e.kind),
              weightKg: Value(e.weightKg),
              reps: Value(e.reps),
              durationSec: Value(e.durationSec),
              completed: Value(e.completed),
              completedAt: Value(e.completed ? (old.completedAt ?? view.workout.endedAt) : null),
              updatedAt: Value(t),
              dirty: const Value(true),
            ));
          }
        }
      }
    });
  }

  /// 该动作的历史最佳（不含 [excludeWorkoutId] 这次训练）。
  Future<ExerciseBest> bestBefore(String exerciseId, {String? excludeWorkoutId}) async {
    final all = await _completedHistory(exerciseId, excludeWorkoutId: excludeWorkoutId);
    return ExerciseBest.of(all.map((e) => SetEntry(
        weightKg: e.set.weightKg, reps: e.set.reps, kind: e.set.kind, completed: true)));
  }

  // ---------------------------------------------------------------- 历史

  /// 已结束的训练（含所有组），按开始时间倒序；[fromDate]/[toDate] 为 yyyy-MM-dd，含两端。
  ///
  /// 训练的动作、组分别在 workout_exercises / workout_sets 里，同步时它们是在训练主记录之后才拉回来的，
  /// 所以三张表任何一张变化都要重新读取，否则重新登录后首页会停在「0 kg · 0 组」。
  Stream<List<WorkoutView>> watchCompleted({String? fromDate, String? toDate}) {
    Future<List<WorkoutView>> load() async {
      final rows = await (_db.select(_db.workouts)
            ..where((w) {
              var cond = w.endedAt.isNotNull() & w.deletedAt.isNull() & w.userId.equals(_userId());
              if (fromDate != null) cond = cond & w.localDate.isBiggerOrEqualValue(fromDate);
              if (toDate != null) cond = cond & w.localDate.isSmallerOrEqualValue(toDate);
              return cond;
            })
            ..orderBy([(w) => OrderingTerm.desc(w.startedAt)]))
          .get();
      final views = <WorkoutView>[];
      for (final r in rows) {
        final v = await loadWorkout(r.id);
        if (v != null) views.add(v);
      }
      return views;
    }

    late final StreamController<List<WorkoutView>> controller;
    StreamSubscription<Set<TableUpdate>>? sub;
    var seq = 0;

    Future<void> emit() async {
      final mine = ++seq;
      try {
        final views = await load();
        // 丢弃过期结果：同步时更新很密集，只保留最后一次查询
        if (!controller.isClosed && mine == seq) controller.add(views);
      } catch (e, st) {
        if (!controller.isClosed) controller.addError(e, st);
      }
    }

    controller = StreamController<List<WorkoutView>>(
      onListen: () {
        emit();
        sub = _db
            .tableUpdates(TableUpdateQuery.onAllTables(
                [_db.workouts, _db.workoutExercises, _db.workoutSets]))
            .listen((_) => emit());
      },
      onCancel: () => sub?.cancel(),
    );
    return controller.stream;
  }

  // ---------------------------------------------------------------- 结束 / 放弃

  /// 结束训练。未完成的组被丢弃；一个组都没完成则整次训练作废并返回 null。
  ///
  /// [endedAt] 用于自动结束：长时间没操作时，把结束时刻记在「最后一次操作」那一刻，
  /// 多出来的空闲时间不计入时长。不传则为现在。
  DateTime _clampEnd(WorkoutView view, DateTime? endedAt, DateTime t) {
    var end = endedAt ?? t;
    if (end.isAfter(t)) end = t;
    if (end.isBefore(view.workout.startedAt)) end = view.workout.startedAt;
    return end;
  }

  /// 这次训练打破的纪录（要用结束前的历史来比）。
  Future<Map<String, Set<PrKind>>> _prsOf(WorkoutView view) async {
    final prs = <String, Set<PrKind>>{};
    for (final block in view.exercises) {
      final best = await bestBefore(block.exercise.exerciseId, excludeWorkoutId: view.workout.id);
      for (final s in block.sets) {
        final hit = detectPr(
          best,
          SetEntry(weightKg: s.weightKg, reps: s.reps, kind: s.kind, completed: s.completed),
        );
        if (hit.isNotEmpty) prs.putIfAbsent(block.exercise.exerciseId, () => {}).addAll(hit);
      }
    }
    return prs;
  }

  /// 长时间没操作时自动暂停：记下结束时刻让计时停住，但没做完的动作和组一个都不删，
  /// 一组都没做也不丢弃。同一天回来点「继续」就原样接着练。
  Future<WorkoutSummary?> pauseWorkout(String workoutId, {DateTime? endedAt}) async {
    final t = _now();
    final view = await loadWorkout(workoutId);
    if (view == null || view.workout.endedAt != null) return null;
    final end = _clampEnd(view, endedAt, t);
    final prs = await _prsOf(view);
    await (_db.update(_db.workouts)..where((w) => w.id.equals(workoutId))).write(
        WorkoutsCompanion(endedAt: Value(end), updatedAt: Value(t), dirty: const Value(true)));
    return WorkoutSummary(
      workoutId: workoutId,
      duration: end.difference(view.workout.startedAt),
      volume: view.volume,
      setCount: view.setCount,
      exerciseCount: view.exercises.where((b) => b.sets.any((s) => s.completed)).length,
      prs: prs,
      auto: true,
      paused: true,
      unfinished: view.unfinishedCount,
    );
  }

  Future<WorkoutSummary?> finishWorkout(String workoutId, {DateTime? endedAt, bool auto = false}) async {
    final t = _now();
    final view = await loadWorkout(workoutId);
    if (view == null) return null;
    final end = _clampEnd(view, endedAt, t);

    // 先算 PR（要在丢弃前、用结束前的历史）
    final prs = await _prsOf(view);

    final hasCompleted = view.exercises.any((b) => b.sets.any((s) => s.completed));
    if (!hasCompleted) {
      await discardWorkout(workoutId);
      return null;
    }

    // 没做完的动作和组都留着（统计、日历只算已完成的组），以后点「继续」能原样接着练。
    await (_db.update(_db.workouts)..where((w) => w.id.equals(workoutId))).write(
        WorkoutsCompanion(endedAt: Value(end), updatedAt: Value(t), dirty: const Value(true)));

    final done = (await loadWorkout(workoutId))!;
    return WorkoutSummary(
      workoutId: workoutId,
      duration: end.difference(done.workout.startedAt),
      volume: done.volume,
      setCount: done.setCount,
      exerciseCount: done.exercises.where((b) => b.sets.any((s) => s.completed)).length,
      prs: prs,
      auto: auto,
    );
  }

  /// 继续一次已经结束的训练：之前的动作、组数全部保留，计时接着走。
  ///
  /// 中间停掉的时间不计入时长：把开始时刻往后挪到「现在 − 已练时长」，
  /// 这样「现在 − 开始时刻」正好等于已练时长，也不需要改云端表结构。
  /// 只有今天和昨天的训练能继续，更早的不行；已经有进行中的训练时返回 null。
  /// 训练归属的日期（localDate）不会变：在今天继续昨天的训练，日历和统计里仍算昨天。
  Future<Workout?> resumeWorkout(String workoutId) async {
    if (await activeWorkout() != null) return null;
    final w = await (_db.select(_db.workouts)
          ..where((t) =>
              t.id.equals(workoutId) &
              t.deletedAt.isNull() &
              t.endedAt.isNotNull() &
              t.userId.equals(_userId())))
        .getSingleOrNull();
    final t = _now();
    if (w == null || !canResumeDate(w.localDate, t)) return null;
    final worked = w.endedAt!.difference(w.startedAt);
    await (_db.update(_db.workouts)..where((x) => x.id.equals(workoutId))).write(WorkoutsCompanion(
      startedAt: Value(t.subtract(worked.isNegative ? Duration.zero : worked)),
      endedAt: const Value(null),
      updatedAt: Value(t),
      dirty: const Value(true),
    ));
    await _claim();
    return (_db.select(_db.workouts)..where((x) => x.id.equals(workoutId))).getSingle();
  }

  /// 放弃（删除）一次训练。
  Future<void> discardWorkout(String workoutId) async {
    final t = _now();
    final view = await loadWorkout(workoutId);
    await _db.transaction(() async {
      for (final b in view?.exercises ?? const <ExerciseBlock>[]) {
        await removeExercise(b.exercise.id);
      }
      await (_db.update(_db.workouts)..where((w) => w.id.equals(workoutId))).write(
          WorkoutsCompanion(deletedAt: Value(t), updatedAt: Value(t), dirty: const Value(true)));
    });
  }
}
