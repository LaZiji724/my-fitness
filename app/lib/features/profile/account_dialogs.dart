import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:my_fitness/core/theme/app_icons.dart';
import 'package:my_fitness/core/theme/app_theme.dart';
import 'package:my_fitness/core/widgets/app_ui.dart';
import 'package:my_fitness/features/auth/auth_providers.dart';
import 'package:my_fitness/features/auth/auth_service.dart';
import 'package:my_fitness/features/auth/validators.dart';

/// 改昵称。
Future<void> showNicknameDialog(BuildContext context) =>
    _show(context, const _NicknameDialog(), '昵称已修改');

/// 改密码：登录着就能直接设新密码，忘了旧密码也能用。
Future<void> showPasswordDialog(BuildContext context) =>
    _show(context, const _PasswordDialog(), '密码已修改，下次登录请用新密码');

Future<void> _show(BuildContext context, Widget dialog, String done) async {
  final messenger = ScaffoldMessenger.of(context);
  final ok = await showDialog<bool>(context: context, builder: (_) => dialog);
  if (ok != true) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(done)));
}

/// 登录页「忘记密码」的说明。
Future<void> showForgotPasswordDialog(BuildContext context) => showDialog<void>(
      context: context,
      builder: (ctx) => AppDialog(
        title: '忘记密码了？',
        message: '账号没有绑定邮箱或手机号，没法自动找回。\n\n'
            '如果还有别的设备登录着这个账号，在那台设备上打开「我的 → 修改密码」，可以直接设一个新密码。\n\n'
            '所有设备都退出了的话，需要请软件的管理员在云端后台重置。',
        actions: [
          AppDialogAction('知道了', kind: AppDialogActionKind.primary, onPressed: () => Navigator.pop(ctx)),
        ],
      ),
    );

/// 两个对话框共用：校验、提交中不可点、出错时把原因显示在输入框下面。
mixin _SubmitState<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  final form = GlobalKey<FormState>();
  bool busy = false;
  String? error;

  Future<void> submit(Future<void> Function(AuthService auth) action) async {
    if (busy || !(form.currentState?.validate() ?? false)) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action(ref.read(authServiceProvider)).timeout(const Duration(seconds: 30));
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = onError(e);
        });
      }
    }
  }

  String onError(Object e) => AuthService.messageFor(e);

  Widget dialog({required String title, String? message, required List<Widget> fields, required VoidCallback onSave}) =>
      PopScope(
        canPop: !busy,
        child: AppDialog(
          title: title,
          message: message,
          content: SingleChildScrollView(
            child: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ...fields,
                  if (error != null) ...[
                    const SizedBox(height: AppSpace.s12),
                    Text(error!, style: AppText.label.copyWith(color: context.colors.danger)),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            AppDialogAction('取消', onPressed: busy ? null : () => Navigator.pop(context, false)),
            AppDialogAction(busy ? '保存中…' : '保存', kind: AppDialogActionKind.primary, onPressed: busy ? null : onSave),
          ],
        ),
      );
}

class _NicknameDialog extends ConsumerStatefulWidget {
  const _NicknameDialog();

  @override
  ConsumerState<_NicknameDialog> createState() => _NicknameDialogState();
}

class _NicknameDialogState extends ConsumerState<_NicknameDialog> with _SubmitState {
  late final _name = TextEditingController(text: ref.read(profileSummaryProvider)?.displayName ?? '');

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() => submit((auth) => auth.updateDisplayName(_name.text));

  @override
  Widget build(BuildContext context) => dialog(
        title: '修改昵称',
        message: '好友看到的也是这个名字。登录用的用户名不会变。',
        fields: [
          TextFormField(
            controller: _name,
            enabled: !busy,
            autofocus: true,
            maxLength: 20,
            decoration: const InputDecoration(labelText: '昵称'),
            validator: (v) => (v ?? '').trim().isEmpty ? '请输入昵称' : AuthValidators.displayName(v),
            onFieldSubmitted: (_) => _save(),
          ),
        ],
        onSave: _save,
      );
}

class _PasswordDialog extends ConsumerStatefulWidget {
  const _PasswordDialog();

  @override
  ConsumerState<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends ConsumerState<_PasswordDialog> with _SubmitState {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _again = TextEditingController();
  bool _obscure = true;

  /// 平时不问旧密码；云端要求再确认一次身份时才显示这一栏。
  bool _askCurrent = false;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _again.dispose();
    super.dispose();
  }

  void _save() => submit(
      (auth) => auth.changePassword(_next.text, currentPassword: _askCurrent ? _current.text : null));

  @override
  String onError(Object e) {
    if (e is CurrentPasswordRequired) _askCurrent = true;
    return super.onError(e);
  }

  Widget _field(TextEditingController controller, String label, String? Function(String?) validator,
          {bool autofocus = false, bool last = false}) =>
      TextFormField(
        controller: controller,
        enabled: !busy,
        autofocus: autofocus,
        obscureText: _obscure,
        textInputAction: last ? TextInputAction.done : TextInputAction.next,
        onFieldSubmitted: last ? (_) => _save() : null,
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: last
              ? null
              : IconButton(
                  tooltip: _obscure ? '显示密码' : '隐藏密码',
                  icon: Icon(_obscure ? AppIcons.eye : AppIcons.eyeOff, size: 20),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
        ),
        validator: validator,
      );

  @override
  Widget build(BuildContext context) => dialog(
        title: '修改密码',
        message: '改好后，其他设备可能需要用新密码重新登录。',
        fields: [
          if (_askCurrent) ...[
            _field(_current, '旧密码', AuthValidators.loginPassword),
            const SizedBox(height: AppSpace.s12),
          ],
          _field(_next, '新密码（至少 8 位）', AuthValidators.newPassword, autofocus: true),
          const SizedBox(height: AppSpace.s12),
          _field(_again, '再输一遍新密码', (v) => v == _next.text ? null : '两次输入的不一样', last: true),
        ],
        onSave: _save,
      );
}
