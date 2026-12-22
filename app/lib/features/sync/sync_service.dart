// ignore_for_file: prefer_initializing_formals
import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import 'package:uuid/uuid.dart';

import 'package:my_fitness/core/db/app_database.dart';
import 'package:my_fitness/features/sync/sync_remote.dart';
import 'package:my_fitness/features/workout/workout_owner.dart';

/// 把 drift 数据类转成云端 JSON 时用：时间一律用 UTC 的 ISO 字符串（云端是 timestamptz）。
class _IsoSerializer extends ValueSerializer {
  const _IsoSerializer();

  @override
  T fromJson<T>(dynamic json) {
    if (json == null) return null as T;
    if (T == DateTime || T == _typeOf<DateTime?>()) {
      return DateTime.parse(json as String).toLocal() as T;
    }
    if ((T == double || T == _typeOf<double?>()) && json is num) {
      return json.toDouble() as T;
    }
    if ((T == int || T == _typeOf<int?>()) && json is num) {
      return json.toInt() as T;
    }
    return json as T;
  }

  @override
  dynamic toJson<T>(T value) {
    if (value is DateTime) return value.toUtc().toIso8601String();
    return value;
  }
}

Type _typeOf<X>() => X;

const _ser = _IsoSerializer();

String _snake(String camel) =>
    camel.replaceAllMapped(RegExp('[A-Z]'), (m) => '_${m[0]!.toLowerCase()}');

String _camel(String snake) =>
    snake.replaceAllMapped(RegExp('_([a-z])'), (m) => m[1]!.toUpperCase());

/// 一张要同步的表。顺序即推送顺序：被外键引用的表排在前面。
class SyncTableSpec<T extends Table, D extends DataClass> {
  const SyncTableSpec(this.table, this.fromJson);
  final TableInfo<T, D> table;
  final D Function(Map<String, dynamic> json, {ValueSerializer? serializer}) fromJson;

  String get name => table.actualTableName;
}

class SyncReport {
  const SyncReport({this.pushed = 0, this.pulled = 0});
  final int pushed;
  final int pulled;
}

/// 有几行数据云端不接受（比如数值超出范围）。其余数据已经正常同步完了，
/// 这几行留在本机，改正后会自动重传。
class SyncRejectedException implements Exception {
  const SyncRejectedException({required this.count, required this.table, required this.cause});
  final int count;

  /// 第一条被拒绝的数据在哪张表
  final String table;
  final PostgrestException cause;

  @override
  String toString() => 'SyncRejectedException($count 行，$table：$cause)';
}

/// 本地优先的双向同步：先按游标拉取云端更新，再推送本地改动。
/// 冲突规则：同一行两边都改过时，修改时间较晚的一边获胜（云端的修改时间是它收到的时间）。
/// 例外：拉回来的正是本机自己刚推上去的那一版时，不算「别处改过」，本机之后的新改动照样保留。
///
/// 本机数据库是按账号隔离的：每一行都带 user_id，拉取游标、上次同步时间也各记各的，
/// 推送只推当前账号自己的改动。换账号登录后，新账号从云端完整拉取自己的数据，
/// 不会看到、也不会上传上一个账号的内容。
class SyncService {
  SyncService(this._db, this._remote, {required String Function() userId,
      this.pageSize = 500,
      this.requestTimeout = const Duration(seconds: 30)})
      : _userId = userId;

  final AppDatabase _db;
  final SyncRemote _remote;
  final String Function() _userId;
  final int pageSize;

  /// 单次请求最多等多久。网络卡死时到点就放弃这一轮，下一轮再试，不会一直停在「同步中」。
  final Duration requestTimeout;
  Future<SyncReport>? _running;

  String get _lastSyncKey => 'last_sync:${_userId()}';
  String _cursorKey(SyncTableSpec t) => 'cursor:${_userId()}:${t.name}';
  String _pushedKey(SyncTableSpec t) => 'pushed:${_userId()}:${t.name}';

  late final List<SyncTableSpec> tables = [
    SyncTableSpec(_db.templates, Template.fromJson),
    SyncTableSpec(_db.templateExercises, TemplateExercise.fromJson),
    SyncTableSpec(_db.plans, Plan.fromJson),
    SyncTableSpec(_db.planDays, PlanDay.fromJson),
    SyncTableSpec(_db.workouts, Workout.fromJson),
    SyncTableSpec(_db.workoutExercises, WorkoutExercise.fromJson),
    SyncTableSpec(_db.workoutSets, WorkoutSet.fromJson),
    SyncTableSpec(_db.bodyMetrics, BodyMetric.fromJson),
    SyncTableSpec(_db.favoritePrograms, FavoriteProgram.fromJson),
    SyncTableSpec(_db.exercisePrefs, ExercisePref.fromJson),
  ];

  /// 同一时刻只跑一轮；重复调用直接复用正在进行的那一轮。
  Future<SyncReport> syncNow() => _running ??= _run().whenComplete(() => _running = null);

  Future<SyncReport> _run() async {
    var pushed = 0, pulled = 0;
    await _dropLegacyState();
    // 先拉后推：拉取时本地「更晚的未推送改动」会被保留，较旧的会被云端覆盖；
    // 如果先推，会把另一台设备较新的改动直接盖掉。
    for (final t in tables) {
      pulled += await _pull(t);
    }
    await _repairConflicts();
    final rejected = <({String table, PostgrestException error})>[];
    for (final t in tables) {
      pushed += await _push(t, rejected);
    }
    await _db.customStatement(
      'INSERT OR REPLACE INTO sync_states (key, value) VALUES (?, ?)',
      [_lastSyncKey, DateTime.now().toUtc().toIso8601String()],
    );
    if (rejected.isNotEmpty) {
      throw SyncRejectedException(count: rejected.length, table: rejected.first.table, cause: rejected.first.error);
    }
    return SyncReport(pushed: pushed, pulled: pulled);
  }

  /// 旧版本不分账号的游标（`cursor:表名`、`last_sync`）：不知道属于谁，直接丢弃，
  /// 换成按账号记录的新游标（代价只是第一次多拉一遍自己的数据）。
  Future<void> _dropLegacyState() => _db.customStatement(
      "DELETE FROM sync_states WHERE key = 'last_sync' OR (key LIKE 'cursor:%' AND key NOT LIKE 'cursor:%:%')");

  /// 当前账号是否还有没推送的本地改动。
  Future<bool> hasDirty() async {
    for (final t in tables) {
      final r = await _db
          .customSelect('SELECT 1 AS x FROM ${t.name} WHERE dirty = 1 AND user_id = ? LIMIT 1',
              variables: [Variable<String>(_userId())], readsFrom: {t.table})
          .get();
      if (r.isNotEmpty) return true;
    }
    return false;
  }

  Future<DateTime?> lastSyncAt() async {
    final r = await _db.customSelect('SELECT value FROM sync_states WHERE key = ?',
        variables: [Variable<String>(_lastSyncKey)]).get();
    return r.isEmpty ? null : DateTime.tryParse(r.first.read<String>('value'))?.toLocal();
  }

  // ------------------------------------------------------------------ 推送

  /// 「腾位置」的行：已删除的，以及（计划表）已取消「当前」的。
  /// 云端有「同一时刻只能有一个当前计划」之类的唯一约束，这类行必须先于「占位置」的行上传，
  /// 否则同一批里新计划先到、旧计划后到，云端就会报 23505（重复键）。
  String _releasesSlot(SyncTableSpec t) =>
      t.name == 'plans' ? '(deleted_at IS NOT NULL OR is_active = 0)' : '(deleted_at IS NOT NULL)';

  /// 每张表一轮里最多容忍多少行被拒绝；超过就先放下这张表，免得一行行试个没完。
  static const _maxRejectedPerTable = 20;

  /// 这个错误是不是「这一行数据本身有问题」（数值超范围、违反约束、不归自己所有），
  /// 是的话只跳过这一行；登录失效、缺表、网络等问题则整轮停下。
  static bool _isRowError(PostgrestException e) {
    final code = e.code ?? '';
    return code.length == 5 && (code.startsWith('22') || code.startsWith('23') || code == '42501');
  }

  Future<int> _push(SyncTableSpec t, List<({String table, PostgrestException error})> rejected) async {
    var total = 0;
    final skipped = <String>{};
    while (true) {
      final rows = await _db
          .customSelect(
              'SELECT * FROM ${t.name} WHERE dirty = 1 AND user_id = ? '
              '${skipped.isEmpty ? '' : 'AND id NOT IN (${List.filled(skipped.length, '?').join(', ')}) '}'
              'ORDER BY CASE WHEN ${_releasesSlot(t)} THEN 0 ELSE 1 END, updated_at, id LIMIT $pageSize',
              variables: [Variable<String>(_userId()), for (final id in skipped) Variable<String>(id)],
              readsFrom: {t.table})
          .get();
      if (rows.isEmpty) return total;
      final before = skipped.length;
      await _pushRows(t, rows, (row, e) {
        skipped.add(row.read<String>('id'));
        rejected.add((table: t.name, error: e));
        return skipped.length < _maxRejectedPerTable;
      });
      total += rows.length - (skipped.length - before);
      if (rows.length < pageSize || skipped.length >= _maxRejectedPerTable) return total;
    }
  }

  /// 推一批；整批被拒绝时对半拆开再推，直到找出有问题的那几行，其余照常上传。
  /// [onReject] 返回 false 表示问题太多，不再往下试。返回值同义。
  Future<bool> _pushRows(
      SyncTableSpec t, List<QueryRow> rows, bool Function(QueryRow row, PostgrestException e) onReject) async {
    final json = _toJson(t, rows);
    // 先记下「推的是哪一版」再发请求：就算请求超时、其实已经到了云端，下次也认得出那是自己推的
    await _rememberPushed(t, json);
    try {
      await _remote.upsert(t.name, json).timeout(requestTimeout);
    } on PostgrestException catch (e) {
      if (!_isRowError(e)) rethrow;
      if (rows.length == 1) return onReject(rows.single, e);
      final half = rows.length ~/ 2;
      return await _pushRows(t, rows.sublist(0, half), onReject) && await _pushRows(t, rows.sublist(half), onReject);
    }
    await _markClean(t, rows);
    return true;
  }

  // ---- 认出「自己推上去的那一版」

  /// 一行数据的指纹：不含修改时间（云端会改写它）和同步标记，小数按云端的两位精度比较。
  String _fingerprint(SyncTableSpec t, Map<String, dynamic> snakeJson) {
    final json = <String, dynamic>{
      for (final e in snakeJson.entries) _camel(e.key): e.value,
      'dirty': false,
    };
    final m = t.fromJson(json, serializer: _ser).toJson(serializer: _ser)
      ..remove('dirty')
      ..remove('updatedAt');
    final keys = m.keys.toList()..sort();
    return sha1
        .convert(utf8.encode(jsonEncode([
          for (final k in keys) [k, m[k] is double ? (m[k] as double).toStringAsFixed(2) : m[k]],
        ])))
        .toString();
  }

  Future<Map<String, String>> _loadPushed(SyncTableSpec t) async {
    final r = await _db.customSelect('SELECT value FROM sync_states WHERE key = ?',
        variables: [Variable<String>(_pushedKey(t))]).get();
    if (r.isEmpty) return {};
    return Map<String, String>.from(jsonDecode(r.first.read<String>('value')) as Map);
  }

  Future<void> _savePushed(SyncTableSpec t, Map<String, String> m) => m.isEmpty
      ? _db.customStatement('DELETE FROM sync_states WHERE key = ?', [_pushedKey(t)])
      : _db.customStatement(
          'INSERT OR REPLACE INTO sync_states (key, value) VALUES (?, ?)', [_pushedKey(t), jsonEncode(m)]);

  Future<void> _rememberPushed(SyncTableSpec t, List<Map<String, dynamic>> rows) async {
    final m = await _loadPushed(t);
    for (final r in rows) {
      m[r['id'] as String] = _fingerprint(t, r);
    }
    await _savePushed(t, m);
  }

  List<Map<String, dynamic>> _toJson(SyncTableSpec t, List<QueryRow> rows) => [
        for (final r in rows)
          {
            for (final e in (t.table.map(r.data) as DataClass).toJson(serializer: _ser).entries)
              if (e.key != 'dirty') _snake(e.key): e.value,
          },
      ];

  /// 只把「推送期间没再被改动」的行标记为已同步，期间的新改动留到下一轮。
  /// 本机的修改时间只精确到秒，同一秒内的改动靠它看不出来，所以逐个字段比对。
  Future<void> _markClean(SyncTableSpec t, List<QueryRow> rows) async {
    await _db.transaction(() async {
      for (final r in rows) {
        final cols = r.data.keys.toList();
        await _db.customUpdate(
          'UPDATE ${t.name} SET dirty = 0 WHERE ${cols.map((c) => '$c IS ?').join(' AND ')}',
          variables: [for (final c in cols) Variable<Object>(r.data[c])],
          updates: {t.table},
          updateKind: UpdateKind.update,
        );
      }
    });
  }

  /// 拉取之后、推送之前：整理本机里会和云端唯一约束打架的重复数据，保留最新的一条。
  /// - 同时有多个「当前计划」（比如两台设备各设了一个）→ 只留最近设置的那个
  /// - 同一计划同一天有多条安排 / 同一天多条体重 / 重复的收藏与动作偏好 → 只留最新的
  /// 被整理掉的行只是取消「当前」或标记删除，并等待同步；训练记录不受影响。
  Future<void> _repairConflicts() async {
    const now = "CAST(strftime('%s','now') AS INTEGER)";
    final uid = _userId();
    SyncTableSpec spec(String name) => tables.firstWhere((t) => t.name == name);
    await _db.transaction(() async {
      await _db.customUpdate(
        'UPDATE plans SET is_active = 0, updated_at = $now, dirty = 1 '
        'WHERE user_id = ? AND is_active = 1 AND deleted_at IS NULL AND id NOT IN ('
        'SELECT id FROM plans WHERE user_id = ? AND is_active = 1 AND deleted_at IS NULL '
        'ORDER BY updated_at DESC, id DESC LIMIT 1)',
        variables: [Variable<String>(uid), Variable<String>(uid)],
        updates: {spec('plans').table},
        updateKind: UpdateKind.update,
      );
      const keys = {
        'plan_days': ['plan_id', 'day_index'],
        'body_metrics': ['date'],
        'favorite_programs': ['program_id'],
        'exercise_prefs': ['exercise_id'],
      };
      for (final e in keys.entries) {
        final same = e.value.map((c) => 'o.$c = ${e.key}.$c').join(' AND ');
        await _db.customUpdate(
          'UPDATE ${e.key} SET deleted_at = $now, updated_at = $now, dirty = 1 '
          'WHERE user_id = ? AND deleted_at IS NULL AND EXISTS ('
          'SELECT 1 FROM ${e.key} o WHERE o.user_id = ${e.key}.user_id AND o.deleted_at IS NULL AND $same '
          'AND (o.updated_at > ${e.key}.updated_at OR (o.updated_at = ${e.key}.updated_at AND o.id > ${e.key}.id)))',
          variables: [Variable<String>(uid)],
          updates: {spec(e.key).table},
          updateKind: UpdateKind.update,
        );
      }
    });
  }

  // ------------------------------------------------------------------ 拉取

  Future<int> _pull(SyncTableSpec t) async {
    final key = _cursorKey(t);
    final saved = await _db.customSelect('SELECT value FROM sync_states WHERE key = ?', variables: [Variable<String>(key)]).get();
    var cursor = SyncCursor.decode(saved.isEmpty ? null : saved.first.read<String>('value'));
    var total = 0;
    while (true) {
      final rows = await _remote
          .fetchAfter(t.name, userId: _userId(), cursor: cursor, limit: pageSize)
          .timeout(requestTimeout);
      if (rows.isEmpty) return total;
      await _db.transaction(() async {
        final mine = await _loadPushed(t);
        final known = mine.length;
        for (final remote in rows) {
          final pushed = mine.remove(remote['id']);
          await _apply(t, remote, echo: pushed != null && pushed == _fingerprint(t, remote));
        }
        if (mine.length != known) await _savePushed(t, mine);
      });
      final last = rows.last;
      cursor = SyncCursor(last['updated_at'] as String, last['id'] as String);
      await _db.customStatement(
        'INSERT OR REPLACE INTO sync_states (key, value) VALUES (?, ?)',
        [key, cursor.encode()],
      );
      total += rows.length;
      if (rows.length < pageSize) return total;
    }
  }

  /// [echo] 为 true 表示这一行就是本机自己推上去的那一版，不是别处的改动。
  Future<void> _apply(SyncTableSpec t, Map<String, dynamic> remote, {required bool echo}) async {
    final id = remote['id'] as String;
    final remoteUpdated = DateTime.parse(remote['updated_at'] as String);
    final local = await _db
        .customSelect('SELECT updated_at, dirty FROM ${t.name} WHERE id = ?',
            variables: [Variable<String>(id)], readsFrom: {t.table})
        .getSingleOrNull();
    if (local != null && local.read<int>('dirty') == 1) {
      // 推上去之后本机又改过：云端这一版是旧的自己，不能拿它盖掉新改动
      if (echo) return;
      final localUpdated = DateTime.fromMillisecondsSinceEpoch(local.read<int>('updated_at') * 1000, isUtc: true);
      // 本地有未推送的改动，且不比云端旧 → 保留本地，等下一轮推上去
      if (!remoteUpdated.isAfter(localUpdated)) return;
    }
    final json = <String, dynamic>{
      for (final e in remote.entries) _camel(e.key): e.value,
      'dirty': false,
    };
    final data = t.fromJson(json, serializer: _ser);
    final foreign = !echo && !await _sameAsLocal(t, remote);
    await _db.into(t.table).insertOnConflictUpdate(data as Insertable<DataClass>);
    // 正在进行的训练被另一台设备改了 → 现在是那台设备在练，本机不再替它自动暂停
    if (foreign) await WorkoutOwner.releaseIfTouched(_db, _userId(), table: t.name, row: remote);
  }

  /// 云端这一行和本机现有的内容是否一样（重新完整拉取时会遇到，不算别处的改动）。
  Future<bool> _sameAsLocal(SyncTableSpec t, Map<String, dynamic> remote) async {
    final local = await _db
        .customSelect('SELECT * FROM ${t.name} WHERE id = ?',
            variables: [Variable<String>(remote['id'] as String)], readsFrom: {t.table})
        .getSingleOrNull();
    return local != null && _fingerprint(t, _toJson(t, [local]).single) == _fingerprint(t, remote);
  }

  // ------------------------------------------------------------------ 退出登录

  /// 退出登录前先把当前账号的改动推到云端。返回 true 表示已全部同步（可以放心清掉本机副本）。
  Future<bool> flushBeforeSignOut({Duration timeout = const Duration(seconds: 12)}) async {
    try {
      await syncNow().timeout(timeout);
    } catch (_) {
      // 没网等原因：下面按「还有没有待推送改动」判断
    }
    return !await hasDirty();
  }

  /// 清掉当前账号在本机的全部数据与同步记录（云端不受影响，再次登录会重新拉回来）。
  /// 只动当前账号的行：别的账号留在本机、还没推上去的改动不会被误删。
  Future<void> clearLocalData() async {
    final uid = _userId();
    await _db.transaction(() async {
      for (final t in tables) {
        await _db.customUpdate('DELETE FROM ${t.name} WHERE user_id = ?',
            variables: [Variable<String>(uid)], updates: {t.table}, updateKind: UpdateKind.delete);
      }
      await _db.customStatement(
        'DELETE FROM sync_states WHERE key IN (?, ?) OR key LIKE ? OR key LIKE ? OR key LIKE ?',
        [_lastSyncKey, WorkoutOwner.keyFor(uid), 'cursor:$uid:%', 'pushed:$uid:%', 'today_override:$uid:%'],
      );
    });
  }

  // ------------------------------------------------------------------ 备份

  static const backupFormat = 'my-fitness-backup';
  static const backupVersion = 1;

  /// 导出全部（未删除的）数据。字段名与云端一致，文件可以直接读懂。
  Future<Map<String, dynamic>> exportAll() async {
    final out = <String, List<Map<String, dynamic>>>{};
    for (final t in tables) {
      final rows = await _db
          .customSelect('SELECT * FROM ${t.name} WHERE deleted_at IS NULL AND user_id = ? ORDER BY created_at, id',
              variables: [Variable<String>(_userId())], readsFrom: {t.table})
          .get();
      out[t.name] = [
        for (final r in rows)
          {
            for (final e in (t.table.map(r.data) as DataClass).toJson(serializer: _ser).entries)
              if (e.key != 'dirty') _snake(e.key): e.value,
          },
      ];
    }
    return {
      'format': backupFormat,
      'version': backupVersion,
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'tables': out,
    };
  }

  /// 每张表里指向「自己的其他数据」的字段 → 被指向的表。
  static const _references = <String, Map<String, String>>{
    'template_exercises': {'template_id': 'templates'},
    'plan_days': {'plan_id': 'plans', 'template_id': 'templates'},
    'workouts': {'source_template_id': 'templates', 'plan_id': 'plans'},
    'workout_exercises': {'workout_id': 'workouts'},
    'workout_sets': {'workout_exercise_id': 'workout_exercises'},
  };

  /// 缺了就没有意义、整行跳过的引用；其余引用找不到时留空。
  static const _requiredReferences = {
    'template_exercises.template_id',
    'plan_days.plan_id',
    'workout_exercises.workout_id',
    'workout_sets.workout_exercise_id',
  };

  /// 备份来自另一个账号时：那些 id 在云端属于原来的账号，直接用会被云端拒绝。
  /// 这里给每一行换成本账号专用的新 id（同一份备份重复导入得到的 id 相同，不会重复），并改好互相引用。
  Map<String, List<Map<String, dynamic>>> _adoptForeignRows(Map<String, List<Map<String, dynamic>>> data, String uid) {
    const uuid = Uuid();
    bool foreign(Map<String, dynamic> r) => r['user_id'] is String && r['user_id'] != uid;
    final ids = {
      for (final e in data.entries)
        e.key: {
          for (final r in e.value)
            r['id'] as String: foreign(r) ? uuid.v5(Namespace.url.value, 'my-fitness:$uid:${r['id']}') : r['id'] as String,
        },
    };
    final out = <String, List<Map<String, dynamic>>>{};
    for (final e in data.entries) {
      final refs = _references[e.key] ?? const {};
      final rows = out[e.key] = [];
      nextRow:
      for (final r in e.value) {
        if (!foreign(r)) {
          rows.add(r);
          continue;
        }
        final copy = {...r, 'id': ids[e.key]![r['id']]};
        for (final ref in refs.entries) {
          final target = ids[ref.value]?[r[ref.key]];
          if (target == null && _requiredReferences.contains('${e.key}.${ref.key}')) continue nextRow;
          copy[ref.key] = target;
        }
        rows.add(copy);
      }
    }
    return out;
  }

  /// 导入备份：同 id 的行被备份里的内容覆盖，全部标记为待同步。返回导入的行数。
  /// 别的账号导出的备份也能导入，会变成当前账号自己的一份。
  Future<int> importAll(Map<String, dynamic> backup) async {
    if (backup['format'] != backupFormat) {
      throw const FormatException('这不是「我的健身」的备份文件');
    }
    final v = backup['version'];
    if (v is! int || v > backupVersion) {
      throw const FormatException('备份文件来自更新的版本，请先升级 App');
    }
    final data = backup['tables'];
    if (data is! Map) throw const FormatException('备份文件已损坏');
    final uid = _userId();
    final rowsByTable = _adoptForeignRows({
      for (final t in tables)
        if (data[t.name] case final List rows) t.name: [for (final r in rows) r as Map<String, dynamic>],
    }, uid);
    var count = 0;
    await _db.transaction(() async {
      for (final t in tables) {
        for (final raw in rowsByTable[t.name] ?? const <Map<String, dynamic>>[]) {
          final json = <String, dynamic>{
            for (final e in raw.entries) _camel(e.key): e.value,
            'userId': uid,
            'dirty': true,
          };
          await _db.into(t.table).insertOnConflictUpdate(t.fromJson(json, serializer: _ser) as Insertable<DataClass>);
          count++;
        }
      }
    });
    return count;
  }
}
