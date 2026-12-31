-- Rules version 2 of Curfew and Hot Zone: the shared part. Sardines is unchanged.
--   Curfew    a tag can mean jail instead of joining the hunters; the shrinking light, hints
--             and lanterns are each a switch.
--   Hot Zone  2 or 3 zones are live at a time and move between the organizer's spots.
-- Migrations 21 and 22 replace the games themselves.
--
-- Their settings now carry "rules": 2. Build 8 can't show these games, so it can neither join
-- nor set one up. Games that finished under version 1 keep their settings and their results.

-- ---------- the live-game guard ----------
-- A game in progress can't change rules halfway. The lock keeps one from starting while this
-- runs; reading games goes on as normal.
lock table public.games in share row exclusive mode;
do $$
declare n int;
begin
  select count(*) into n from public.games
   where mode in ('curfew','hot_zone') and status in ('PREPARING','ACTIVE','PAUSED');
  if n > 0 then
    raise exception 'Not now: % Curfew or Hot Zone game(s) in progress. Run this again when they''re over.', n
      using errcode = 'P0001';
  end if;
end $$;

-- ---------- settings ----------
create or replace function public.mode_default_config(p_mode text) returns jsonb
language plpgsql immutable set search_path = '' as $$
begin
  case p_mode
    when 'sardines' then return public.default_config();
    when 'curfew' then return jsonb_build_object(
      'rules',2,'hunters',2,'method','random','headStart',true,'headStartMin',2,'durationMin',20,'onTag','join',
      'lightShrinks',true,'lightEndPct',59,'hints',false,'hintEveryMin',2,'lanterns',false,'lanternSpots',2,
      'minPlayers',4,'capacity',50,'accuracyMax',20);
    when 'hot_zone' then return jsonb_build_object(
      'rules',2,'headStart',false,'headStartMin',3,'durationMin',20,'zones',6,'zonesLive',2,'zoneOpenMin',4,
      'zoneRadiusM',20,'takeS',10,
      'minPlayers',4,'capacity',50,'accuracyMax',20);
    else raise exception 'Game Nite doesn''t have that game' using errcode = '22023';
  end case;
end $$;

create or replace function public.mode_config(p_mode text, p_config jsonb) returns jsonb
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
      range := case k when 'rules' then array[2,2] when 'hunters' then array[1,8] when 'headStartMin' then array[1,15]
                      when 'durationMin' then array[1,180] when 'lightEndPct' then array[10,100]
                      when 'hintEveryMin' then array[1,30] when 'lanternSpots' then array[1,10]
                      when 'zones' then array[5,10] when 'zonesLive' then array[2,3]
                      when 'zoneOpenMin' then array[2,10] when 'zoneRadiusM' then array[10,100]
                      when 'takeS' then array[5,120]
                      when 'minPlayers' then array[2,200] when 'capacity' then array[2,200]
                      else array[5,100] end;
      v := to_jsonb(least(greatest(round((v #>> '{}')::numeric), range[1]), range[2])::int);
    elsif k = 'method' and v #>> '{}' not in ('random','manual','volunteer') then
      continue;
    elsif k = 'onTag' and v #>> '{}' not in ('join','jail') then
      continue;
    end if;
    res := jsonb_set(res, array[k], v);
  end loop;
  -- A lantern keeps you out of the hints, so it's nothing without them.
  if res @> '{"lanterns":true}' then res := res || '{"hints":true}'; end if;
  return res;
end $$;

-- Refuses to set up Curfew or Hot Zone from an app that doesn't know the version 2 rules.
create function public.require_rules2(p_mode text, p_config jsonb) returns void
language plpgsql immutable set search_path = '' as $$
begin
  if p_mode in ('curfew','hot_zone') and p_config->'rules' is distinct from '2'::jsonb then
    raise exception 'Update Game Nite to set up this one' using errcode = 'P0001';
  end if;
end $$;

-- Games that haven't started move to the new settings. Running it through mode_config keeps
-- what still applies and drops the rest.
update public.games set config = public.mode_config(mode, config), config_version = config_version + 1
 where mode in ('curfew','hot_zone') and status in ('DRAFT','LOBBY');

-- People already in those games joined with an app that can't play the new rules. They keep
-- their place, but the game can't start until they've updated and joined again.
alter table public.game_players add column needs_update boolean not null default false;
update public.game_players p set needs_update = true from public.games g
 where g.id = p.game_id and p.status = 'joined' and g.mode in ('curfew','hot_zone') and g.status in ('DRAFT','LOBBY');

-- Called as Curfew and Hot Zone start.
create function public.require_updated_players(gid uuid) returns void
language plpgsql stable security definer set search_path = '' as $$
declare
  names text[];
  n int;
begin
  select array_agg(coalesce(pr.display_name, 'Player') order by pr.display_name, pr.id) into names
    from public.game_players p join public.profiles pr on pr.id = p.user_id
   where p.game_id = gid and p.status = 'joined' and p.needs_update;
  n := coalesce(cardinality(names), 0);
  if n = 0 then return; end if;
  raise exception '% joined before the rules changed. Ask them to update Game Nite, leave this game and join it again.',
    case when n = 1 then names[1] when n = 2 then names[1] || ' and ' || names[2]
         when n = 3 then names[1] || ', ' || names[2] || ' and ' || names[3]
         else names[1] || ', ' || names[2] || ' and ' || n - 2 || ' others' end using errcode = 'P0001';
end $$;

-- ---------- joining, creating and switching ----------
create or replace function public.join_game(code text, app_modes text[] default null) returns uuid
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
  -- Build 8 sends 'curfew' and 'hot_zone', but it can't show these games any more.
  if g.mode <> 'sardines' and not (g.mode || '2' = any(coalesce(app_modes, '{}'))) then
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
    on conflict (game_id, user_id) do update set status = 'joined', ready = false, joined_at = now(), needs_update = false;
  insert into public.game_roles(game_id, user_id, role) values (g.id, uid, new_role)
    on conflict (game_id, user_id) do update set role = excluded.role;
  return g.id;
end $$;

create or replace function public.create_game(p_title text, p_kind text, p_starts_at timestamptz default null,
                                   p_location text default '', p_config jsonb default '{}'::jsonb,
                                   p_mode text default 'sardines') returns uuid
language plpgsql security definer set search_path = '' as $$
declare gid uuid;
begin
  if not public.is_organizer() then raise exception 'Organizers only' using errcode = '42501'; end if;
  perform public.require_rules2(p_mode, p_config);
  insert into public.games(title, kind, starts_at, location_name, join_code, config, organizer_id, mode)
  values (p_title, coalesce(p_kind,'scheduled'), p_starts_at, coalesce(p_location,''),
          public.new_join_code(), public.mode_config(coalesce(p_mode,'sardines'), p_config), (select auth.uid()),
          coalesce(p_mode,'sardines'))
  returning id into gid;
  perform public.log_action(gid, 'create_game', jsonb_build_object('title', p_title, 'mode', coalesce(p_mode,'sardines')));
  return gid;
end $$;

create or replace function public.set_game_mode(gid uuid, p_mode text, p_config jsonb default '{}'::jsonb) returns void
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
  perform public.require_rules2(p_mode, p_config);
  update public.games set mode = p_mode, config = public.mode_config(p_mode, p_config), config_version = config_version + 1
   where id = gid;
  perform public.log_action(gid, 'set_game_mode', jsonb_build_object('mode', p_mode));
end $$;

-- ---------- notifications ----------
-- Released and 5 minutes left, worded for the game's own settings.
create or replace function public.mode_timeline_push(g public.games) returns void
language plpgsql security definer set search_path = '' as $$
declare
  mins int := greatest(1, ceil(extract(epoch from g.ends_at - now()) / 60))::int;
  shrinks boolean := coalesce((g.config->>'lightShrinks')::boolean, true);
  jail boolean := g.config->>'onTag' is not distinct from 'jail';
  left_text text := case when mins = 1 then '1 minute' else mins || ' minutes' end;
begin
  if g.seek_starts_at <= now() and g.seek_starts_at > now() - interval '2 minutes'
     and public.claim_game_push(g.id, 'released') then
    if g.mode = 'curfew' then
      perform public.queue_push(g.id, 'released',
        (select coalesce(array_agg(p.user_id), '{}') from public.game_players p join public.game_roles r using (game_id, user_id)
          where p.game_id = g.id and p.status = 'joined' and r.role = 'runner'),
        '🔦 The hunters are out', case when shrinks then 'Stay in the light' else 'Stay in the game area' end || ' and don''t get tagged. ' || left_text || ' to go.');
      perform public.queue_push(g.id, 'released',
        (select coalesce(array_agg(p.user_id), '{}') from public.game_players p join public.game_roles r using (game_id, user_id)
          where p.game_id = g.id and p.status = 'joined' and r.role = 'hunter'),
        '🔦 Go find them', case when jail then 'Tag every runner and keep them in jail. ' || left_text || ' to go.'
             else 'Tag every runner in the next ' || left_text || '.' end);
    else
      perform public.queue_push(g.id, 'released', public.joined_players(g.id),
        '🚩 The zones are open', 'Take a zone and hold it. They close and new ones open as you play. ' || left_text || ' on the clock.');
    end if;
  end if;

  -- Skipped for games too short for it to mean anything, same as Sardines.
  if now() >= g.ends_at - interval '5 minutes' and now() < g.ends_at - interval '1 minute'
     and g.ends_at - g.seek_starts_at > interval '7 minutes'
     and public.claim_game_push(g.id, 'five_min') then
    perform public.queue_push(g.id, 'five_min', public.joined_players(g.id), '⌛ 5 minutes left',
      case g.mode when 'curfew' then case when shrinks then 'Runners, stay in the light.' else 'Runners, stay in the game area.' end
                                      || ' Hunters, this is your last chance.'
                  else 'Every zone you hold still counts.' end);
  end if;
end $$;

-- ---------- privileges ----------
-- Replaced functions keep the privileges they had.
revoke execute on function public.require_rules2(text, jsonb), public.require_updated_players(uuid) from public, anon, authenticated;
