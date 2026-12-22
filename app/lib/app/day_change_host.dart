import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:my_fitness/features/plan/plan_math.dart';
import 'package:my_fitness/features/plan/plan_providers.dart';
import 'package:my_fitness/features/workout/workout_providers.dart';

/// 包在整个应用外面：过了零点，或从后台切回来发现已经是新的一天，就让 [todayProvider] 重新取日期。
/// 没有它的话，应用开着过夜后首页、计划、日历、数据都还停在昨天。
class DayChangeHost extends ConsumerStatefulWidget {
  const DayChangeHost({super.key, required this.child, this.checkEvery = const Duration(seconds: 20)});
  final Widget child;
  final Duration checkEvery;

  @override
  ConsumerState<DayChangeHost> createState() => _DayChangeHostState();
}

class _DayChangeHostState extends ConsumerState<DayChangeHost> with WidgetsBindingObserver {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(widget.checkEvery, (_) => _check());
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  void _check() {
    if (dateOnly(ref.read(clockProvider)()) != ref.read(todayProvider)) ref.invalidate(todayProvider);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
