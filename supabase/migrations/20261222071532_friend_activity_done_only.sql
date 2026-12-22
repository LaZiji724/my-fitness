-- 好友看我的训练时，只列出至少完成了一组的动作。
-- 3.4.2 起没做完的动作会留在训练里（方便「继续」），不该出现在好友看到的记录里。
-- 与 20261110000000_friends_chat.sql 里的版本相比，只多了 exercises 子查询末尾的 exists 条件。
-- 2026-12-22 经用户同意，已在线上执行过（版本号与线上记录一致，不会重复执行）。
create or replace function public.get_friend_activity(p_friend uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  me       uuid := auth.uid();
  s        public.privacy_settings;
  v_from   date;
  v_today  date := (now() at time zone 'Asia/Shanghai')::date;
  v_workouts jsonb := null;
  v_weights  jsonb := null;
begin
  if me is null then raise exception 'not_signed_in'; end if;
  if not private.are_friends(me, p_friend) then raise exception 'not_friends'; end if;

  select * into s from public.privacy_settings where user_id = p_friend;
  if not found then
    s.history_days := 30;
    s.show_workouts := true;
    s.show_duration := true;
    s.show_exercises := true;
    s.show_volume := true;
    s.show_body_weight := false;
  end if;
  v_from := case when s.history_days = 0 then date '1970-01-01' else v_today - (s.history_days - 1) end;

  if s.show_workouts then
    select coalesce(jsonb_agg(x.j order by x.started_at desc), '[]'::jsonb) into v_workouts
    from (
      select w.started_at,
        jsonb_strip_nulls(jsonb_build_object(
          'id', w.id,
          'name', w.name,
          'local_date', w.local_date,
          'started_at', w.started_at,
          'duration_min', case when s.show_duration
            then greatest(0, round(extract(epoch from (w.ended_at - w.started_at)) / 60))::integer end,
          'set_count', case when s.show_volume then (
            select count(*) from public.workout_exercises we
            join public.workout_sets ws on ws.workout_exercise_id = we.id
            where we.workout_id = w.id and we.deleted_at is null
              and ws.deleted_at is null and ws.completed and ws.kind <> 'warmup') end,
          'volume_kg', case when s.show_volume then (
            select coalesce(sum(coalesce(ws.weight_kg, 0) * coalesce(ws.reps, 0)), 0) from public.workout_exercises we
            join public.workout_sets ws on ws.workout_exercise_id = we.id
            where we.workout_id = w.id and we.deleted_at is null
              and ws.deleted_at is null and ws.completed and ws.kind <> 'warmup') end,
          'exercises', case when s.show_exercises then (
            select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
              'name', e.name_zh,
              'body_part', e.body_part,
              'tracking_type', e.tracking_type,
              'sets', case when s.show_volume then (
                select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
                  'kind', ws.kind,
                  'weight_kg', ws.weight_kg,
                  'reps', ws.reps,
                  'duration_sec', ws.duration_sec,
                  'distance_m', ws.distance_m
                )) order by ws.set_index), '[]'::jsonb)
                from public.workout_sets ws
                where ws.workout_exercise_id = we.id and ws.deleted_at is null and ws.completed) end
            )) order by we.position), '[]'::jsonb)
            from public.workout_exercises we
            join public.exercises e on e.id = we.exercise_id
            where we.workout_id = w.id and we.deleted_at is null
              and exists (select 1 from public.workout_sets done
                where done.workout_exercise_id = we.id and done.deleted_at is null and done.completed)) end
        )) as j
      from public.workouts w
      where w.user_id = p_friend and w.deleted_at is null and w.ended_at is not null
        and w.local_date >= v_from
      order by w.started_at desc
      limit 60
    ) x;
  end if;

  if s.show_body_weight then
    select coalesce(jsonb_agg(jsonb_build_object('date', b.date, 'weight_kg', b.weight_kg) order by b.date desc), '[]'::jsonb)
    into v_weights
    from (
      select bm.date, bm.weight_kg from public.body_metrics bm
      where bm.user_id = p_friend and bm.deleted_at is null and bm.weight_kg is not null
        and bm.date >= v_from
      order by bm.date desc
      limit 30
    ) b;
  end if;

  return jsonb_build_object(
    'history_days', s.history_days,
    'show_workouts', s.show_workouts,
    'show_duration', s.show_duration,
    'show_exercises', s.show_exercises,
    'show_volume', s.show_volume,
    'show_body_weight', s.show_body_weight,
    'workouts', v_workouts,
    'body_weight', v_weights
  );
end;
$$;
