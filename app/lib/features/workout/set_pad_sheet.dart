import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:my_fitness/core/theme/app_icons.dart';
import 'package:my_fitness/core/theme/app_theme.dart';
import 'package:my_fitness/core/widgets/press_scale.dart';
import 'package:my_fitness/features/workout/workout_math.dart' show formatWeight;

enum SetPadField { weight, reps }

typedef SetPadResult = ({double? weightKg, int? reps});

/// 一个键盘填完一组的重量和次数：上面两格点哪个填哪个，点「确定」一起保存。
/// 点遮罩关闭返回 null；没填的那一格返回 null。
Future<SetPadResult?> showSetPad(
  BuildContext context, {
  required String title,
  SetPadField field = SetPadField.weight,
  double? weightKg,
  int? reps,
  bool bodyweight = false,
}) =>
    showModalBottomSheet<SetPadResult>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _SetPad(title: title, field: field, weightKg: weightKg, reps: reps, bodyweight: bodyweight),
    );

class _SetPad extends StatefulWidget {
  const _SetPad({required this.title, required this.field, this.weightKg, this.reps, required this.bodyweight});
  final String title;
  final SetPadField field;
  final double? weightKg;
  final int? reps;
  final bool bodyweight;

  @override
  State<_SetPad> createState() => _SetPadState();
}

class _SetPadState extends State<_SetPad> {
  late SetPadField _field = widget.field;
  late final Map<SetPadField, String> _text = {
    SetPadField.weight: widget.weightKg == null ? '' : _format(widget.weightKg!),
    SetPadField.reps: widget.reps?.toString() ?? '',
  };

  /// 刚切到这一格时，第一次按数字键是替换原来的值
  bool _fresh = true;

  static String _format(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  bool get _decimal => _field == SetPadField.weight;

  void _pick(SetPadField f) {
    HapticFeedback.selectionClick();
    setState(() {
      _field = f;
      _fresh = true;
    });
  }

  void _key(String k) {
    HapticFeedback.selectionClick();
    setState(() {
      var t = _text[_field]!;
      if (k == '⌫') {
        _fresh = false;
        _text[_field] = t.isEmpty ? '' : t.substring(0, t.length - 1);
        return;
      }
      if (k == '.' && !_decimal) return;
      if (_fresh) {
        t = '';
        _fresh = false;
      }
      if (k == '.') {
        if (t.contains('.')) return;
        t = t.isEmpty ? '0.' : '$t.';
      } else {
        if (t == '0') t = '';
        if (t.length >= (_decimal ? 6 : 4)) return;
        t += k;
      }
      _text[_field] = t;
    });
  }

  void _step(double delta) {
    HapticFeedback.selectionClick();
    setState(() {
      final next = ((double.tryParse(_text[_field]!) ?? 0) + delta).clamp(0, 9999).toDouble();
      _text[_field] = _format(double.parse(next.toStringAsFixed(2)));
      _fresh = false;
    });
  }

  void _done() => Navigator.pop<SetPadResult>(context, (
        weightKg: double.tryParse(_text[SetPadField.weight]!),
        reps: double.tryParse(_text[SetPadField.reps]!)?.round(),
      ));

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const keys = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '.', '0', '⌫'];
    final steps = _decimal ? const [-5.0, -2.5, 2.5, 5.0] : const [-2.0, -1.0, 1.0, 2.0];

    Widget field(SetPadField f, String label, String empty) {
      final on = f == _field;
      final text = _text[f]!;
      return Expanded(
        child: PressScale(
          scale: PressScale.cardScale,
          child: Semantics(
            button: true,
            selected: on,
            label: '填$label',
            child: Material(
              color: on ? c.surface : c.sunken,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.md),
                side: BorderSide(color: on ? c.text : Colors.transparent, width: 1.5),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(AppRadius.md),
                onTap: () => _pick(f),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Column(
                    children: [
                      Text(label, style: AppText.caption.copyWith(color: on ? c.text : c.text3)),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          text.isEmpty ? empty : text,
                          key: Key('set-pad-${f.name}'),
                          style: AppText.numLarge.copyWith(color: text.isEmpty ? c.text3 : (on ? c.text : c.text2)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(AppSpace.s16, 0, AppSpace.s16, AppSpace.s16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.title, style: AppText.titleMedium.copyWith(color: c.text)),
            const SizedBox(height: AppSpace.s12),
            Row(
              children: [
                field(SetPadField.weight, '公斤', widget.bodyweight ? '自重' : '0'),
                const SizedBox(width: AppSpace.s8),
                field(SetPadField.reps, '次数', '0'),
              ],
            ),
            const SizedBox(height: AppSpace.s8),
            Row(
              children: [
                for (final (i, s) in steps.indexed) ...[
                  if (i > 0) const SizedBox(width: AppSpace.s8),
                  Expanded(child: _PadKey(label: '${s < 0 ? '−' : '+'}${formatWeight(s.abs())}', height: 40, outlined: true, onTap: () => _step(s))),
                ],
              ],
            ),
            const SizedBox(height: AppSpace.s8),
            for (var r = 0; r < 4; r++) ...[
              Row(
                children: [
                  for (var i = 0; i < 3; i++) ...[
                    if (i > 0) const SizedBox(width: AppSpace.s8),
                    Expanded(
                      child: _PadKey(
                        label: keys[r * 3 + i],
                        height: AppSize.keypadKey,
                        plain: r == 3 && i != 1,
                        enabled: keys[r * 3 + i] != '.' || _decimal,
                        onTap: () => _key(keys[r * 3 + i]),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppSpace.s8),
            ],
            const SizedBox(height: AppSpace.s4),
            PressScale(child: FilledButton(onPressed: _done, child: const Text('确定'))),
          ],
        ),
      ),
    );
  }
}

class _PadKey extends StatelessWidget {
  const _PadKey({required this.label, required this.height, required this.onTap, this.outlined = false, this.plain = false, this.enabled = true});
  final String label;
  final double height;
  final VoidCallback onTap;

  /// 加减快捷键：只有描边
  final bool outlined;

  /// 小数点、退格：没有底色
  final bool plain;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final radius = BorderRadius.circular(outlined ? AppRadius.sm : AppRadius.md);
    return PressScale(
      scale: PressScale.chipScale,
      child: Material(
        color: outlined || plain ? Colors.transparent : c.sunken,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: outlined ? BorderSide(color: c.text.withValues(alpha: 0.14), width: 1) : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: enabled ? onTap : null,
          child: SizedBox(
            height: height,
            child: Center(
              child: label == '⌫'
                  ? Icon(AppIcons.backspace, color: c.text, semanticLabel: '退格')
                  : FittedBox(
                      child: Text(label,
                          style: (outlined ? AppText.numSmall : AppText.numMedium)
                              .copyWith(color: enabled ? c.text : c.text3.withValues(alpha: 0.4))),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
