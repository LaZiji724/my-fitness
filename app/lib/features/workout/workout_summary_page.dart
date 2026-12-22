import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:my_fitness/core/theme/app_icons.dart';
import 'package:my_fitness/core/theme/app_theme.dart';
import 'package:my_fitness/core/widgets/app_ui.dart';
import 'package:my_fitness/core/widgets/press_scale.dart';
import 'package:my_fitness/features/plan/plan_providers.dart';
import 'package:my_fitness/features/plan/plan_widgets.dart';
import 'package:my_fitness/features/workout/summary_compare.dart';
import 'package:my_fitness/features/workout/workout_math.dart';
import 'package:my_fitness/features/workout/workout_providers.dart';
import 'package:my_fitness/features/workout/workout_repository.dart';

String formatSpan(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  if (h > 0) return '$h小时$m分';
  if (m > 0) return '$m分钟';
  return '${d.inSeconds}秒';
}

String formatVolume(double kg) =>
    kg >= 1000 ? '${(kg / 1000).toStringAsFixed(2)} 吨' : '${kg.round()} kg';

String prLabel(PrKind k) => switch (k) {
      PrKind.weight => '重量纪录',
      PrKind.reps => '次数纪录',
      PrKind.oneRepMax => '1RM 纪录',
    };

/// 训练结束后的总结：时长、总容量、组数，以及本次打破的纪录。
class WorkoutSummaryPage extends ConsumerWidget {
  const WorkoutSummaryPage({super.key, required this.summary});

  final WorkoutSummary summary;

  /// 自动暂停后接着练：计时从暂停处接着走，没做完的组都还在。
  Future<void> _resume(BuildContext context, WidgetRef ref) async {
    final w = await ref.read(workoutRepositoryProvider).resumeWorkout(summary.workoutId);
    if (!context.mounted) return;
    if (w == null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('现在没法继续这次训练')));
      context.go('/today');
      return;
    }
    // 和首页点「继续」一样：训练页压在首页上面，返回能回到首页
    final router = GoRouter.of(context);
    router.go('/today');
    router.push('/workout');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final byId = ref.watch(exerciseByIdProvider);
    final prs = summary.prs.entries.where((e) => e.value.isNotEmpty).toList();

    // 数字用等宽数字字体放大，单位缩小放在后面：一眼先看到「52」「12.35」「14」
    Widget stat(String text, String label) {
      final m = RegExp(r'^([0-9.]+)\s*(.*)$').firstMatch(text);
      final number = m?.group(1) ?? text;
      final unit = m?.group(2) ?? '';
      return Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: AppText.caption.copyWith(color: c.onHero2)),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text.rich(
                TextSpan(children: [
                  TextSpan(text: number, style: AppText.numLarge.copyWith(color: c.onHero, height: 1)),
                  if (unit.isNotEmpty) TextSpan(text: ' $unit', style: AppText.caption.copyWith(color: c.onHero2)),
                ]),
                maxLines: 1,
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(AppSpace.pageGutter, AppSpace.s16, AppSpace.pageGutter, AppSpace.s12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
              const SizedBox(height: AppSpace.s24),
              Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(AppRadius.md)),
                  child: Icon(AppIcons.fire, size: 26, color: c.onAccent),
                ),
              ),
              const SizedBox(height: AppSpace.s20),
              Text(summary.paused ? '训练已暂停' : '训练完成', style: AppText.titleLarge.copyWith(color: c.text)),
              const SizedBox(height: AppSpace.s4),
              Text(
                  summary.paused
                      ? (summary.unfinished > 0
                          ? '5 分钟没操作，已自动暂停，时长算到最后一次操作。还有 ${summary.unfinished} 组没做，都留着'
                          : '5 分钟没操作，已自动暂停，时长算到最后一次操作。动作都留着，可以接着加')
                      : summary.auto
                          ? '你有一阵子没操作了，已自动保存，时长算到最后一次操作'
                          : (prs.isEmpty ? '这次练得不错，记录已保存' : '破了 ${prs.length} 个动作的纪录，记录已保存'),
                  style: AppText.label.copyWith(color: c.text2)),
              const SizedBox(height: AppSpace.s24),
              HeroCard(
                child: Row(
                  children: [
                    stat(formatSpan(summary.duration), '时长'),
                    stat(formatVolume(summary.volume), '总容量'),
                    stat('${summary.setCount}', '完成组数'),
                  ],
                ),
              ),
              const SizedBox(height: AppSpace.s32),
              if (prs.isNotEmpty) ...[
                const SectionTitle('本次纪录'),
                const SizedBox(height: AppSpace.s12),
                    AppCard(
                      padding: EdgeInsets.zero,
                      child: Column(
                        children: [
                          for (final (i, e) in prs.indexed) ...[
                            if (i > 0) const HairDivider(indent: 64),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: AppSpace.s16, vertical: AppSpace.s12),
                              child: Row(
                                children: [
                                  Container(
                                    width: 36,
                                    height: 36,
                                    decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(AppRadius.sm)),
                                    child: Icon(AppIcons.trophy, size: 18, color: c.accentText),
                                  ),
                                  const SizedBox(width: AppSpace.s12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(byId[e.key]?.nameZh ?? '动作',
                                            style: AppText.body.copyWith(color: c.text, fontWeight: FontWeight.w600)),
                                        Text(e.value.map(prLabel).join('、'), style: AppText.label.copyWith(color: c.accentText)),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                const SizedBox(height: AppSpace.s32),
              ],
              // 自动暂停的还没练完，先不比
              if (!summary.paused) SummaryCompareCard(workoutId: summary.workoutId),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: AppSpace.s12),
              if (summary.paused) ...[
                PressScale(
                  child: ElevatedButton(
                    style: const ButtonStyle(minimumSize: WidgetStatePropertyAll(Size.fromHeight(AppSize.buttonLarge))),
                    onPressed: () => context.go('/today'),
                    child: const Text('先回首页'),
                  ),
                ),
                const SizedBox(height: AppSpace.s12),
                PressScale(
                  child: FilledButton(
                    style: const ButtonStyle(minimumSize: WidgetStatePropertyAll(Size.fromHeight(AppSize.buttonLarge))),
                    onPressed: () => _resume(context, ref),
                    child: const Text('继续训练'),
                  ),
                ),
              ] else ...[
                _SaveTemplateButton(workoutId: summary.workoutId),
                const SizedBox(height: AppSpace.s12),
                PressScale(
                  child: FilledButton(
                    style: const ButtonStyle(minimumSize: WidgetStatePropertyAll(Size.fromHeight(AppSize.buttonLarge))),
                    onPressed: () => context.go('/today'),
                    child: const Text('完成'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 把这次训练存成模板，下次一键带入同样的动作和组数。
class _SaveTemplateButton extends ConsumerStatefulWidget {
  const _SaveTemplateButton({required this.workoutId});
  final String workoutId;

  @override
  ConsumerState<_SaveTemplateButton> createState() => _SaveTemplateButtonState();
}

class _SaveTemplateButtonState extends ConsumerState<_SaveTemplateButton> {
  bool _saved = false;

  Future<void> _save() async {
    final view = await ref.read(workoutRepositoryProvider).loadWorkout(widget.workoutId);
    if (view == null || !mounted) return;
    final name = await promptName(context,
        title: '存为模板', initial: view.workout.name ?? '', hint: '模板名称，如 推日', confirm: '保存');
    if (name == null || !mounted) return;
    await ref.read(planRepositoryProvider).templateFromWorkout(view, name);
    if (!mounted) return;
    setState(() => _saved = true);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('已存为模板，可在「计划 → 模板」里查看')));
  }

  @override
  Widget build(BuildContext context) {
    return PressScale(
      child: ElevatedButton.icon(
        onPressed: _saved ? null : _save,
        icon: Icon(_saved ? AppIcons.check : AppIcons.saveTemplate, size: 18),
        label: Text(_saved ? '已存为模板' : '存为模板'),
      ),
    );
  }
}
