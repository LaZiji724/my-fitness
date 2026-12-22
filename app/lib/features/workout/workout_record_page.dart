import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:my_fitness/core/theme/app_icons.dart';
import 'package:my_fitness/core/theme/app_theme.dart';
import 'package:my_fitness/core/widgets/app_ui.dart';
import 'package:my_fitness/core/widgets/press_scale.dart';
import 'package:my_fitness/features/exercises/exercise.dart';
import 'package:my_fitness/features/exercises/exercise_image.dart';
import 'package:my_fitness/features/workout/number_pad_sheet.dart';
import 'package:my_fitness/features/workout/set_pad_sheet.dart';
import 'package:my_fitness/features/workout/workout_math.dart';
import 'package:my_fitness/features/workout/workout_providers.dart';
import 'package:my_fitness/features/workout/workout_repository.dart';

/// 一次已经结束的训练：看每一组，也能改重量次数、加组、删组、删动作，或删掉整次训练。
/// 改动先留在这一页，点「保存修改」才写进去；日期和时长不变。
class WorkoutRecordPage extends ConsumerWidget {
  const WorkoutRecordPage({super.key, required this.workoutId});
  final String workoutId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final async = ref.watch(workoutViewProvider(workoutId));
    if (async.isLoading && !async.hasValue) {
      return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    }
    final view = async.value;
    if (view == null || view.workout.endedAt == null) {
      final text = async.hasError
          ? '训练记录读取失败'
          : view == null
              ? '这次训练已经删除了'
              : '这次训练还在进行中';
      return Scaffold(appBar: AppBar(), body: Center(child: Text(text, style: AppText.body.copyWith(color: c.text2))));
    }
    return _RecordBody(key: ValueKey(workoutId), view: view);
  }
}

class _RecordBody extends ConsumerStatefulWidget {
  const _RecordBody({super.key, required this.view});
  final WorkoutView view;

  @override
  ConsumerState<_RecordBody> createState() => _RecordBodyState();
}

class _RecordBodyState extends ConsumerState<_RecordBody> {
  /// 训练动作 id → 它现在的各组；动作被删掉时整个键去掉
  late final Map<String, List<SetEdit>> _blocks = {
    for (final b in widget.view.exercises)
      b.exercise.id: [
        for (final s in b.sets)
          SetEdit(id: s.id, kind: s.kind, completed: s.completed, weightKg: s.weightKg, reps: s.reps, durationSec: s.durationSec),
      ],
  };
  bool _dirty = false;
  bool _busy = false;

  void _change(VoidCallback fn) => setState(() {
        fn();
        _dirty = true;
      });

  void _snack(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  /// 改完后，动作详情的曲线、训练页的「上次」都要重新读。
  void _refresh() {
    ref.invalidate(workoutViewProvider);
    ref.invalidate(exerciseSessionsProvider);
    ref.invalidate(lastPerformanceProvider);
    ref.invalidate(bestBeforeProvider);
  }

  void _leave() => context.canPop() ? context.pop() : context.go('/calendar');

  Future<void> _save() async {
    if (_busy) return;
    if (!_blocks.values.any((sets) => sets.any((s) => s.completed))) {
      await _delete(title: '没有已完成的组了', message: '这次训练里没有做完的组，要把整次训练删掉吗？');
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(workoutRepositoryProvider).saveHistoryEdit(widget.view.workout.id, _blocks);
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        _snack('保存失败，请再试一次');
      }
      return;
    }
    if (!mounted) return;
    setState(() => _dirty = false);
    _refresh();
    _snack('已保存');
    _leave();
  }

  Future<void> _delete({String title = '删除这次训练？', String message = '日历和统计里都会去掉它，删除后不能恢复。'}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
        title: title,
        message: message,
        actions: [
          AppDialogAction('取消', onPressed: () => Navigator.pop(ctx, false)),
          AppDialogAction('删除', kind: AppDialogActionKind.danger, onPressed: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (ok != true || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(workoutRepositoryProvider).discardWorkout(widget.view.workout.id);
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        _snack('删除失败，请再试一次');
      }
      return;
    }
    if (!mounted) return;
    setState(() => _dirty = false);
    _snack('已删除');
    _leave();
    _refresh();
  }

  Future<void> _confirmLeave() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
        title: '修改还没保存',
        message: '现在返回，刚才的修改不会保留。',
        actions: [
          AppDialogAction('不保存', kind: AppDialogActionKind.danger, onPressed: () => Navigator.pop(ctx, true)),
          AppDialogAction('继续修改', kind: AppDialogActionKind.primary, onPressed: () => Navigator.pop(ctx, false)),
        ],
      ),
    );
    if (leave != true || !mounted) return;
    setState(() => _dirty = false);
    // 等 PopScope 放行后再返回
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _leave();
    });
  }

  Future<void> _editSet(String blockId, int i, SetPadField field, TrackingType tracking) async {
    final s = _blocks[blockId]![i];
    final SetEdit next;
    if (tracking == TrackingType.duration) {
      final v = await showNumberPad(context,
          title: '时长', unit: '秒', hint: '单位：秒', initial: s.durationSec?.toDouble(), steps: const [5, 15]);
      if (v == null) return;
      next = SetEdit(id: s.id, kind: s.kind, completed: s.completed, weightKg: s.weightKg, reps: s.reps, durationSec: v.round());
    } else {
      final v = await showSetPad(context,
          title: '第 ${i + 1} 组',
          field: field,
          weightKg: s.weightKg,
          reps: s.reps,
          bodyweight: tracking == TrackingType.bodyweightReps);
      if (v == null) return;
      next = SetEdit(id: s.id, kind: s.kind, completed: s.completed, weightKg: v.weightKg, reps: v.reps, durationSec: s.durationSec);
    }
    if (!mounted) return;
    _change(() => _blocks[blockId]![i] = next);
  }

  void _toggle(String blockId, int i, TrackingType tracking) {
    final s = _blocks[blockId]![i];
    if (!s.completed) {
      final timed = tracking == TrackingType.duration;
      if (timed ? s.durationSec == null : s.reps == null) return _snack(timed ? '先填时长' : '先填次数');
      if (tracking == TrackingType.weightReps && s.weightKg == null) return _snack('先填重量');
    }
    _change(() => _blocks[blockId]![i] =
        SetEdit(id: s.id, kind: s.kind, completed: !s.completed, weightKg: s.weightKg, reps: s.reps, durationSec: s.durationSec));
  }

  void _addSet(String blockId) {
    final sets = _blocks[blockId]!;
    final last = sets.lastOrNull;
    // 补记的组多半是做过的，默认算完成；还没有数值时留给用户先填
    final filled = last != null && (last.reps != null || last.durationSec != null);
    _change(() => sets.add(SetEdit(
          kind: last == null || last.kind == 'warmup' ? 'normal' : last.kind,
          completed: filled,
          weightKg: last?.weightKg,
          reps: last?.reps,
          durationSec: last?.durationSec,
        )));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final w = widget.view.workout;
    final byId = ref.watch(exerciseByIdProvider);
    final day = DateTime.parse(w.localDate);
    final minutes = w.endedAt!.difference(w.startedAt).inMinutes;
    final start = w.startedAt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final blocks = widget.view.exercises.where((b) => _blocks.containsKey(b.exercise.id)).toList();

    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _confirmLeave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(w.name ?? '自由训练'),
          actions: [
            PressScale(
              scale: PressScale.smallScale,
              child: IconButton(tooltip: '删除这次训练', onPressed: _busy ? null : _delete, icon: const Icon(AppIcons.delete, size: 22)),
            ),
            const SizedBox(width: AppSpace.s4),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(AppSpace.pageGutter, 0, AppSpace.pageGutter, AppSpace.s32),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                metaLine(['${day.year}年${day.month}月${day.day}日', '${two(start.hour)}:${two(start.minute)} 开始', '$minutes 分钟']),
                style: AppText.label.copyWith(color: c.text2),
              ),
            ),
            const SizedBox(height: AppSpace.s16),
            if (blocks.isEmpty)
              const AppCard(padding: EdgeInsets.zero, child: Center(child: EmptyState(icon: AppIcons.barbell, title: '动作都删掉了', compact: true))),
            for (final b in blocks) ...[
              _BlockCard(
                exercise: byId[b.exercise.exerciseId],
                sets: _blocks[b.exercise.id]!,
                onEdit: (i, f, t) => _editSet(b.exercise.id, i, f, t),
                onToggle: (i, t) => _toggle(b.exercise.id, i, t),
                onRemoveSet: (i) => _change(() {
                  final sets = _blocks[b.exercise.id]!..removeAt(i);
                  if (sets.isEmpty) _blocks.remove(b.exercise.id);
                }),
                onAddSet: () => _addSet(b.exercise.id),
                onRemove: () => _change(() => _blocks.remove(b.exercise.id)),
              ),
              const SizedBox(height: AppSpace.s12),
            ],
          ],
        ),
        bottomNavigationBar: _dirty
            ? BottomActionBar(
                child: PressScale(
                  child: FilledButton(
                    style: const ButtonStyle(minimumSize: WidgetStatePropertyAll(Size.fromHeight(AppSize.buttonLarge))),
                    onPressed: _busy ? null : _save,
                    child: const Text('保存修改'),
                  ),
                ),
              )
            : null,
      ),
    );
  }
}

class _BlockCard extends StatelessWidget {
  const _BlockCard({
    required this.exercise,
    required this.sets,
    required this.onEdit,
    required this.onToggle,
    required this.onRemoveSet,
    required this.onAddSet,
    required this.onRemove,
  });

  final Exercise? exercise;
  final List<SetEdit> sets;
  final void Function(int index, SetPadField field, TrackingType tracking) onEdit;
  final void Function(int index, TrackingType tracking) onToggle;
  final ValueChanged<int> onRemoveSet;
  final VoidCallback onAddSet;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final e = exercise;
    // 按这次实际记的内容显示：以前按时间记的，现在改成按次数也照样看得到秒数
    final timed = sets.any((s) => s.durationSec != null && s.reps == null) || (sets.every((s) => s.reps == null) && (e?.isTimed ?? false));
    final tracking = timed
        ? TrackingType.duration
        : (e == null || e.isTimed ? TrackingType.bodyweightReps : e.trackingType);
    final head = AppText.caption.copyWith(color: c.text3);

    Widget cell(String text, String label, bool done, VoidCallback onTap) => Expanded(
          child: Semantics(
            button: true,
            label: label,
            child: PressScale(
              scale: PressScale.chipScale,
              child: Material(
                color: c.sunken,
                borderRadius: AppRadius.small,
                child: InkWell(
                  borderRadius: AppRadius.small,
                  onTap: onTap,
                  child: SizedBox(
                    height: AppSize.setCellH,
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(text.isEmpty ? '—' : text, style: AppText.numMedium.copyWith(color: done ? c.text : c.text3)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

    return AppCard(
      padding: const EdgeInsets.fromLTRB(12, 12, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (e != null) ...[
                SizedBox.square(dimension: 44, child: ExerciseImage(exercise: e, radius: AppRadius.sm, cacheWidth: 140)),
                const SizedBox(width: AppSpace.s12),
              ],
              Expanded(
                child: Text(e?.nameZh ?? '未知动作',
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: AppText.titleSmall.copyWith(color: c.text)),
              ),
              PressScale(
                scale: PressScale.smallScale,
                child: IconButton(
                  tooltip: '删除 ${e?.nameZh ?? '动作'}',
                  onPressed: onRemove,
                  icon: Icon(AppIcons.delete, size: 20, color: c.text2),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.s8),
          Row(
            children: [
              SizedBox(width: 32, child: Center(child: Text('组', style: head))),
              const SizedBox(width: AppSpace.s8),
              if (!timed) ...[
                Expanded(child: Center(child: Text('公斤', style: head))),
                const SizedBox(width: AppSpace.s8),
              ],
              Expanded(child: Center(child: Text(timed ? '秒' : '次数', style: head))),
              const SizedBox(width: AppSpace.s8),
              SizedBox(width: 44, child: Center(child: Text('完成', style: head))),
              const SizedBox(width: 44),
            ],
          ),
          const SizedBox(height: AppSpace.s4),
          for (final (i, s) in sets.indexed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  SizedBox(
                    width: 32,
                    child: Center(
                      child: Text(s.kind == 'warmup' ? '热' : '${i + 1}',
                          style: s.kind == 'warmup' ? AppText.caption.copyWith(color: c.text3) : AppText.numSmall.copyWith(color: c.text2)),
                    ),
                  ),
                  const SizedBox(width: AppSpace.s8),
                  if (!timed) ...[
                    cell(s.weightKg == null && tracking == TrackingType.bodyweightReps ? '自重' : formatWeight(s.weightKg), '第 ${i + 1} 组重量', s.completed,
                        () => onEdit(i, SetPadField.weight, tracking)),
                    const SizedBox(width: AppSpace.s8),
                  ],
                  cell(timed ? '${s.durationSec ?? ''}' : '${s.reps ?? ''}', '第 ${i + 1} 组${timed ? '时长' : '次数'}', s.completed,
                      () => onEdit(i, SetPadField.reps, tracking)),
                  const SizedBox(width: AppSpace.s8),
                  Semantics(
                    button: true,
                    label: s.completed ? '第 ${i + 1} 组改为没完成' : '第 ${i + 1} 组改为已完成',
                    child: PressScale(
                      scale: PressScale.smallScale,
                      child: Material(
                        color: s.completed ? c.accent : Colors.transparent,
                        shape: RoundedRectangleBorder(
                          borderRadius: AppRadius.small,
                          side: s.completed ? BorderSide.none : BorderSide(color: c.text.withValues(alpha: 0.16), width: 1),
                        ),
                        child: InkWell(
                          borderRadius: AppRadius.small,
                          onTap: () => onToggle(i, tracking),
                          child: SizedBox.square(
                            dimension: AppSize.setCheck,
                            child: Icon(AppIcons.check, size: 18, color: s.completed ? c.onAccent : c.text3),
                          ),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 44,
                    height: 44,
                    child: IconButton(
                      tooltip: '删除第 ${i + 1} 组',
                      onPressed: () => onRemoveSet(i),
                      icon: Icon(AppIcons.closeSmall, size: 14, color: c.text3),
                    ),
                  ),
                ],
              ),
            ),
          Center(
            child: PressScale(
              child: TextButton.icon(
                onPressed: onAddSet,
                icon: Icon(AppIcons.plus, size: 14, color: c.text2),
                label: Text('添加一组', style: AppText.label.copyWith(color: c.text2, fontWeight: FontWeight.w500)),
                style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
