import 'dart:async' show TimeoutException;
import 'dart:io' show SocketException;

import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:my_fitness/core/config/env.dart';
import 'package:my_fitness/features/auth/validators.dart';

/// 用户名 + 密码登录。Supabase Auth 只认邮箱，所以把用户名映射成
/// 一个不对外收信的虚拟邮箱：alice -> alice@myfit.app。
/// 需要在 Supabase 后台关闭 Confirm email，否则注册后无法直接登录。
class AuthService {
  AuthService(this._client);

  final SupabaseClient _client;

  static String emailFor(String username) =>
      '${AuthValidators.normalizeUsername(username)}@${Env.emailDomain}';

  Future<void> signIn({
    required String username,
    required String password,
  }) async {
    await _client.auth.signInWithPassword(
      email: emailFor(username),
      password: password,
    );
  }

  Future<void> signUp({
    required String username,
    required String password,
    required String displayName,
    required String avatarRef,
  }) async {
    final name = AuthValidators.normalizeUsername(username);
    final res = await _client.auth.signUp(
      email: emailFor(name),
      password: password,
      data: {
        'username': name,
        'display_name': displayName.trim().isEmpty ? name : displayName.trim(),
        'avatar_ref': avatarRef,
      },
    );
    if (res.session == null) {
      // 邮箱确认没关：账号建了但没有会话。
      throw const AuthSetupException('请先在 Supabase 后台关闭 “Confirm email”');
    }
  }

  /// 改昵称：资料表（好友看的是它）和登录信息（本机立刻刷新用的是它）都要写。
  Future<void> updateDisplayName(String displayName) async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) throw const AuthException('未登录');
    final name = displayName.trim();
    await _client.from('profiles').update({'display_name': name}).eq('id', uid);
    await _client.auth.updateUser(UserAttributes(data: {'display_name': name}));
  }

  /// 改密码。登录着就能直接改；云端要求再确认一次身份时抛出 [CurrentPasswordRequired]，
  /// 带上 [currentPassword] 再来一次。
  Future<void> changePassword(String newPassword, {String? currentPassword}) async {
    if (currentPassword != null) {
      final email = _client.auth.currentUser?.email;
      if (email == null) throw const AuthException('未登录');
      await _client.auth.signInWithPassword(email: email, password: currentPassword);
    }
    try {
      await _client.auth.updateUser(UserAttributes(password: newPassword, currentPassword: currentPassword));
    } on AuthException catch (e) {
      final code = e.code ?? '';
      if (currentPassword == null && (code == 'reauthentication_needed' || code.startsWith('current_password'))) {
        throw const CurrentPasswordRequired();
      }
      rethrow;
    }
  }

  Future<void> signOut() => _client.auth.signOut();

  /// 把各种错误翻译成给用户看的中文提示。
  static String messageFor(Object error) {
    if (error is AuthSetupException) return error.message;
    if (error is CurrentPasswordRequired) return '为了安全，请再输入一次旧密码';
    if (error is TimeoutException || error is SocketException || error is AuthRetryableFetchException) {
      return '网络不可用，请检查网络后重试';
    }
    if (error is AuthApiException) {
      if (error.code == 'same_password') return '新密码不能和旧密码一样';
      if (error.code == 'weak_password') return '这个密码太容易被猜到，换一个复杂点的';
      final m = error.message.toLowerCase();
      if (m.contains('invalid login')) return '用户名或密码错误';
      if (m.contains('already registered') ||
          m.contains('already been registered') ||
          m.contains('database error')) {
        return '这个用户名已被占用，换一个试试';
      }
      if (m.contains('at least')) return '密码太短，至少 8 位';
      if (m.contains('rate limit') || m.contains('too many')) {
        return '操作太频繁，请稍后再试';
      }
    }
    return '操作失败，请稍后重试';
  }
}

class AuthSetupException implements Exception {
  const AuthSetupException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 云端要求先确认旧密码才能改密码。
class CurrentPasswordRequired implements Exception {
  const CurrentPasswordRequired();
}
