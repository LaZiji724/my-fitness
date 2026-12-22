import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:my_fitness/core/db/app_database.dart';
import 'package:my_fitness/core/theme/app_icons.dart';
import 'package:my_fitness/core/theme/app_theme.dart';
import 'package:my_fitness/core/widgets/app_ui.dart';
import 'package:my_fitness/core/widgets/press_scale.dart';
import 'package:my_fitness/features/exercises/exercise.dart';
import 'package:my_fitness/features/workout/workout_math.dart';
import 'package:my_fitness/features/workout/workout_providers.dart';
import 'package:my_fitness/features/workout/workout_repository.dart';

/// 进步曲线看什么：有重量的动作看最大重量或容量，自重看最多次数，按时间的看最长时间。
enum HistoryMetric {
  weight('最大重量', 'kg'),
  volume('容量', 'kg'),
  reps('最多次数', '次'),
  seconds('最长时间', '秒');

  const HistoryMetric(this.label, this.unit);
  final String label;
  final String unit;
}

/// 一次训练里的一个数值点。
typedef HistoryPoint = ({DateTime date, double value});

Iterable<WorkoutSet> _working(ExerciseSession s) => s.sets.where((x) => x.kind != 'warmup');

/// 这个动作的历史能看哪几种曲线，第一个是默认的。
List<HistoryMetric> metricsFor(Exercise e, List<ExerciseSession> sessions) {
  if (e.isTimed) return const [HistoryMetric.seconds];
  final weighted = sessions.any((s) => _working(s).any((x) => (x.weightKg ?? 0) > 0));
  return weighted ? const [HistoryMetric.weight, HistoryMetric.volume] : const [HistoryMetric.reps];
}

/// 每次训练取一个点；热身组不算，那次没有这个数值就跳过。
List<HistoryPoint> historyPoints(List<ExerciseSession> sessions, HistoryMetric m) {
  final out = <HistoryPoint>[];
  for (final s in sessions) {
    final sets = _working(s);
    double best(num? Function(WorkoutSet) of) => sets.fold<double>(0, (b, x) => (of(x) ?? 0) > b ? of(x)!.toDouble() : b);
    final v = switch (m) {
      HistoryMetric.weight => best((x) => x.weightKg),
      HistoryMetric.reps => best((x) => x.reps),
      HistoryMetric.seconds => best((x) => x.durationSec),
      HistoryMetric.volume => sets.fold<double>(0, (sum, x) => sum + (x.weightKg ?? 0) * (x.reps ?? 0)),
    };
    if (v > 0) out.add((date: DateTime.parse(s.workout.localDate), value: v));
  }
  return out;
}

String setText(WorkoutSet s) {
  if (s.reps == null && s.durationSec != null) return '${s.durationSec}秒';
  final kg = s.weightKg ?? 0;
  return kg > 0 ? '${formatWeight(kg)}×${s.reps ?? '-'}' : '${s.reps ?? '-'}次';
}

/// 动作详情页里的「历史记录」：进步曲线 + 最近几次练了什么，点一次可以打开那天的训练。
class ExerciseHistoryCard extends ConsumerStatefulWidget {
  const ExerciseHistoryCard({super.key, required this.exercise, this.showEmpty = true});
  final Exercise exercise;

  /// 还没练过时要不要留一句提示；给模板挑动作时不显示，免得占地方。
  final bool showEmpty;

  @override
  ConsumerState<ExerciseHistoryCard> createState() => _ExerciseHistoryCardState();
}

class _ExerciseHistoryCardState extends ConsumerState<ExerciseHistoryCard> {
  HistoryMetric? _metric;
  bool _all = false;

  static const _maxPoints = 20;
  static const _collapsed = 3;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final async = ref.watch(exerciseSessionsProvider(widget.exercise.id));
    final sessions = async.value;
    if (sessions == null) {
      return async.hasError
          ? Padding(
              padding: const EdgeInsets.only(top: AppSpace.s16),
              child: Text('历史记录读取失败', style: AppText.label.copyWith(color: c.text3)),
            )
          : const SizedBox.shrink();
    }
    if (sessions.isEmpty) {
      if (!widget.showEmpty) return const SizedBox.shrink();
      return _card(c, [Text('练过一次后，这里会显示进步曲线和每次的记录', style: AppText.label.copyWith(color: c.text3))]);
    }

    final metrics = metricsFor(widget.exercise, sessions);
    final metric = metrics.contains(_metric) ? _metric! : metrics.first;
    final points = historyPoints(sessions, metric);
    final shown = points.length > _maxPoints ? points.sublist(points.length - _maxPoints) : points;
    final newest = sessions.reversed.toList();
    final rows = _all ? newest : newest.take(_collapsed).toList();

    return _card(c, [
      if (points.isNotEmpty) ...[
        if (metrics.length > 1) ...[
          AppSegmented<HistoryMetric>(
            values: metrics,
            labels: [for (final m in metrics) m.label],
            selected: metric,
            onChanged: (m) => setState(() => _metric = m),
          ),
          const SizedBox(height: AppSpace.s16),
        ],
        _Headline(points: points, metric: metric),
        if (shown.length > 1) ...[
          const SizedBox(height: AppSpace.s12),
          _Chart(points: shown, metric: metric),
        ],
        const SizedBox(height: AppSpace.s12),
        const HairDivider(),
      ],
      for (final s in rows) _SessionRow(session: s),
      if (newest.length > _collapsed && !_all)
        Center(
          child: PressScale(
            child: TextButton(
              onPressed: () => setState(() => _all = true),
              style: TextButton.styleFrom(foregroundColor: c.text2),
              child: Text('显示全部 ${newest.length} 次'),
            ),
          ),
        ),
    ]);
  }

  Widget _card(AppColors c, List<Widget> children) => Padding(
        padding: const EdgeInsets.only(top: AppSpace.s16),
        child: AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('历史记录', style: AppText.caption.copyWith(color: c.text3, fontWeight: FontWeight.w600)),
              const SizedBox(height: AppSpace.s8),
              ...children,
            ],
          ),
        ),
      );
}

/// 最好成绩，以及比第一次进步了多少。
class _Headline extends StatelessWidget {
  const _Headline({required this.points, required this.metric});
  final List<HistoryPoint> points;
  final HistoryMetric metric;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final best = points.map((p) => p.value).reduce((a, b) => a > b ? a : b);
    final diff = points.last.value - points.first.value;
    final change = points.length < 2
        ? null
        : diff == 0
            ? '最近一次和第一次持平'
            : '最近一次比第一次 ${diff > 0 ? '+' : '−'}${formatWeight(diff.abs())} ${metric.unit}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(TextSpan(children: [
          TextSpan(text: '最好 ', style: AppText.label.copyWith(color: c.text2)),
          TextSpan(text: formatWeight(best), style: AppText.numLarge.copyWith(color: c.text)),
          TextSpan(text: ' ${metric.unit}', style: AppText.caption.copyWith(color: c.text3)),
        ])),
        if (change != null) Text(change, style: AppText.label.copyWith(color: c.text2)),
      ],
    );
  }
}

class _Chart extends StatelessWidget {
  const _Chart({required this.points, required this.metric});
  final List<HistoryPoint> points;
  final HistoryMetric metric;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final values = [for (final p in points) p.value];
    final hi = values.reduce((a, b) => a > b ? a : b);
    final lo = values.reduce((a, b) => a < b ? a : b);
    final label = AppText.caption.copyWith(color: c.text3);
    String md(DateTime d) => '${d.month}月${d.day}日';
    return Semantics(
      label: '${metric.label}曲线，从 ${formatWeight(values.first)} 到 ${formatWeight(values.last)} ${metric.unit}',
      excludeSemantics: true,
      child: Column(
        children: [
          SizedBox(
            height: 112,
            child: Row(
              children: [
                Expanded(
                  child: CustomPaint(
                    size: Size.infinite,
                    painter: _LinePainter(values: values, line: c.text, grid: c.line, dot: c.accent, ring: c.surface),
                  ),
                ),
                const SizedBox(width: AppSpace.s8),
                // 右边只标最高和最低，和两条横线对齐
                Column(
                  mainAxisAlignment: hi == lo ? MainAxisAlignment.center : MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(formatWeight(hi), style: label),
                    if (hi != lo) Text(formatWeight(lo), style: label),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpace.s4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [Text(md(points.first.date), style: label), Text(md(points.last.date), style: label)],
          ),
        ],
      ),
    );
  }
}

class _LinePainter extends CustomPainter {
  const _LinePainter({required this.values, required this.line, required this.grid, required this.dot, required this.ring});
  final List<double> values;
  final Color line;
  final Color grid;
  final Color dot;
  final Color ring;

  @override
  void paint(Canvas canvas, Size size) {
    final hi = values.reduce((a, b) => a > b ? a : b);
    final lo = values.reduce((a, b) => a < b ? a : b);
    const padX = 6.0;
    const padY = 8.0;
    double y(double v) => hi == lo ? size.height / 2 : padY + (size.height - 2 * padY) * (1 - (v - lo) / (hi - lo));
    Offset pt(int i) => Offset(padX + (size.width - 2 * padX) * i / (values.length - 1), y(values[i]));

    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final v in {hi, lo}) {
      canvas.drawLine(Offset(0, y(v)), Offset(size.width, y(v)), gridPaint);
    }
    final path = Path()..moveTo(pt(0).dx, pt(0).dy);
    for (var i = 1; i < values.length; i++) {
      path.lineTo(pt(i).dx, pt(i).dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
    // 最近一次：橙点外套一圈卡片底色，和线分开
    canvas.drawCircle(pt(values.length - 1), 6, Paint()..color = ring);
    canvas.drawCircle(pt(values.length - 1), 4, Paint()..color = dot);
  }

  @override
  bool shouldRepaint(_LinePainter old) => old.values != values || old.line != line || old.grid != grid;
}

class _SessionRow extends StatelessWidget {
  const _SessionRow({required this.session});
  final ExerciseSession session;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final d = DateTime.parse(session.workout.localDate);
    final thisYear = d.year == DateTime.now().year;
    return InkWell(
      onTap: () => context.push('/workout/record/${session.workout.id}'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: AppSize.touchMin),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.s8),
          child: Row(
            children: [
              SizedBox(
                width: scaledForText(context, 76),
                child: Text('${thisYear ? '' : '${d.year}年\n'}${d.month}月${d.day}日', style: AppText.label.copyWith(color: c.text2)),
              ),
              Expanded(
                child: Text(session.sets.map(setText).join('   '), style: AppText.numSmall.copyWith(color: c.text, fontWeight: FontWeight.w500)),
              ),
              const SizedBox(width: AppSpace.s8),
              Icon(AppIcons.chevronRight, size: 12, color: c.text3),
            ],
          ),
        ),
      ),
    );
  }
}
