import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_fitness/core/theme/app_theme.dart';
import 'package:my_fitness/features/auth/auth_providers.dart';
import 'package:my_fitness/features/auth/auth_service.dart';
import 'package:my_fitness/features/auth/login_page.dart';
import 'package:my_fitness/features/friends/friend_models.dart';
import 'package:my_fitness/features/profile/account_dialogs.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeAuth extends AuthService {
  _FakeAuth() : super(SupabaseClient('https://example.supabase.co', 'test-key'));
  final calls = <String>[];
  Object? error;

  @override
  Future<void> updateDisplayName(String displayName) async => calls.add('name:$displayName');

  @override
  Future<void> changePassword(String newPassword, {String? currentPassword}) async {
    calls.add('password:$newPassword:$currentPassword');
    final e = error;
    error = null;
    if (e != null) throw e;
  }
}

void main() {
  late _FakeAuth auth;
  setUp(() => auth = _FakeAuth());

  Future<void> open(WidgetTester tester, Future<void> Function(BuildContext) show) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        authServiceProvider.overrideWithValue(auth),
        profileSummaryProvider.overrideWithValue(const ProfileSummary(
            username: 'alice', displayName: '小爱', avatarKind: 'preset', avatarRef: 'avatar_01')),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => show(c), child: const Text('打开')))),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  testWidgets('改昵称：不能为空，保存后提示', (tester) async {
    await open(tester, showNicknameDialog);
    expect(find.text('小爱'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '  ');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('请输入昵称'), findsOneWidget);
    expect(auth.calls, isEmpty);
    await tester.enterText(find.byType(TextFormField), '铁牛');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(auth.calls, ['name:铁牛']);
    expect(find.text('昵称已修改'), findsOneWidget);
  });

  testWidgets('改密码：太短、两次不一致都不提交；正确时直接改，不问旧密码', (tester) async {
    await open(tester, showPasswordDialog);
    final fields = find.byType(TextFormField);
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.at(0), '1234567');
    await tester.enterText(fields.at(1), '12345678');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('密码至少 8 位'), findsOneWidget);
    expect(find.text('两次输入的不一样'), findsOneWidget);
    expect(auth.calls, isEmpty);

    await tester.enterText(fields.at(0), '12345678');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(auth.calls, ['password:12345678:null']);
    expect(find.textContaining('密码已修改'), findsOneWidget);
  });

  testWidgets('云端要求确认身份时，多出一栏旧密码', (tester) async {
    auth.error = const CurrentPasswordRequired();
    await open(tester, showPasswordDialog);
    await tester.enterText(find.byType(TextFormField).at(0), '12345678');
    await tester.enterText(find.byType(TextFormField).at(1), '12345678');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsNWidgets(3));
    await tester.enterText(find.byType(TextFormField).at(0), 'old-pass');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(auth.calls.last, 'password:12345678:old-pass');
    expect(find.textContaining('密码已修改'), findsOneWidget);
  });

  testWidgets('登录页有「忘记密码」说明', (tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [authServiceProvider.overrideWithValue(auth)],
      child: MaterialApp(theme: AppTheme.light(), home: const LoginPage()),
    ));
    await tester.ensureVisible(find.text('忘记密码？'));
    await tester.tap(find.text('忘记密码？'));
    await tester.pumpAndSettle();
    expect(find.textContaining('我的 → 修改密码'), findsOneWidget);
  });

  test('改密码的出错提示', () {
    expect(AuthService.messageFor(AuthApiException('x', statusCode: '422', code: 'same_password')), '新密码不能和旧密码一样');
    expect(AuthService.messageFor(AuthApiException('Invalid login credentials', statusCode: '400')), '用户名或密码错误');
  });

  test('好友的训练记录：一组都没做的动作不列出来，没公开运动量时照旧', () {
    FriendWorkout parse(List<Object> ex) =>
        FriendWorkout.fromJson({'id': 'w', 'local_date': '2026-12-22', 'exercises': ex});
    final open = parse([
      {'name': '卧推', 'sets': [{'reps': 8}]},
      {'name': '没做的深蹲', 'sets': <Object>[]},
    ]);
    expect(open.exercises!.map((e) => e.name), ['卧推']);
    final hidden = parse([{'name': '卧推'}, {'name': '深蹲'}]);
    expect(hidden.exercises, hasLength(2));

    final activity = FriendActivity.fromJson({
      'workouts': [
        {'id': 'a', 'local_date': '2026-12-22', 'exercises': <Object>[]},
        {'id': 'b', 'local_date': '2026-12-21', 'exercises': [{'name': '卧推'}]},
        {'id': 'c', 'local_date': '2026-12-20'}, // 没公开做了哪些动作
      ],
    });
    expect(activity.workouts!.map((w) => w.id), ['b', 'c']);
  });
}
