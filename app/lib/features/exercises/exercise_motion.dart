import 'dart:async';

import 'package:flutter/material.dart';

import 'package:my_fitness/core/theme/app_icons.dart';
import 'package:my_fitness/core/theme/app_theme.dart';
import 'package:my_fitness/features/exercises/exercise.dart';
import 'package:my_fitness/features/exercises/exercise_image.dart';

/// 动作演示：起始和结束两张照片轮流显示，看起来像在做动作。
/// 点一下暂停在当前这张，再点继续；系统开了「减少动画」时一开始就是暂停的。
class ExerciseMotion extends StatefulWidget {
  const ExerciseMotion({super.key, required this.exercise});
  final Exercise exercise;

  /// 每张停留多久
  static const hold = Duration(milliseconds: 1300);

  @override
  State<ExerciseMotion> createState() => _ExerciseMotionState();
}

class _ExerciseMotionState extends State<ExerciseMotion> {
  Timer? _timer;
  int _index = 0;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!(MediaQuery.maybeDisableAnimationsOf(context) ?? false)) _play();
  }

  void _play() => _timer = Timer.periodic(ExerciseMotion.hold, (_) {
        // 被别的页面盖住时不用动
        if (mounted && TickerMode.valuesOf(context).enabled) _next();
      });

  void _next() => setState(() => _index = (_index + 1) % widget.exercise.imageCount);

  void _toggle() => setState(() {
        if (_timer != null) {
          _timer!.cancel();
          _timer = null;
        } else {
          _next();
          _play();
        }
      });

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final e = widget.exercise;
    final playing = _timer != null;
    return LayoutBuilder(builder: (context, box) {
      final full = box.maxWidth / e.imageRatio;
      return Semantics(
        button: true,
        label: playing ? '暂停动作演示' : '播放动作演示',
        child: GestureDetector(
          onTap: _toggle,
          child: SizedBox(
            height: full > 300 ? 300 : full,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 第一张一直垫在底下，上面的淡入淡出时不会透出背景
                for (var i = 0; i < e.imageCount; i++)
                  AnimatedOpacity(
                    opacity: i == 0 || i == _index ? 1 : 0,
                    duration: AppMotion.standard,
                    child: ExerciseImage(exercise: e, index: i, radius: AppRadius.lg, cacheWidth: 800),
                  ),
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(color: c.hero.withValues(alpha: 0.6), shape: BoxShape.circle),
                    child: Icon(playing ? AppIcons.pause : AppIcons.play, size: 14, color: c.onHero),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }
}
