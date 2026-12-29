-- Game modes: the shared server side of Curfew and Hot Zone. Sardines is unchanged.
--
-- games.mode says which game it is. A new mode plugs in with five private functions
-- ({m} is curfew or hot_zone), created here as simple stand-ins and replaced by the
-- mode's own migration with the same signatures:
--   {m}_start(gid, n)            assign roles, create state (inside start_game)
--   {m}_tick(gid, el)            move the game along; el = seconds of play, 0..duration
--   {m}_end_reason(gid)          the result line when time runs out
--   {m}_state(gid, uid, playing) what this person may see right now
--   {m}_results(gid, uid)        the results once it's over
-- Clients only ever call mode_state and mode_results.
--
-- Every mode timer is stored as seconds of play (see mode_elapsed), never as a timestamp,
-- so pausing needs no bookkeeping.

alter table public.games
  add column mode text not null default 'sardines' check (mode in ('sardines','curfew','hot_zone'));

-- When each new-mode game last ticked. Not a column on games: every update to games is sent
-- to every phone by realtime, and this changes once a second.
create table public.mode_ticks (
  game_id uuid primary key references public.games(id) on delete cascade,
  ticked_at timestamptz not null
);
alter table public.mode_ticks enable row level security;
revoke all on public.mode_ticks from public, anon, authenticated;

-- ---------- settings ----------
create function public.mode_default_config(p_mode text) returns jsonb
language plpgsql immutable set search_path = '' as $$
begin
  case p_mode
    when 'sardines' then return public.default_config();
    when 'curfew' then return jsonb_build_object(
      'hunters',2,'method','random','headStart',true,'headStartMin',2,'durationMin',20,
      'lightEndPct',59,'hintEveryMin',2,'lanternSpots',2,'minPlayers',4,'capacity',50,'accuracyMax',20);
    when 'hot_zone' then return jsonb_build_object(
      'headStart',false,'headStartMin',3,'durationMin',20,'zones',5,'zoneRadiusM',20,'takeS',20,'multiplier',3,
      'minPlayers',4,'capacity',50,'accuracyMax',20);
    else raise exception 'Game Nite doesn''t have that game' using errcode = '22023';
  end case;
end $$;

-- The mode's settings with p_config laid over the defaults. Keys from another mode are
-- dropped, values of the wrong type fall back to the default and numbers are kept in range.
-- Sardines settings are stored as sent, exactly as before.
create function public.mode_config(p_mode text, p_config jsonb) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare
  defaults jsonb := public.mode_default_config(p_mode);
  cfg jsonb := coalesce(p_config, '{}'::jsonb);
  res jsonb;
  k text;
  v jsonb;
  range int[];
begin
  if p_mode = 'sardines' then return defaults || cfg; end if;
  res := defaults;
  for k in select jsonb_object_keys(defaults) loop
    v := cfg->k;
    if v is null or jsonb_typeof(v) <> jsonb_typeof(defaults->k) then continue; end if;
    if jsonb_typeof(v) = 'number' then
      range := case k when 'hunters' then array[1,8] when 'headStartMin' then array[1,15]
                      when 'durationMin' then array[1,180] when 'lightEndPct' then array[10,100]
                      when 'hintEveryMin' then array[1,30] when 'lanternSpots' then array[1,10]
                      when 'zones' then array[3,7] when 'zoneRadiusM' then array[10,100]
                      when 'takeS' then array[5,120] when 'multiplier' then array[2,10]
                      when 'minPlayers' then array[2,200] when 'capacity' then array[2,200]
                      else array[5,100] end;
      v := to_jsonb(least(greatest(round((v #>> '{}')::numeric), range[1]), range[2])::int);
    elsif k = 'method' and v #>> '{}' not in ('random','manual','volunteer') then
      continue;
    end if;
    res := jsonb_set(res, array[k], v);
  end loop;
  return res;
end $$;

-- ---------- time ----------
-- Seconds of play so far, measured back from ends_at. Pausing pushes ends_at later, so
-- pauses never count. Negative during the countdown and head start; stops when the game does.
create function public.mode_elapsed(g public.games) returns double precision
language sql stable set search_path = '' as $$
  select least(d, d - extract(epoch from g.ends_at - coalesce(g.paused_at, g.ended_at, now())))::double precision
    from (select (g.config->>'durationMin')::int * 60 as d) x
$$;

-- ---------- helpers for the mode migrations ----------
-- Brings the game up to date, locks it and returns it, or says plainly why the caller can't
-- act right now. Use it at the top of every client function that changes a live game.
create function public.require_live_mode(gid uuid, p_mode text, must_play boolean default true) returns public.games
language plpgsql security definer set search_path = '' as $$
declare g public.games;
begin
  if must_play and not public.is_game_member(gid) then
    raise exception 'You''re not in this game' using errcode = '42501';
  end if;
  perform public.tick_game(gid);
  select * into g from public.games where id = gid for update;
  if g.id is null then raise exception 'Game not found' using errcode = 'P0002'; end if;
  if g.mode <> p_mode then raise exception 'That isn''t part of this game' using errcode = 'P0001'; end if;
  if g.status in ('FINISHED','TERMINATED') then raise exception 'This game is over' using errcode = 'P0001'; end if;
  if g.status = 'PAUSED' then raise exception 'The game is paused' using errcode = 'P0001'; end if;
  if g.status <> 'ACTIVE' or public.mode_elapsed(g) < 0 then
    raise exception 'The game hasn''t started yet' using errcode = 'P0001';
  end if;
  return g;
end $$;

-- Joined players' positions that are good enough to decide something with.
create function public.mode_fresh_positions(gid uuid, max_age_s int default 60)
returns table(user_id uuid, role public.player_role, lat double precision, lng double precision,
              accuracy_m double precision, recorded_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select pp.user_id, r.role, pp.lat, pp.lng, pp.accuracy_m, pp.recorded_at
    from public.player_positions pp
    join public.game_players p on p.game_id = pp.game_id and p.user_id = pp.user_id and p.status = 'joined'
    join public.game_roles r on r.game_id = pp.game_id and r.user_id = pp.user_id
   where pp.game_id = gid and pp.accuracy_m <= 35
     and pp.recorded_at > now() - make_interval(secs => max_age_s)
$$;

-- The Hot Zone team with fewer joined players, not counting one person. Random on a tie.
create function public.smaller_team(gid uuid, except_uid uuid default null) returns public.player_role
language sql volatile security definer set search_path = '' as $$
  select t.team
    from (values ('blue'::public.player_role), ('gold'::public.player_role)) t(team)
    left join (public.game_roles r join public.game_players p
                 on p.game_id = r.game_id and p.user_id = r.user_id and p.status = 'joined')
      on r.game_id = gid and r.role = t.team and r.user_id is distinct from except_uid
   group by t.team
   order by count(r.user_id), random()
   limit 1
$$;

-- ---------- stand-in hooks, replaced by migrations 17 and 18 ----------
create function public.curfew_start(gid uuid, n int) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.game_roles r set role = 'runner' from public.game_players p
   where r.game_id = gid and p.game_id = gid and p.user_id = r.user_id and p.status = 'joined';
  update public.game_roles set role = 'hunter' where (game_id, user_id) in (
    select game_id, user_id from public.game_players where game_id = gid and status = 'joined'
     order by random()
     limit least((select (config->>'hunters')::int from public.games where id = gid), n - 1));
end $$;
create function public.curfew_tick(gid uuid, el double precision) returns void
language plpgsql security definer set search_path = '' as $$ begin return; end $$;
create function public.curfew_end_reason(gid uuid) returns text
language sql stable security definer set search_path = '' as $$ select 'Time expired'::text $$;
create function public.curfew_state(gid uuid, uid uuid, playing boolean) returns jsonb
language sql stable security definer set search_path = '' as $$ select '{}'::jsonb $$;
create function public.curfew_results(gid uuid, uid uuid) returns jsonb
language sql stable security definer set search_path = '' as $$ select '{}'::jsonb $$;

create function public.hot_zone_start(gid uuid, n int) returns void
language plpgsql security definer set search_path = '' as $$
declare u uuid;
begin
  for u in select r.user_id from public.game_roles r join public.game_players p
               on p.game_id = r.game_id and p.user_id = r.user_id and p.status = 'joined'
            where r.game_id = gid and r.role not in ('blue','gold') order by random() loop
    update public.game_roles set role = public.smaller_team(gid, u) where game_id = gid and user_id = u;
  end loop;
end $$;
create function public.hot_zone_tick(gid uuid, el double precision) returns void
language plpgsql security definer set search_path = '' as $$ begin return; end $$;
create function public.hot_zone_end_reason(gid uuid) returns text
language sql stable security definer set search_path = '' as $$ select 'Time expired'::text $$;
create function public.hot_zone_state(gid uuid, uid uuid, playing boolean) returns jsonb
language sql stable security definer set search_path = '' as $$ select '{}'::jsonb $$;
create function public.hot_zone_results(gid uuid, uid uuid) returns jsonb
language sql stable security definer set search_path = '' as $$ select '{}'::jsonb $$;

-- Runs the mode's tick. A fault in one mode must not stop phones from reporting locations,
-- keep a game from ending or hold up the timer that serves every other game, so it's logged
-- instead of raised. (The local test runner fails on this warning.)
create function public.run_mode_tick(gid uuid, p_mode text, el double precision) returns void
language plpgsql security definer set search_path = '' as $$
begin
  case p_mode
    when 'curfew' then perform public.curfew_tick(gid, el);
    when 'hot_zone' then perform public.hot_zone_tick(gid, el);
  end case;
exception when others then
  raise warning 'mode_tick_failed % % at %: % (%)', p_mode, gid, el, sqlerrm, sqlstate;
end $$;

-- ---------- timeline ----------
-- Moves the game along its timeline. Safe to call any time, by anyone in the game.
create or replace function public.tick_game(gid uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  g public.games;
  dur int;
begin
  -- New modes are ticked by every phone every few seconds. Most calls have nothing to do,
  -- so they skip the row lock.
  if exists(select 1 from public.games gm join public.mode_ticks t on t.game_id = gm.id
             where gm.id = gid and gm.mode <> 'sardines' and gm.status = 'ACTIVE'
               and now() < gm.ends_at and t.ticked_at > now() - interval '1 second') then
    return;
  end if;
  select * into g from public.games where id = gid for update;
  if g.id is null then return; end if;

  if g.status = 'PREPARING' and now() >= g.started_at + interval '10 seconds' then
    update public.games set status = 'ACTIVE' where id = gid;
    g.status := 'ACTIVE';
  end if;

  if g.mode <> 'sardines' then
    if g.status <> 'ACTIVE' then return; end if;
    dur := (g.config->>'durationMin')::int * 60;
    if now() >= g.ends_at then
      -- One last tick at the final second, then the result. The tick may have ended it already.
      perform public.run_mode_tick(gid, g.mode, dur);
      if exists(select 1 from public.games where id = gid and status = 'ACTIVE') then
        perform public.finish_game(gid, coalesce(
          case g.mode when 'curfew' then public.curfew_end_reason(gid)
                      when 'hot_zone' then public.hot_zone_end_reason(gid) end, 'Time expired'));
      end if;
    elsif public.mode_elapsed(g) >= 0 then
      insert into public.mode_ticks(game_id, ticked_at) values (gid, now())
        on conflict (game_id) do update set ticked_at = excluded.ticked_at;
      perform public.run_mode_tick(gid, g.mode, public.mode_elapsed(g));
    end if;
    return;
  end if;

  if g.status = 'ACTIVE' then
    -- Freeze the original hiding spot when seeking begins (for distRef = origin).
    if g.origin_lat is null and now() >= g.seek_starts_at then
      update public.games set (origin_lat, origin_lng) = (
        select pp.lat, pp.lng from public.player_positions pp
          join public.game_roles r using (game_id, user_id)
         where pp.game_id = gid and r.role = 'hider'
         order by pp.recorded_at desc limit 1)
       where id = gid;
    end if;
    if now() >= g.ends_at then
      perform public.finish_game(gid, 'Time expired');
    end if;
    -- A find nobody in the hiding group confirmed within 60 s goes to the organizer.
    update public.finds set status = 'review', reason = 'No hider confirmed within 60 seconds'
     where game_id = gid and status = 'confirming' and created_at < now() - interval '60 seconds';
  end if;
end $$;

create or replace function public.start_game(gid uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  g public.games;
  n int;
  want int;
  method text;
  seek_at timestamptz;
begin
  g := public.require_organizer(gid);
  if g.status <> 'LOBBY' then raise exception 'Open the lobby first' using errcode = 'P0001'; end if;
  select count(*) into n from public.game_players where game_id = gid and status = 'joined';
  if n < (g.config->>'minPlayers')::int then
    raise exception 'Need at least % players (have %)', g.config->>'minPlayers', n using errcode = 'P0001';
  end if;
  if g.mode <> 'sardines' and g.start_lat is null then
    raise exception 'Set the start point first' using errcode = 'P0001';
  end if;

  update public.game_roles r set role = 'pending'
    from public.game_players p
   where p.game_id = gid and p.status <> 'joined' and r.game_id = p.game_id and r.user_id = p.user_id;
  if g.mode = 'curfew' then
    perform public.curfew_start(gid, n);
  elsif g.mode = 'hot_zone' then
    perform public.hot_zone_start(gid, n);
  else
    want := least((g.config->>'hiders')::int, n - 1);
    method := g.config->>'method';
    update public.game_roles r set role = 'seeker'
      from public.game_players p
     where p.game_id = gid and p.status = 'joined' and r.game_id = p.game_id and r.user_id = p.user_id
       and (method <> 'manual' or r.role <> 'hider');
    if method = 'volunteer' then
      update public.game_roles set role = 'hider' where (game_id, user_id) in (
        select p.game_id, p.user_id from public.game_players p
         where p.game_id = gid and p.status = 'joined' and p.volunteer
         order by random() limit want);
    end if;
    update public.game_roles set role = 'hider' where (game_id, user_id) in (
      select r.game_id, r.user_id
        from public.game_roles r join public.game_players p using (game_id, user_id)
       where r.game_id = gid and p.status = 'joined' and r.role = 'seeker'
       order by random()
       limit greatest(0, want - (select count(*)
                                   from public.game_roles r2 join public.game_players p2 using (game_id, user_id)
                                  where r2.game_id = gid and p2.status = 'joined' and r2.role = 'hider')));
  end if;

  -- 10 s countdown, then the head start (if any), then seeking for durationMin.
  seek_at := now() + interval '10 seconds'
           + case when (g.config->>'headStart')::boolean
                  then make_interval(mins => coalesce((g.config->>'headStartMin')::int, 0)) else interval '0' end;
  update public.games
     set status = 'PREPARING', started_at = now(), config_locked_at = now(),
         seek_starts_at = seek_at, ends_at = seek_at + make_interval(mins => (g.config->>'durationMin')::int)
   where id = gid;
  perform public.log_action(gid, 'start_game', jsonb_build_object('players', n, 'config_version', g.config_version));
end $$;

create or replace function public.terminate_game(gid uuid, reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare g public.games;
begin
  g := public.require_organizer(gid);
  if g.status in ('FINISHED','TERMINATED') then return; end if;
  if coalesce(trim(reason),'') = '' then raise exception 'A reason is required' using errcode = 'P0001'; end if;
  if g.mode <> 'sardines' and g.status = 'ACTIVE' and public.mode_elapsed(g) >= 0 then
    -- Count the seconds since the last tick. That can be what ends the game.
    delete from public.mode_ticks where game_id = gid;
    perform public.tick_game(gid);
    if exists(select 1 from public.games where id = gid and status in ('FINISHED','TERMINATED')) then return; end if;
  end if;
  update public.games set status = 'TERMINATED', ended_at = now(), end_reason = reason, paused_at = null,
         -- Stopped while paused: the pause still doesn't count as play (see mode_elapsed).
         ends_at = case when mode <> 'sardines' and paused_at is not null then ends_at + (now() - paused_at) else ends_at end
   where id = gid;
  delete from public.location_samples s using public.profiles p
   where s.game_id = gid and p.id = s.user_id and not p.replay_consent;
  perform public.log_action(gid, 'terminate_game', jsonb_build_object('reason', reason));
end $$;

-- ---------- joining ----------
-- app_modes: the games this version of the app can play. Older versions don't send it.
-- The one-argument version has to go, or a call with only a code would match both.
drop function public.join_game(text);

create function public.join_game(code text, app_modes text[] default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := (select auth.uid());
  p public.profiles;
  g public.games;
  n int;
  new_role public.player_role := 'pending';
begin
  if uid is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  select * into p from public.profiles where id = uid;
  if not (p.age_ok or p.is_adult) or p.rules_ack_at is null or p.display_name is null then
    raise exception 'Finish your profile before joining' using errcode = 'P0001';
  end if;
  select * into g from public.games where join_code = upper(trim(code)) for update;
  if g.id is null then raise exception 'No game uses that code' using errcode = 'P0002'; end if;
  if g.mode <> 'sardines' and not (g.mode = any(coalesce(app_modes, '{}'))) then
    raise exception 'Update Game Nite to play this one' using errcode = 'P0001';
  end if;
  if g.status not in ('DRAFT','LOBBY') then
    raise exception 'This game has already started' using errcode = 'P0001';
  end if;
  if exists(select 1 from public.game_players where game_id = g.id and user_id = uid and status = 'removed') then
    raise exception 'The organizer removed you from this game' using errcode = 'P0001';
  end if;
  select count(*) into n from public.game_players where game_id = g.id and status = 'joined' and user_id <> uid;
  if n >= (g.config->>'capacity')::int then
    raise exception 'This game is full' using errcode = 'P0001';
  end if;
  if g.mode = 'hot_zone' then
    -- Tapping Join twice keeps your team; leaving and coming back evens the teams out.
    select r.role into new_role from public.game_roles r join public.game_players gp using (game_id, user_id)
     where r.game_id = g.id and r.user_id = uid and gp.status = 'joined' and r.role in ('blue','gold');
    new_role := coalesce(new_role, public.smaller_team(g.id, uid));
  end if;
  insert into public.game_players(game_id, user_id) values (g.id, uid)
    on conflict (game_id, user_id) do update set status = 'joined', ready = false, joined_at = now();
  insert into public.game_roles(game_id, user_id, role) values (g.id, uid, new_role)
    on conflict (game_id, user_id) do update set role = excluded.role;
  return g.id;
end $$;

-- ---------- creating and changing a game ----------
drop function public.create_game(text, text, timestamptz, text, jsonb);

-- p_starts_at has a default because the app leaves it out for an instant game. Without one the
-- API couldn't find the function, so creating one failed.
create function public.create_game(p_title text, p_kind text, p_starts_at timestamptz default null,
                                   p_location text default '', p_config jsonb default '{}'::jsonb,
                                   p_mode text default 'sardines') returns uuid
language plpgsql security definer set search_path = '' as $$
declare gid uuid;
begin
  if not public.is_organizer() then raise exception 'Organizers only' using errcode = '42501'; end if;
  insert into public.games(title, kind, starts_at, location_name, join_code, config, organizer_id, mode)
  values (p_title, coalesce(p_kind,'scheduled'), p_starts_at, coalesce(p_location,''),
          public.new_join_code(), public.mode_config(coalesce(p_mode,'sardines'), p_config), (select auth.uid()),
          coalesce(p_mode,'sardines'))
  returning id into gid;
  perform public.log_action(gid, 'create_game', jsonb_build_object('title', p_title, 'mode', coalesce(p_mode,'sardines')));
  return gid;
end $$;

create or replace function public.update_game_config(gid uuid, p_config jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare g public.games;
begin
  g := public.require_organizer(gid);
  if g.config_locked_at is not null then
    raise exception 'Rules are locked once the game starts' using errcode = 'P0001';
  end if;
  update public.games set config = case when mode = 'sardines' then config || p_config
                                     else public.mode_config(mode, config || p_config) end, config_version = config_version + 1 where id = gid;
  perform public.log_action(gid, 'update_config', p_config);
end $$;

-- Switches which game this is, before anyone has joined. Settings start over from the
-- new game's defaults plus p_config.
create function public.set_game_mode(gid uuid, p_mode text, p_config jsonb default '{}'::jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare g public.games;
begin
  g := public.require_organizer(gid);
  if g.status <> 'DRAFT' then
    raise exception 'You can only switch games before the lobby opens' using errcode = 'P0001';
  end if;
  if exists(select 1 from public.game_players where game_id = gid and status = 'joined') then
    raise exception 'People have already joined, so the game can''t be switched' using errcode = 'P0001';
  end if;
  if p_mode is null then raise exception 'Pick a game' using errcode = '22023'; end if;
  update public.games set mode = p_mode, config = public.mode_config(p_mode, p_config), config_version = config_version + 1
   where id = gid;
  perform public.log_action(gid, 'set_game_mode', jsonb_build_object('mode', p_mode));
end $$;

create or replace function public.set_player_role(gid uuid, uid uuid, p_role public.player_role) returns void
language plpgsql security definer set search_path = '' as $$
declare g public.games;
begin
  g := public.require_organizer(gid);
  if g.status not in ('DRAFT','LOBBY') then raise exception 'Roles are locked' using errcode = 'P0001'; end if;
  if p_role::text <> 'pending' and p_role::text <> all (case g.mode
       when 'curfew' then array['runner','hunter'] when 'hot_zone' then array['blue','gold']
       else array['seeker','hider'] end) then
    raise exception 'That role isn''t part of this game' using errcode = 'P0001';
  end if;
  update public.game_roles set role = p_role where game_id = gid and user_id = uid;
  perform public.log_action(gid, 'set_role', jsonb_build_object('user', uid, 'role', p_role));
end $$;

-- ---------- what the app reads ----------
create function public.mode_state(gid uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := (select auth.uid());
  g public.games;
  playing boolean;
  el double precision;
  phase text;
  common jsonb;
begin
  playing := public.is_game_member(gid);
  if not playing and not exists(select 1 from public.games where id = gid and organizer_id = uid) then
    raise exception 'You''re not in this game' using errcode = '42501';
  end if;
  perform public.tick_game(gid);
  select * into g from public.games where id = gid;
  if g.mode = 'sardines' or g.started_at is null then return null; end if;

  el := public.mode_elapsed(g);
  phase := case when g.status in ('FINISHED','TERMINATED') then 'over'
                when g.status = 'PAUSED' then 'paused'
                when now() < g.started_at + interval '10 seconds' then 'countdown'
                when el < 0 then 'head_start'
                else 'live' end;
  common := jsonb_build_object('mode', g.mode, 'phase', phase,
    'elapsed_s', round(el::numeric, 2), 'duration_s', (g.config->>'durationMin')::int * 60,
    'seek_starts_at', g.seek_starts_at, 'ends_at', g.ends_at, 'organizer_view', not playing);
  -- Paused or over: nobody's location, for anyone.
  if phase in ('paused','over') then return common; end if;
  return coalesce(case g.mode when 'curfew' then public.curfew_state(gid, uid, playing)
                              when 'hot_zone' then public.hot_zone_state(gid, uid, playing) end, '{}'::jsonb) || common;
end $$;

create function public.mode_results(gid uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  uid uuid := (select auth.uid());
  g public.games;
begin
  select * into g from public.games where id = gid;
  if g.id is null or not (public.is_game_member(gid) or g.organizer_id is not distinct from uid) then
    raise exception 'You''re not in this game' using errcode = '42501';
  end if;
  -- Stopped before it ever started: there's nothing to show.
  if g.mode = 'sardines' or g.status not in ('FINISHED','TERMINATED') or g.started_at is null then return null; end if;
  return coalesce(case g.mode when 'curfew' then public.curfew_results(gid, uid)
                              when 'hot_zone' then public.hot_zone_results(gid, uid) end, '{}'::jsonb)
      || jsonb_build_object('mode', g.mode, 'end_reason', g.end_reason, 'duration_s', (g.config->>'durationMin')::int * 60);
end $$;

create or replace function public.visible_positions(gid uuid)
returns table(user_id uuid, display_name text, lat double precision, lng double precision,
              accuracy_m double precision, recorded_at timestamptz, stale boolean, grp text, out_of_bounds boolean)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  uid uuid := (select auth.uid());
  g public.games;
  playing boolean;
  hiding boolean;
begin
  select * into g from public.games where id = gid;
  if g.mode <> 'sardines' then return; end if;                  -- new modes: people come from mode_state
  if g.id is null or g.status <> 'ACTIVE' then return; end if;   -- paused / over: nothing
  playing := public.is_game_member(gid);
  if not playing and g.organizer_id <> uid then return; end if;
  hiding := playing and public.in_hiding_group(gid, uid);

  return query
  select pp.user_id, pr.display_name, pp.lat, pp.lng, pp.accuracy_m, pp.recorded_at,
         pp.recorded_at < now() - interval '90 seconds',
         case when pp.user_id = uid then 'me'
              when public.in_hiding_group(gid, pp.user_id) then 'hiding' else 'seeker' end,
         pp.out_of_bounds
    from public.player_positions pp
    join public.game_players gp on gp.game_id = pp.game_id and gp.user_id = pp.user_id and gp.status = 'joined'
    join public.profiles pr on pr.id = pp.user_id
   where pp.game_id = gid
     and (
       pp.user_id = uid
       or (not playing)                                                     -- organizer watching, not playing
       or (hiding and public.in_hiding_group(gid, pp.user_id))              -- the hiding group sees itself
       or (hiding and not public.in_hiding_group(gid, pp.user_id) and (g.config->>'hidersSeeSeekers')::boolean)
       or (not hiding and not public.in_hiding_group(gid, pp.user_id) and (g.config->>'seekersSeeSeekers')::boolean)
     );
end $$;

-- ---------- notifications ----------
-- 'moment' ("Game moments") covers what happens during a new-mode game. The two urgent
-- kinds, light_warning and zone_vote, follow the same switch.

create or replace function public.wants_push(uid uuid, k text) returns boolean
language sql stable security definer set search_path = '' as $$
  select k in ('find_confirm','find_result','incident','incident_update','organizer_report')
      or coalesce((select (prefs->>(case when k in ('light_warning','zone_vote') then 'moment' else k end))::boolean from public.notification_prefs where user_id = uid), true)
$$;

create or replace function public.set_notification_pref(k text, enabled boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if k not in ('lobby','reminder','released','ping','five_min','game_over','moment') then
    raise exception 'That notification can''t be turned off' using errcode = '22023';
  end if;
  insert into public.notification_prefs(user_id, prefs) values ((select auth.uid()), jsonb_build_object(k, enabled))
  on conflict (user_id) do update set prefs = public.notification_prefs.prefs || jsonb_build_object(k, enabled), updated_at = now();
end $$;

create or replace function public.games_push() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.mode <> 'sardines' then
    if new.status = 'LOBBY' and old.status is distinct from 'LOBBY' and public.claim_game_push(new.id, 'lobby') then
      perform public.queue_push(new.id, 'lobby', array_remove(public.joined_players(new.id), new.organizer_id),
        '📍 The lobby is open', 'Head to the start point. ' || new.title || ' is about to begin.');
    end if;
    if new.status in ('FINISHED','TERMINATED') and old.status not in ('FINISHED','TERMINATED')
       and public.claim_game_push(new.id, 'game_over') then
      if new.status = 'FINISHED' then
        perform public.queue_push(new.id, 'game_over', public.joined_players(new.id),
          '🏁 Game over', coalesce(new.end_reason, 'Time''s up') || '. Tap to see the results.');
      else
        perform public.queue_push(new.id, 'game_over', array_remove(public.joined_players(new.id), new.organizer_id),
          '🏁 Game over', 'The organizer ended ' || new.title || '. Tap to see the results.');
      end if;
    end if;
    return new;
  end if;

  if new.status = 'LOBBY' and old.status is distinct from 'LOBBY' and public.claim_game_push(new.id, 'lobby') then
    perform public.queue_push(new.id, 'lobby', array_remove(public.joined_players(new.id), new.organizer_id),
      '🐟 The lobby is open',
      'Grab your crew and head to the start point. ' || new.title || ' is about to squeeze.');
  end if;
  if new.status in ('FINISHED','TERMINATED') and old.status not in ('FINISHED','TERMINATED')
     and public.claim_game_push(new.id, 'game_over') then
    if new.status = 'FINISHED' then
      perform public.queue_push(new.id, 'game_over', public.joined_players(new.id),
        '🏁 Time''s up!', 'Tap to see where they were hiding.');
    else
      perform public.queue_push(new.id, 'game_over', array_remove(public.joined_players(new.id), new.organizer_id),
        '🏁 Game over', 'The organizer ended ' || new.title || '. Tap to see where everyone was.');
    end if;
  end if;
  return new;
end $$;

-- Released and 5 minutes left, worded for the new modes. Called by game_push_tick while live.
create function public.mode_timeline_push(g public.games) returns void
language plpgsql security definer set search_path = '' as $$
declare
  mins int := greatest(1, ceil(extract(epoch from g.ends_at - now()) / 60))::int;
  left_text text := case when mins = 1 then '1 minute' else mins || ' minutes' end;
begin
  if g.seek_starts_at <= now() and g.seek_starts_at > now() - interval '2 minutes'
     and public.claim_game_push(g.id, 'released') then
    if g.mode = 'curfew' then
      perform public.queue_push(g.id, 'released',
        (select coalesce(array_agg(p.user_id), '{}') from public.game_players p join public.game_roles r using (game_id, user_id)
          where p.game_id = g.id and p.status = 'joined' and r.role = 'runner'),
        '🔦 The hunters are out', 'Stay in the light and don''t get tagged. ' || left_text || ' to go.');
      perform public.queue_push(g.id, 'released',
        (select coalesce(array_agg(p.user_id), '{}') from public.game_players p join public.game_roles r using (game_id, user_id)
          where p.game_id = g.id and p.status = 'joined' and r.role = 'hunter'),
        '🔦 Go find them', 'Tag every runner in the next ' || left_text || '.');
    else
      perform public.queue_push(g.id, 'released', public.joined_players(g.id),
        '🚩 The zones are open', 'Take zones and hold them. ' || left_text || ' on the clock.');
    end if;
  end if;

  -- Skipped for games too short for it to mean anything, same as Sardines.
  if now() >= g.ends_at - interval '5 minutes' and now() < g.ends_at - interval '1 minute'
     and g.ends_at - g.seek_starts_at > interval '7 minutes'
     and public.claim_game_push(g.id, 'five_min') then
    perform public.queue_push(g.id, 'five_min', public.joined_players(g.id), '⌛ 5 minutes left',
      case g.mode when 'curfew' then 'Runners, stay in the light. Hunters, this is your last chance.'
                  else 'Every zone you hold still counts.' end);
  end if;
end $$;

create or replace function public.game_push_tick() returns void
language plpgsql security definer set search_path = '' as $$
declare
  g public.games;
  mins int;
  every_s int;
  k int;
  pr record;
begin
  -- Keep live games moving (PREPARING → ACTIVE → FINISHED) even with every app closed.
  for g in select * from public.games where status in ('PREPARING','ACTIVE') loop
    perform public.tick_game(g.id);
  end loop;

  -- 30-minute reminder for scheduled games.
  for g in select * from public.games
            where status in ('DRAFT','LOBBY') and kind = 'scheduled'
              and starts_at > now() and starts_at <= now() + interval '30 minutes' loop
    if public.claim_game_push(g.id, 'reminder') then
      perform public.queue_push(g.id, 'reminder', public.joined_players(g.id),
        '⏰ 30 minutes to go', g.title || ' starts soon. '
          || case g.mode when 'curfew' then 'It''s a game of Curfew. ' when 'hot_zone' then 'It''s a game of Hot Zone. ' else '' end
          || 'Charge your phone.');
    end if;
  end loop;

  for g in select * from public.games where status = 'ACTIVE' loop
    if g.mode <> 'sardines' then
      perform public.mode_timeline_push(g);
      continue;
    end if;
    mins := greatest(1, ceil(extract(epoch from g.ends_at - now()) / 60))::int;

    -- Seekers released.
    if g.seek_starts_at <= now() and g.seek_starts_at > now() - interval '2 minutes'
       and public.claim_game_push(g.id, 'released') then
      perform public.queue_push(g.id, 'released',
        (select coalesce(array_agg(p.user_id), '{}') from public.game_players p join public.game_roles r using (game_id, user_id)
          where p.game_id = g.id and p.status = 'joined' and r.role = 'seeker'),
        '🔦 Seekers are loose!', 'Ready or not. Find the hiding group in the next ' || mins || ' minutes.');
      perform public.queue_push(g.id, 'released',
        (select coalesce(array_agg(p.user_id), '{}') from public.game_players p join public.game_roles r using (game_id, user_id)
          where p.game_id = g.id and p.status = 'joined' and r.role = 'hider'),
        '🔦 Seekers are loose!', 'Stay hidden and stay quiet. ' || mins || ' minutes to survive.');
    end if;

    -- 5 minutes left (skipped for games too short for it to mean anything).
    if now() >= g.ends_at - interval '5 minutes' and now() < g.ends_at - interval '1 minute'
       and g.ends_at - g.seek_starts_at > interval '7 minutes'
       and public.claim_game_push(g.id, 'five_min') then
      perform public.queue_push(g.id, 'five_min', public.joined_players(g.id),
        '⌛ 5 minutes left', 'Last chance to squeeze in.');
    end if;

    -- Direction pings: one per ping, grouped by direction so each seeker gets theirs.
    if coalesce((g.config->>'pingEnabled')::boolean, false) and now() >= g.seek_starts_at then
      every_s := greatest(1, coalesce((g.config->>'pingEveryMin')::int, 3)) * 60;
      k := floor(extract(epoch from now() - g.seek_starts_at) / every_s)::int;
      if k >= 1 and now() < g.seek_starts_at + make_interval(secs => k * every_s) + interval '45 seconds'
         and public.claim_game_push(g.id, 'ping', k) then
        for pr in
          select public.compass_word(public.bearing_deg(me.lat, me.lng, h.lat, h.lng)) dir, array_agg(me.user_id) uids
            from public.player_positions me
            join public.game_players p on p.game_id = me.game_id and p.user_id = me.user_id and p.status = 'joined'
            cross join lateral (
              select pp.lat, pp.lng from public.player_positions pp
               where pp.game_id = g.id and public.in_hiding_group(g.id, pp.user_id)
               order by pp.recorded_at desc limit 1) h
           where me.game_id = g.id and not public.in_hiding_group(g.id, me.user_id)
           group by 1
        loop
          perform public.queue_push(g.id, 'ping', pr.uids, '🧭 Ping!',
            'The hiding group is ' || pr.dir || ' of you. Go go go.');
        end loop;
      end if;
    end if;
  end loop;
end $$;

-- ---------- privileges ----------
revoke execute on function
  public.mode_default_config(text), public.mode_config(text, jsonb), public.mode_elapsed(public.games),
  public.require_live_mode(uuid, text, boolean), public.mode_fresh_positions(uuid, int), public.smaller_team(uuid, uuid),
  public.curfew_start(uuid, int), public.curfew_tick(uuid, double precision), public.curfew_end_reason(uuid),
  public.curfew_state(uuid, uuid, boolean), public.curfew_results(uuid, uuid),
  public.hot_zone_start(uuid, int), public.hot_zone_tick(uuid, double precision), public.hot_zone_end_reason(uuid),
  public.hot_zone_state(uuid, uuid, boolean), public.hot_zone_results(uuid, uuid),
  public.run_mode_tick(uuid, text, double precision), public.mode_timeline_push(public.games),
  public.join_game(text, text[]), public.create_game(text, text, timestamptz, text, jsonb, text),
  public.set_game_mode(uuid, text, jsonb), public.mode_state(uuid), public.mode_results(uuid)
from public, anon, authenticated;
grant execute on function
  public.join_game(text, text[]), public.create_game(text, text, timestamptz, text, jsonb, text),
  public.set_game_mode(uuid, text, jsonb), public.mode_state(uuid), public.mode_results(uuid)
to authenticated;
