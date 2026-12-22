import 'package:drift/drift.dart';

import 'package:my_fitness/core/db/app_database.dart';

/// 记住「正在进行的训练是不是由这台设备在练」。只存在本机，不上传。
///
/// 手机在练、网页也开着同一个账号时，网页要隔几分钟才拉一次数据，看起来像「很久没动」。
/// 只有最后动过这次训练的那台设备才替它自动暂停，别的设备不插手。
class WorkoutOwner {
  const WorkoutOwner._();

  static String keyFor(String uid) => 'workout_here:$uid';

  /// 本机刚开始、继续或改动了训练：把当前进行中的训练记到这台设备名下。
  static Future<void> claim(AppDatabase db, String uid) => db.customStatement(
        'INSERT OR REPLACE INTO sync_states (key, value) '
        'SELECT ?, id FROM workouts WHERE user_id = ? AND ended_at IS NULL AND deleted_at IS NULL '
        'ORDER BY started_at DESC LIMIT 1',
        [keyFor(uid), uid],
      );

  /// 这次训练是不是这台设备在练。
  static Future<bool> owns(AppDatabase db, String uid, String workoutId) async => await _current(db, uid) == workoutId;

  static Future<String?> _current(AppDatabase db, String uid) async {
    final r = await db.customSelect('SELECT value FROM sync_states WHERE key = ?',
        variables: [Variable<String>(keyFor(uid))]).getSingleOrNull();
    return r?.read<String>('value');
  }

  /// 从云端拉到了别的设备的改动：如果改的正是本机在练的这次训练，就交给那台设备。
  static Future<void> releaseIfTouched(AppDatabase db, String uid,
      {required String table, required Map<String, dynamic> row}) async {
    if (table != 'workouts' && table != 'workout_exercises' && table != 'workout_sets') return;
    final mine = await _current(db, uid);
    if (mine == null) return;
    final touched = switch (table) {
      'workouts' => row['id'],
      'workout_exercises' => row['workout_id'],
      _ => (await db.customSelect('SELECT workout_id FROM workout_exercises WHERE id = ?',
                  variables: [Variable<String>(row['workout_exercise_id'] as String)]).getSingleOrNull())
          ?.read<String>('workout_id'),
    };
    if (touched == mine) await db.customStatement('DELETE FROM sync_states WHERE key = ?', [keyFor(uid)]);
  }
}
