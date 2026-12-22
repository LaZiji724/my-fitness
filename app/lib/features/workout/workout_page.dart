import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:my_fitness/core/db/app_database.dart';
import 'package:my_fitness/core/notifications/reminder_scheduler.dart';
import 'package:my_fitness/core/theme/app_icons.dart';
import 'package:my_fitness/core/theme/app_theme.dart';
import 'package:my_fitness/core/widgets/app_ui.dart';
import 'package:my_fitness/core/widgets/press_scale.dart';
import 'package:my_fitness/features/exercises/exercise.dart';
import 'package:my_fitness/features/exercises/exercise_image.dart';
import 'package:my_fitness/features/exercises/exercise_prefs.dart';
import 'package:my_fitness/features/plan/plan_widgets.dart' show StepperField;
import 'package:my_fitness/features/workout/number_pad_sheet.dart';
import 'package:my_fitness/features/workout/set_pad_sheet.dart';
import 'package:my_fitness/features/workout/set_timer.dart';
import 'package:my_fitness/features/workout/workout_math.dart';
import 'package:my_fitness/features/workout/workout_providers.dart';
import 'package:my_fitness/features/workout/workout_repository.dart';

/// 训练进行中：逐组记录、完成后自动开始休息计时。
/// 设计原则：单手操作、大按钮、少输入——新加的组自动带入上次的重量和次数。
class WorkoutPage extends ConsumerWidget {
  const WorkoutPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final async = ref.watch(activeWorkoutProvider);
    return Scaffold(
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('训练加载失败', style: AppText.body.copyWith(color: c.danger))),
        data: (view) {
          if (view == null) return const _NoActiveWorkout();
          return _WorkoutBody(view: view);
        },
      ),
    );
  }
}

class _NoActiveWorkout extends StatelessWidget {
  const _NoActiveWorkout();

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const EmptyState(icon: AppIcons.barbell, title: '没有进行中的训练', compact: true),
            SizedBox(
              width: 200,
              child: PressScale(child: ElevatedButton(onPressed: () => context.go('/today'), child: const Text('回到首页'))),
            ),
          ],
        ),
      ),
    );
  }
}

/// 删除之后底部提示一下，几秒内可以撤销。
void _offerUndo(ScaffoldMessengerState messenger, String text, VoidCallback undo) => messenger
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(
    content: Text(text),
    duration: const Duration(seconds: 6),
    persist: false, // 带按钮的提示默认不会自己消失
    action: SnackBarAction(label: '撤销', onPressed: undo),
  ));

class _WorkoutBody extends ConsumerWidget {
  const _WorkoutBody({required this.view});
  final WorkoutView view;

  Future<void> _finish(BuildContext context, WidgetRef ref) async {
    final repo = ref.read(workoutRepositoryProvider);
    final incomplete = view.exercises.fold<int>(0, (n, b) => n + b.sets.where((s) => !s.completed).length);
    final done = view.exercises.fold<int>(0, (n, b) => n + b.sets.where((s) => s.completed).length);
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AppDialog(
        title: done == 0 ? '还没有完成任何一组' : '结束这次训练？',
        message: done == 0
            ? '现在结束，这次训练不会被保存。'
            : incomplete > 0
                ? '还有 $incomplete 组没完成，会先留着，之后点「继续」可以接着练。'
                : '已完成全部 $done 组。',
        actions: [
          AppDialogAction('继续练', onPressed: () => Navigator.pop(ctx)),
          if (done == 0)
            AppDialogAction('放弃训练', kind: AppDialogActionKind.danger, onPressed: () => Navigator.pop(ctx, 'discard'))
          else
            AppDialogAction('结束并保存', kind: AppDialogActionKind.primary, onPressed: () => Navigator.pop(ctx, 'finish')),
        ],
      ),
    );
    if (choice == null || !context.mounted) return;
    ref.read(restTimerProvider.notifier).skip();
    ref.read(setTimerProvider.notifier).cancel();
    if (choice == 'discard') {
      await repo.discardWorkout(view.workout.id);
      if (context.mounted) context.go('/today');
      return;
    }
    final summary = await repo.finishWorkout(view.workout.id);
    if (!context.mounted) return;
    if (summary == null) {
      context.go('/today');
    } else {
      context.go('/workout/summary', extra: summary);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final byId = ref.watch(exerciseByIdProvider);
    final hasSections = view.exercises.any((b) => b.exercise.section != 'main');
    final totalSets = view.exercises.fold<int>(0, (n, b) => n + b.sets.length);
    final doneSets = view.exercises.fold<int>(0, (n, b) => n + b.sets.where((s) => s.completed).length);

    return Stack(
      children: [
        SafeArea(
          bottom: false,
          child: Column(
            children: [
              // 用时、进度和「结束」固定在顶部，往下翻动作时一直看得到
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpace.pageGutter, AppSpace.s8, AppSpace.pageGutter, 0),
                child: Column(
                  children: [
                    _Header(view: view, onFinish: () => _finish(context, ref)),
                    const SizedBox(height: AppSpace.s4),
                    _ProgressRow(done: doneSets, total: totalSets),
                    const SizedBox(height: AppSpace.s8),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(AppSpace.pageGutter, 0, AppSpace.pageGutter, 240),
                  children: [
                    if (ref.watch(reminderPermissionProvider) == false) const _NotifyHint(),
                    const SizedBox(height: AppSpace.s8),
                    for (final (i, block) in view.exercises.indexed) ...[
                      if (hasSections && (i == 0 || view.exercises[i - 1].exercise.section != block.exercise.section))
                        _SectionLabel(WorkoutSection.fromKey(block.exercise.section)),
                      _ExerciseCard(
                        key: ValueKey(block.exercise.id),
                        workoutId: view.workout.id,
                        block: block,
                        exercise: byId[block.exercise.exerciseId],
                      ),
                      const SizedBox(height: AppSpace.s12),
                    ],
                    if (view.exercises.isEmpty)
                      const EmptyState(icon: AppIcons.barbell, title: '还没有动作', hint: '从动作库里选第一个动作开始吧'),
                    PressScale(
                      child: OutlinedButton.icon(
                        onPressed: () => context.push('/workout/pick'),
                        icon: const Icon(AppIcons.plus, size: 16),
                        label: const Text('添加动作'),
                        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(AppSize.button)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: _Dock(view: view),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ 顶部

class _Header extends StatelessWidget {
  const _Header({required this.view, required this.onFinish});
  final WorkoutView view;
  final VoidCallback onFinish;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SizedBox(
      height: scaledForText(context, AppSize.pageHeader),
      child: Row(
        children: [
          RoundIconButton(
            tooltip: '收起',
            icon: AppIcons.chevronDown,
            iconSize: 16,
            onPressed: () => context.canPop() ? context.pop() : context.go('/today'),
          ),
          const SizedBox(width: AppSpace.s12),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(view.workout.name ?? '自由训练',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.titleSmall.copyWith(color: c.text, height: 1.3)),
                _ElapsedAndVolume(view: view),
              ],
            ),
          ),
          const SizedBox(width: AppSpace.s8),
          PressScale(
            child: OutlinedButton(
              onPressed: onFinish,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(64, AppSize.buttonSmall),
                shape: const StadiumBorder(),
                textStyle: AppText.label.copyWith(fontWeight: FontWeight.w700),
              ),
              child: const Text('结束'),
            ),
          ),
        ],
      ),
    );
  }
}

class _ElapsedAndVolume extends StatelessWidget {
  const _ElapsedAndVolume({required this.view});
  final WorkoutView view;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return StreamBuilder<int>(
      stream: Stream.periodic(const Duration(seconds: 1), (i) => i),
      builder: (context, _) {
        final elapsed = DateTime.now().difference(view.workout.startedAt);
        return Text.rich(
          TextSpan(children: [
            TextSpan(
                text: formatDuration(elapsed.isNegative ? Duration.zero : elapsed),
                style: AppText.numSmall.copyWith(color: c.text)),
            TextSpan(text: '   容量 ', style: AppText.caption.copyWith(color: c.text3)),
            TextSpan(text: formatWeight(view.volume), style: AppText.numSmall.copyWith(color: c.text)),
            TextSpan(text: ' kg', style: AppText.caption.copyWith(color: c.text3)),
          ]),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        );
      },
    );
  }
}

class _ProgressRow extends StatelessWidget {
  const _ProgressRow({required this.done, required this.total});
  final int done;
  final int total;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.full),
            child: LinearProgressIndicator(
              value: total == 0 ? 0 : done / total,
              minHeight: 4,
              backgroundColor: c.text.withValues(alpha: 0.08),
              color: c.accent,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Text.rich(TextSpan(children: [
          TextSpan(text: '$done', style: AppText.numSmall.copyWith(color: c.text)),
          TextSpan(text: ' / $total 组', style: AppText.caption.copyWith(color: c.text3)),
        ])),
      ],
    );
  }
}

/// 通知权限被拒绝时的提醒：退到后台就收不到计时结束的弹窗了。
class _NotifyHint extends StatelessWidget {
  const _NotifyHint();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.s8),
      child: Row(
        children: [
          Icon(AppIcons.bellOff, size: 16, color: c.text3),
          const SizedBox(width: 8),
          Expanded(
            child: Text('通知权限没开，退到后台或熄屏时不会弹窗提醒。可在手机的系统设置里打开。',
                key: const Key('notify-hint'), style: AppText.caption.copyWith(color: c.text3)),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ 动作卡片

class _ExerciseCard extends ConsumerWidget {
  const _ExerciseCard({super.key, required this.workoutId, required this.block, required this.exercise});

  final String workoutId;
  final ExerciseBlock block;
  final Exercise? exercise;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final repo = ref.read(workoutRepositoryProvider);
    final key = (exerciseId: block.exercise.exerciseId, workoutId: workoutId);
    final last = ref.watch(lastPerformanceProvider(key)).value ?? const <WorkoutSet>[];
    final best = ref.watch(bestBeforeProvider(key)).value ?? ExerciseBest.none;
    final tracking = exercise?.trackingType ?? TrackingType.weightReps;
    final restSec = block.exercise.restSec ?? kDefaultRestSec;

    final hasPr = block.sets.any((s) => detectPr(
          best,
          SetEntry(weightKg: s.weightKg, reps: s.reps, kind: s.kind, completed: s.completed),
        ).isNotEmpty);

    return AppCard(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // 点图片和名字这一块，进入动作详情页看大图和要领
                Expanded(
                  child: Semantics(
                    button: exercise != null,
                    label: exercise == null ? null : '查看 ${exercise!.nameZh} 详情',
                    child: PressScale(
                      scale: PressScale.cardScale,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        onTap: exercise == null ? null : () => context.push('/exercise/${exercise!.slug}'),
                        child: Row(
                          children: [
                SizedBox.square(
                  dimension: 52,
                  child: exercise == null
                      ? DecoratedBox(
                          decoration: BoxDecoration(color: c.sunken, borderRadius: BorderRadius.circular(AppRadius.sm)),
                          child: Icon(AppIcons.barbell, color: c.text3),
                        )
                      : ExerciseImage(exercise: exercise!, radius: AppRadius.sm, cacheWidth: 160),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(exercise?.nameZh ?? '未知动作',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.titleSmall.copyWith(color: c.text)),
                      Text(
                        exercise == null
                            ? ''
                            : metaLine([exercise!.primaryMuscles.map(muscleZh).join('、'), exercise!.equipmentGroup.label]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.label.copyWith(color: c.text2),
                      ),
                    ],
                  ),
                ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (hasPr) const _PrTag(),
                PressScale(
                  child: PopupMenuButton<String>(
                    tooltip: '动作选项',
                    icon: Icon(AppIcons.more, color: c.text2),
                    onSelected: (v) async {
                      if (v == 'remove') {
                        ref.read(setTimerProvider.notifier).cancel();
                        final messenger = ScaffoldMessenger.of(context);
                        final setIds = await repo.removeExercise(block.exercise.id);
                        _offerUndo(messenger, '已删除「${exercise?.nameZh ?? '未知动作'}」',
                            () => repo.restoreExercise(block.exercise.id, setIds));
                      } else if (v == 'time' || v == 'reps') {
                        final ex = exercise;
                        if (ex == null) return;
                        final timed = v == 'time';
                        ref.read(setTimerProvider.notifier).cancel();
                        await ref
                            .read(exercisePrefsRepositoryProvider)
                            .setTracking(ex, timed ? TrackingType.duration : ex.repsVariant);
                        await repo.retargetSets(block.exercise.id,
                            timed: timed, seconds: ex.defaultSeconds, reps: ex.defaultReps);
                      } else if (v.startsWith('section:')) {
                        repo.setSection(block.exercise.id, v.substring(8));
                      }
                    },
                    itemBuilder: (_) => [
                      if (exercise?.canSwitchTracking ?? false)
                        PopupMenuItem(
                          value: exercise!.isTimed ? 'reps' : 'time',
                          child: Text(exercise!.isTimed ? '改为按次数记录' : '改为按时间记录'),
                        ),
                      for (final sec in WorkoutSection.values)
                        if (sec.key != block.exercise.section)
                          PopupMenuItem(value: 'section:${sec.key}', child: Text('移到「${sec.label}」')),
                      const PopupMenuItem(value: 'remove', child: Text('删除这个动作')),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _InfoChip(label: '上次', value: last.isEmpty ? '暂无记录' : last.map(_setText).join('  '), numeric: last.isNotEmpty),
                _InfoChip(
                  label: '休息',
                  value: '$restSec 秒',
                  onTap: () => _editRest(context, repo, block.exercise.id, restSec),
                ),
              ],
            ),
            if (block.exercise.note != null && block.exercise.note!.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('要点：${block.exercise.note}', style: AppText.label.copyWith(color: c.text2)),
            ],
            const SizedBox(height: 12),
            _SetsHeader(tracking: tracking),
            const SizedBox(height: 4),
            for (var i = 0; i < block.sets.length; i++) ...[
              _SetRow(
                key: ValueKey(block.sets[i].id),
                number: i + 1,
                set: block.sets[i],
                previous: i < last.length ? last[i] : null,
                tracking: tracking,
                restSec: restSec,
                best: best,
                label: '${exercise?.nameZh ?? '动作'} 第 ${i + 1} 组',
                onRemove: () async {
                  final id = block.sets[i].id;
                  ref.read(setTimerProvider.notifier).cancel(setId: id);
                  final messenger = ScaffoldMessenger.of(context);
                  await repo.removeSet(id);
                  _offerUndo(messenger, '已删除第 ${i + 1} 组', () => repo.restoreSet(id));
                },
              ),
              const SizedBox(height: 4),
            ],
            Center(
              child: PressScale(
                child: TextButton.icon(
                  onPressed: () => repo.addSet(block.exercise.id),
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

  static String _setText(WorkoutSet s) {
    if (s.durationSec != null && s.weightKg == null) return '${s.durationSec}秒';
    final w = formatWeight(s.weightKg);
    return w.isEmpty ? '${s.reps ?? '-'}' : '$w×${s.reps ?? '-'}';
  }
}

/// 训练中改这个动作的组间休息：弹出步进器，改动立刻保存，之后每组完成都按新时间倒计时。
Future<void> _editRest(BuildContext context, WorkoutRepository repo, String workoutExerciseId, int restSec) =>
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => _RestSheet(repo: repo, workoutExerciseId: workoutExerciseId, restSec: restSec),
    );

class _RestSheet extends StatefulWidget {
  const _RestSheet({required this.repo, required this.workoutExerciseId, required this.restSec});
  final WorkoutRepository repo;
  final String workoutExerciseId;
  final int restSec;

  @override
  State<_RestSheet> createState() => _RestSheetState();
}

class _RestSheetState extends State<_RestSheet> {
  late int _rest = widget.restSec;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpace.pageGutter, AppSpace.s16, AppSpace.pageGutter, AppSpace.s16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('组间休息', style: AppText.titleSmall.copyWith(color: c.text)),
            const SizedBox(height: AppSpace.s4),
            Text('只改这个动作，每组完成后按新时间倒计时', style: AppText.label.copyWith(color: c.text2)),
            const SizedBox(height: AppSpace.s8),
            StepperField(
              label: '休息时间',
              value: _rest,
              min: 0,
              max: 600,
              step: 15,
              unit: ' 秒',
              onChanged: (v) {
                setState(() => _rest = v);
                widget.repo.setRestSec(widget.workoutExerciseId, v);
              },
            ),
            const SizedBox(height: AppSpace.s12),
            FilledButton(onPressed: () => Navigator.pop(context), child: const Text('完成')),
          ],
        ),
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip({required this.label, required this.value, this.numeric = false, this.onTap});
  final String label;
  final String value;
  final bool numeric;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final chip = Container(
      constraints: const BoxConstraints(minHeight: 28),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: c.text.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(AppRadius.sm)),
      child: Text.rich(TextSpan(children: [
        TextSpan(text: '$label  ', style: AppText.caption.copyWith(color: c.text3)),
        TextSpan(
          text: value,
          style: numeric
              ? AppText.numSmall.copyWith(color: c.text2, fontSize: 14, fontWeight: FontWeight.w500)
              : AppText.caption.copyWith(color: c.text2, fontWeight: FontWeight.w500),
        ),
        if (onTap != null) WidgetSpan(alignment: PlaceholderAlignment.middle, child: Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Icon(AppIcons.edit, size: 12, color: c.text3),
        )),
      ])),
    );
    if (onTap == null) return chip;
    return Semantics(
      button: true,
      label: '修改$label',
      child: InkWell(borderRadius: BorderRadius.circular(AppRadius.sm), onTap: onTap, child: chip),
    );
  }
}

class _PrTag extends StatelessWidget {
  const _PrTag();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: AppTag('PR', icon: AppIcons.trophy, color: c.accentText, background: c.accentSoft),
    );
  }
}

// ------------------------------------------------------------------ 组记录

const _colSet = 34.0;
const _colWeight = 72.0;
const _colReps = 64.0;
const _colCheck = 44.0;
const _colStart = 56.0;

class _SetsHeader extends StatelessWidget {
  const _SetsHeader({required this.tracking});
  final TrackingType tracking;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = AppText.caption.copyWith(color: c.text3);
    final isDuration = tracking == TrackingType.duration;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          SizedBox(width: _colSet, child: Center(child: Text('组', style: style))),
          const SizedBox(width: 8),
          Expanded(child: Text('上次', style: style)),
          const SizedBox(width: 8),
          if (!isDuration) ...[
            SizedBox(width: _colWeight, child: Center(child: Text('公斤', style: style))),
            const SizedBox(width: 8),
          ],
          SizedBox(width: _colReps, child: Center(child: Text(isDuration ? '秒' : '次数', style: style))),
          const SizedBox(width: 8),
          if (isDuration) ...[
            SizedBox(width: _colStart, child: Center(child: Text('计时', style: style))),
            const SizedBox(width: 8),
          ],
          SizedBox(width: _colCheck, child: Center(child: Text('完成', style: style))),
        ],
      ),
    );
  }
}

class _SetRow extends ConsumerWidget {
  const _SetRow({
    super.key,
    required this.number,
    required this.set,
    required this.previous,
    required this.tracking,
    required this.restSec,
    required this.best,
    required this.label,
    required this.onRemove,
  });

  final int number;
  final WorkoutSet set;
  final WorkoutSet? previous;
  final TrackingType tracking;
  final int restSec;
  final ExerciseBest best;

  /// 通知文字里用的名称，例如「平板支撑 第 2 组」。
  final String label;
  final VoidCallback onRemove;

  bool get _isDuration => tracking == TrackingType.duration;

  /// 重量和次数在同一个键盘里填，点哪一格就先填哪一格。
  Future<void> _editSet(BuildContext context, WidgetRef ref, SetPadField field) async {
    final v = await showSetPad(
      context,
      title: '第 $number 组',
      field: field,
      weightKg: set.weightKg ?? previous?.weightKg,
      reps: set.reps ?? previous?.reps,
      bodyweight: tracking == TrackingType.bodyweightReps,
    );
    if (v == null) return;
    await ref.read(workoutRepositoryProvider).updateSet(
          set.id,
          weightKg: v.weightKg,
          reps: v.reps,
          // 自重动作把重量删空，就是改回自重
          clearWeight: v.weightKg == null && tracking == TrackingType.bodyweightReps,
        );
  }

  Future<void> _editDuration(BuildContext context, WidgetRef ref) async {
    final v = await showNumberPad(
      context,
      title: '时长',
      unit: '秒',
      hint: '单位：秒',
      initial: (set.durationSec ?? previous?.durationSec)?.toDouble(),
      steps: const [5, 15],
    );
    if (v == null) return;
    await ref.read(workoutRepositoryProvider).updateSet(set.id, durationSec: v.round());
  }

  Future<void> _toggle(BuildContext context, WidgetRef ref) async {
    final repo = ref.read(workoutRepositoryProvider);
    if (set.completed) {
      await repo.setCompleted(set.id, false);
      return;
    }
    final missingReps = _isDuration ? set.durationSec == null : set.reps == null;
    final missingWeight = tracking == TrackingType.weightReps && set.weightKg == null;
    if (missingReps || missingWeight) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(missingWeight ? '先填重量和次数' : '先填次数')));
      return;
    }
    final pr = detectPr(best, SetEntry(weightKg: set.weightKg, reps: set.reps, kind: set.kind, completed: true));
    if (pr.isNotEmpty) {
      HapticFeedback.heavyImpact();
    } else {
      HapticFeedback.mediumImpact();
    }
    ref.read(setTimerProvider.notifier).cancel(setId: set.id);
    await repo.setCompleted(set.id, true);
    ref.read(restTimerProvider.notifier).start(restSec);
  }

  void _startTimer(BuildContext context, WidgetRef ref) {
    final seconds = set.durationSec;
    if (seconds == null || seconds <= 0) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('先设置时长')));
      return;
    }
    HapticFeedback.mediumImpact();
    ref.read(setTimerProvider.notifier).start(
          setId: set.id,
          label: label,
          seconds: seconds,
          restSec: restSec,
        );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final done = set.completed;
    // 这一组正在倒数时才不为空
    final timer = ref.watch(setTimerProvider.select((t) => t?.setId == set.id ? t : null));
    final warm = set.kind == 'warmup';
    final repo = ref.read(workoutRepositoryProvider);
    // 做完的组退到后面（去掉底色、数字变灰），没做的组留在前面；橙色只留给右边的勾
    final cellBg = done ? Colors.transparent : c.sunken;
    final cellFg = done ? c.text2 : c.text;

    Widget cell(String text, VoidCallback onTap, double width, String label) => SizedBox(
          width: width,
          height: AppSize.setCellH,
          child: PressScale(
            scale: PressScale.chipScale,
            child: Semantics(
              button: true,
              label: label,
              child: Material(
                color: cellBg,
                borderRadius: BorderRadius.circular(AppRadius.sm),
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  onTap: onTap,
                  child: Center(
                    // 102.25 这样的两位小数比较长，放不下时缩一点，不换行
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(text.isEmpty ? '—' : text,
                          maxLines: 1, style: AppText.numMedium.copyWith(color: text.isEmpty ? c.text3 : cellFg)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

    final weightText = tracking == TrackingType.bodyweightReps && set.weightKg == null ? '自重' : formatWeight(set.weightKg);
    final repsText = _isDuration ? (set.durationSec?.toString() ?? '') : (set.reps?.toString() ?? '');
    final prevText = previous == null
        ? '—'
        : _isDuration
            ? '${previous!.durationSec ?? '-'}秒'
            : (previous!.weightKg == null ? '${previous!.reps ?? '-'}' : '${formatWeight(previous!.weightKg)}×${previous!.reps ?? '-'}');

    return SizedBox(
      height: AppSize.setRow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          children: [
            SizedBox(
              width: _colSet,
              child: PressScale(
                child: PopupMenuButton<String>(
                  tooltip: '第 $number 组选项',
                  padding: EdgeInsets.zero,
                  onSelected: (v) {
                    if (v == 'remove') {
                      onRemove();
                    } else {
                      repo.updateSet(set.id, kind: v);
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'normal', child: Text('正式组')),
                    PopupMenuItem(value: 'warmup', child: Text('热身组')),
                    PopupMenuItem(value: 'drop', child: Text('递减组')),
                    PopupMenuItem(value: 'failure', child: Text('力竭组')),
                    PopupMenuItem(value: 'remove', child: Text('删除这一组')),
                  ],
                  child: Center(
                    child: Container(
                      width: 28,
                      height: 28,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        color: warm ? c.warmupBg : Colors.transparent,
                        border: warm ? null : Border.all(color: c.text.withValues(alpha: 0.12), width: 1),
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          warm ? 'W' : '$number',
                          style: AppText.numSmall.copyWith(fontSize: 16, color: warm ? c.warmupFg : (done ? c.text3 : c.text2)),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(prevText, maxLines: 1, style: AppText.numSmall.copyWith(color: c.text3, fontWeight: FontWeight.w500)),
              ),
            ),
            const SizedBox(width: 8),
            if (!_isDuration) ...[
              cell(weightText, () => _editSet(context, ref, SetPadField.weight), _colWeight, '第 $number 组重量'),
              const SizedBox(width: 8),
            ],
            if (timer != null)
              _RunningCell(timer: timer, width: _colReps, label: '第 $number 组倒计时')
            else
              cell(repsText, () => _isDuration ? _editDuration(context, ref) : _editSet(context, ref, SetPadField.reps), _colReps, '第 $number 组${_isDuration ? '时长' : '次数'}'),
            const SizedBox(width: 8),
            if (_isDuration) ...[
              _TimerButton(
                width: _colStart,
                running: timer != null,
                done: done,
                onStart: () => _startTimer(context, ref),
                onStop: () => ref.read(setTimerProvider.notifier).cancel(setId: set.id),
              ),
              const SizedBox(width: 8),
            ],
            SizedBox(
              width: _colCheck,
              height: AppSize.setCheck,
              child: PressScale(
                scale: PressScale.smallScale,
                child: Semantics(
                  button: true,
                  label: done ? '取消完成第 $number 组' : '完成第 $number 组',
                  child: Material(
                    color: done ? c.accent : Colors.transparent,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      side: done ? BorderSide.none : BorderSide(color: c.text.withValues(alpha: 0.16), width: 1),
                    ),
                    child: InkWell(
                      customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                      onTap: () => _toggle(context, ref),
                      child: Icon(AppIcons.check, size: 18, color: done ? c.onAccent : c.text3),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 倒数中的时间格：时间固定不可再调，读秒递减，归零显示「完成」。
class _RunningCell extends ConsumerWidget {
  const _RunningCell({required this.timer, required this.width, required this.label});
  final SetTimerState timer;
  final double width;
  final String label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final clock = ref.read(clockProvider);
    return SizedBox(
      width: width,
      height: AppSize.setCellH,
      child: DecoratedBox(
        decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(AppRadius.sm)),
        child: StreamBuilder<int>(
          stream: Stream.periodic(const Duration(milliseconds: 250), (i) => i),
          builder: (context, _) {
            final left = timer.remainingSec(clock());
            return Semantics(
              label: label,
              child: Center(
                child: Text(left == 0 ? '完成' : '$left',
                    key: const Key('set-timer-remaining'),
                    style: AppText.numMedium.copyWith(color: c.onAccent)),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 「开始 / 停止 / 完成」按钮：放在时间格和打勾之间。
class _TimerButton extends StatelessWidget {
  const _TimerButton({
    required this.width,
    required this.running,
    required this.done,
    required this.onStart,
    required this.onStop,
  });
  final double width;
  final bool running;
  final bool done;
  final VoidCallback onStart;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = done ? '完成' : (running ? '停止' : '开始');
    final VoidCallback? onTap = done ? null : (running ? onStop : onStart);
    return SizedBox(
      width: width,
      height: AppSize.setCellH,
      child: PressScale(
        scale: PressScale.chipScale,
        child: Material(
          color: done ? Colors.transparent : (running ? c.sunken : c.text),
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.sm),
            onTap: onTap,
            child: Center(
              child: Text(text,
                  key: Key('set-timer-button-$text'),
                  style: AppText.label.copyWith(
                    color: done ? c.text3 : (running ? c.text : c.bg),
                    fontWeight: FontWeight.w700,
                  )),
            ),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ 底部休息坞

class _Dock extends ConsumerStatefulWidget {
  const _Dock({required this.view});
  final WorkoutView view;

  @override
  ConsumerState<_Dock> createState() => _DockState();
}

class _DockState extends ConsumerState<_Dock> {
  DateTime? _alertedFor; // 已提醒过的休息结束时刻，避免重复震动

  /// 下一组：按动作顺序找第一个没完成的组。
  ({ExerciseBlock block, WorkoutSet set, int number})? _nextSet() {
    for (final b in widget.view.exercises) {
      for (var i = 0; i < b.sets.length; i++) {
        if (!b.sets[i].completed) return (block: b, set: b.sets[i], number: i + 1);
      }
    }
    return null;
  }

  Future<void> _completeNext() async {
    final next = _nextSet();
    if (next == null) {
      context.push('/workout/pick');
      return;
    }
    final repo = ref.read(workoutRepositoryProvider);
    final s = next.set;
    final ex = ref.read(exerciseByIdProvider)[next.block.exercise.exerciseId];
    final tracking = ex?.trackingType ?? TrackingType.weightReps;
    final isDuration = tracking == TrackingType.duration;
    final missingReps = isDuration ? s.durationSec == null : s.reps == null;
    final missingWeight = tracking == TrackingType.weightReps && s.weightKg == null;
    if (missingReps || missingWeight) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('先填第 ${next.number} 组的${missingWeight ? '重量和次数' : '次数'}')));
      return;
    }
    final best = await ref.read(bestBeforeProvider(
            (exerciseId: next.block.exercise.exerciseId, workoutId: widget.view.workout.id))
        .future);
    final pr = detectPr(best, SetEntry(weightKg: s.weightKg, reps: s.reps, kind: s.kind, completed: true));
    pr.isNotEmpty ? HapticFeedback.heavyImpact() : HapticFeedback.mediumImpact();
    ref.read(setTimerProvider.notifier).cancel(setId: s.id);
    await repo.setCompleted(s.id, true);
    ref.read(restTimerProvider.notifier).start(next.block.exercise.restSec ?? kDefaultRestSec);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final rest = ref.watch(restTimerProvider);
    final next = _nextSet();
    final label = next == null ? '添加动作' : '完成第 ${next.number} 组';

    final nextName = next == null ? null : ref.watch(exerciseByIdProvider)[next.block.exercise.exerciseId]?.nameZh;

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0, 0.3],
          colors: [c.bg.withValues(alpha: 0), c.bg],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 28, 12, 12),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: c.hero,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: c.onHero.withValues(alpha: 0.08), width: AppStroke.hairline),
              boxShadow: const [
                BoxShadow(color: Color(0x33000000), blurRadius: 24, spreadRadius: -6, offset: Offset(0, 12)),
                BoxShadow(color: Color(0x14000000), blurRadius: 4, offset: Offset(0, 2)),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (rest == null)
                    SizedBox(
                      height: scaledForText(context, 40),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(
                          children: [
                            Text(next == null ? '全部完成' : '接下来', style: AppText.label.copyWith(color: c.onHero2)),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                next == null ? '可以结束，或再加一个动作' : metaLine([nextName ?? '动作', '第 ${next.number} 组']),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.right,
                                style: AppText.label.copyWith(color: c.onHero, fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    StreamBuilder<int>(
                      stream: Stream.periodic(const Duration(milliseconds: 250), (i) => i),
                      builder: (context, _) {
                        final left = rest.remainingSec(ref.read(clockProvider)());
                        if (left == 0 && _alertedFor != rest.endsAt) {
                          _alertedFor = rest.endsAt;
                          HapticFeedback.vibrate();
                        }
                        return _RestRow(rest: rest, left: left);
                      },
                    ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: scaledForText(context, AppSize.buttonLarge),
                    child: PressScale(
                      child: FilledButton.icon(
                        onPressed: _completeNext,
                        icon: Icon(next == null ? AppIcons.plus : AppIcons.check, size: 18),
                        label: Text(label),
                        style: const ButtonStyle(minimumSize: WidgetStatePropertyAll(Size.fromHeight(AppSize.buttonLarge))),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RestRow extends ConsumerWidget {
  const _RestRow({required this.rest, required this.left});
  final RestState rest;
  final int left;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final notifier = ref.read(restTimerProvider.notifier);
    final over = left == 0;
    final pct = rest.totalSec == 0 ? 0.0 : (left / rest.totalSec).clamp(0.0, 1.0);

    Widget chip(String text, VoidCallback onTap, {bool numeric = true}) => Padding(
          padding: const EdgeInsets.only(left: 8),
          child: PressScale(
            scale: PressScale.chipScale,
            child: Material(
              color: c.hero2,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: InkWell(
                borderRadius: BorderRadius.circular(AppRadius.sm),
                onTap: onTap,
                child: SizedBox(
                  height: 36,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Center(
                      child: Text(text,
                          style: (numeric ? AppText.numSmall : AppText.label.copyWith(fontWeight: FontWeight.w600))
                              .copyWith(color: c.onHero)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 4, 0),
      child: Column(
        children: [
          SizedBox(
            height: scaledForText(context, 40),
            child: Row(
              children: [
                // 字体调大时左边的倒计时缩一点，右边的按钮始终完整留在屏幕里
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (over)
                          Text('休息结束，开始下一组', style: AppText.label.copyWith(color: c.onHero, fontWeight: FontWeight.w600))
                        else ...[
                          Text(formatDuration(Duration(seconds: left)),
                              key: const Key('rest-remaining'), style: AppText.numLarge.copyWith(color: c.onHero, height: 1)),
                          const SizedBox(width: 8),
                          Text('组间休息', style: AppText.caption.copyWith(color: c.onHero2)),
                        ],
                      ],
                    ),
                  ),
                ),
                if (!over) ...[
                  chip('−15', () => notifier.adjust(-15)),
                  chip('+15', () => notifier.adjust(15)),
                ],
                chip(over ? '关闭' : '跳过', notifier.skip, numeric: false),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.full),
              child: LinearProgressIndicator(
                value: over ? 0 : pct,
                minHeight: 3,
                backgroundColor: c.hero2,
                color: c.accent,
              ),
            ),
          ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}

/// 训练页的分区小标题：热身、正式训练、放松。
class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.section);
  final WorkoutSection section;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
      child: Text(section.label, style: AppText.label.copyWith(color: c.text2, fontWeight: FontWeight.w700)),
    );
  }
}
