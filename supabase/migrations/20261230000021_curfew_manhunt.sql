-- Curfew, rules version 2: a standard game is closer to a plain manhunt.
--   lightShrinks  off: the light is the whole game area from start to finish
--   hints, lanterns  off unless the organizer turns them on
--   onTag         'join': a tagged runner becomes a hunter, as before
--                 'jail': they go to jail and stay on the runners' side. A free runner who stays in
--                 the jail for 10 seconds gets one person out
-- New client functions:
--   set_jail(gid, lat, lng)       the organizer moves the jail before the start; no place puts it back
--   game_jail(gid)                where it is
--   curfew_pick_rescue(gid, uid)  a free runner picks who they get out
-- Replaces the functions of migration 17. Games finished under version 1 have none of these
-- settings, so every read of one falls back to how version 1 worked.
--
-- In jail games, who sees whom (still decided only in curfew_state):
--   jailed players  themselves, and who else is in jail
--   free runners    themselves, and who is in jail
--   hunters         as before, plus how many are in jail, not who

-- ---------- tables ----------
-- Where the organizer put the jail. No row: it's at the start point.
create table public.curfew_jail_spots (
  game_id uuid primary key references public.games(id) on delete cascade,
  lat double precision not null,
  lng double precision not null
);
alter table public.curfew_jail_spots enable row level security;
revoke all on public.curfew_jail_spots from public, anon, authenticated;

-- The jail once the game has started. Null without one.
alter table public.curfew_games
  add column jail_lat double precision,
  add column jail_lng double precision;

-- In jail games caught_s is when this stay in jail began, and null again once they're out.
alter table public.curfew_players
  add column jailed_s double precision not null default 0,       -- earlier stays, added up
  add column times_jailed int not null default 0,
  add column rescues int not null default 0,
  add column safe_until_s double precision,                      -- can't be tagged until then
  -- In the jail circle: first and latest location in a row. For free runners and hunters.
  add column jail_since_s double precision,
  add column jail_near_s double precision,
  add column must_leave boolean not null default false,          -- step out before getting (another) one out
  add column rescue_pick uuid references public.profiles(id) on delete set null;
create index curfew_players_rescue_pick_idx on public.curfew_players(rescue_pick);

-- ---------- settings and the jail's place ----------
create function public.curfew_has_jail(g public.games) returns boolean
language sql immutable set search_path = '' as $$
  select g.mode = 'curfew' and g.config->>'onTag' is not distinct from 'jail'
$$;

-- How big the light is at the end, and how far its center may move on the way there. It never
-- leaves the circle the organizer walked.
create function public.curfew_light_end(g public.games, out radius_m double precision, out drift_m double precision)
language sql immutable set search_path = '' as $$
  select r, least(49, g.boundary_m - r)
    from (select case when coalesce((g.config->>'lightShrinks')::boolean, true)
                      then least(g.boundary_m, greatest(40, g.boundary_m * (g.config->>'lightEndPct')::int / 100.0))
                      else g.boundary_m end::double precision as r) x
$$;

-- How far from the start point the jail can be. The whole circle (15 m) has to stay inside the
-- light with 20 m to spare. Center and radius both move in a straight line, so if that holds for
-- the first and the last light it holds in between; the last one is always the tighter.
create function public.curfew_jail_reach(g public.games) returns double precision
language sql immutable set search_path = '' as $$
  select e.radius_m - 35 + e.drift_m from public.curfew_light_end(g) e
$$;

create function public.set_jail(gid uuid, p_lat double precision default null, p_lng double precision default null) returns void
language plpgsql security definer set search_path = '' as $$
declare
  g public.games;
  reach double precision;
begin
  g := public.require_organizer(gid);
  if g.mode <> 'curfew' then raise exception 'Only Curfew has a jail' using errcode = 'P0001'; end if;
  if g.status not in ('DRAFT','LOBBY') then
    raise exception 'The jail is locked once the game starts' using errcode = 'P0001';
  end if;
  if p_lat is null and p_lng is null then
    delete from public.curfew_jail_spots where game_id = gid;
    perform public.log_action(gid, 'set_jail', jsonb_build_object('moved', false));
    return;
  end if;
  if not public.curfew_has_jail(g) then
    raise exception 'Tagged runners join the hunters in this game. Switch that to jail first' using errcode = 'P0001';
  end if;
  if g.start_lat is null or g.start_lng is null then raise exception 'Set the start point first' using errcode = 'P0001'; end if;
  -- Written so that NaN fails too.
  if p_lat is null or p_lng is null or not (p_lat between -90 and 90) or not (p_lng between -180 and 180) then
    raise exception 'The jail needs a place on the map' using errcode = 'P0001';
  end if;
  reach := public.curfew_jail_reach(g);
  if public.dist_m(p_lat, p_lng, g.start_lat, g.start_lng) > reach then
    raise exception '%', case when coalesce((g.config->>'lightShrinks')::boolean, true)
        then 'The light would close in past the jail. Keep it within ' else 'The jail has to be inside the game area. Keep it within ' end
        || floor(reach * 3.28084 / 5)::int * 5 || ' ft of the start point'
      using errcode = 'P0001';
  end if;
  insert into public.curfew_jail_spots(game_id, lat, lng) values (gid, p_lat, p_lng)
    on conflict (game_id) do update set lat = excluded.lat, lng = excluded.lng;
  perform public.log_action(gid, 'set_jail', jsonb_build_object('moved', true));
end $$;

create function public.game_jail(gid uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare g public.games;
begin
  select * into g from public.games where id = gid;
  if g.id is null or not (public.is_game_member(gid) or g.organizer_id is not distinct from (select auth.uid())) then
    raise exception 'You''re not in this game' using errcode = '42501';
  end if;
  if not public.curfew_has_jail(g) or g.start_lat is null then return null; end if;
  return (select jsonb_build_object('lat', coalesce(j.lat, g.start_lat), 'lng', coalesce(j.lng, g.start_lng),
                                    'radius_m', 15, 'moved', j.game_id is not null)
            from (select 1) one left join public.curfew_jail_spots j on j.game_id = gid);
end $$;

-- ---------- start ----------
create or replace function public.curfew_start(gid uuid, n int) returns void
language plpgsql security definer set search_path = '' as $$
declare
  g public.games;
  want int;
  method text;
  e record;
  last record;
  jail record;
  drift double precision;
  ang double precision;
  away double precision;
  room double precision;
  to_jail double precision;
  turn double precision;
begin
  perform public.require_updated_players(gid);
  select * into g from public.games where id = gid;
  want := least((g.config->>'hunters')::int, n - 1);
  method := g.config->>'method';

  -- Random and volunteer start clean. Manual keeps the organizer's hunters.
  if method <> 'manual' then
    update public.game_roles r set role = 'pending' from public.game_players p
     where r.game_id = gid and p.game_id = gid and p.user_id = r.user_id and p.status = 'joined';
  end if;
  if method = 'volunteer' then
    update public.game_roles set role = 'hunter' where game_id = gid and user_id in (
      select user_id from public.game_players where game_id = gid and status = 'joined' and volunteer
       order by random() limit want);
  end if;
  -- Missing hunters are drawn at random, leaving anyone the organizer marked as a runner for last.
  update public.game_roles set role = 'hunter' where game_id = gid and user_id in (
    select r.user_id from public.game_roles r
      join public.game_players p on p.game_id = r.game_id and p.user_id = r.user_id and p.status = 'joined'
     where r.game_id = gid and r.role <> 'hunter'
     order by (r.role = 'runner'), random()
     limit greatest(0, want - cardinality(public.curfew_players_with(gid, 'hunter'))));
  update public.game_roles r set role = 'runner' from public.game_players p
   where r.game_id = gid and p.game_id = gid and p.user_id = r.user_id and p.status = 'joined' and r.role <> 'hunter';
  if cardinality(public.curfew_players_with(gid, 'runner')) = 0 then
    raise exception 'Everyone is a hunter. Leave at least one runner' using errcode = 'P0001';
  end if;

  -- The light's last circle: a random direction, as far as it may go.
  select * into e from public.curfew_light_end(g);
  drift := e.drift_m;
  ang := random() * 2 * pi();
  select null::double precision as lat, null::double precision as lng into jail;
  if public.curfew_has_jail(g) then
    select j.lat, j.lng into jail from (select 1) one left join public.curfew_jail_spots j on j.game_id = gid;
    jail.lat := coalesce(jail.lat, g.start_lat);
    jail.lng := coalesce(jail.lng, g.start_lng);
    away := public.dist_m(jail.lat, jail.lng, g.start_lat, g.start_lng);
    -- The area or the light may have changed since the jail was placed.
    if away > public.curfew_jail_reach(g) then
      raise exception 'The jail is too far out for this game area. Move it, or put it back at the start point' using errcode = 'P0001';
    end if;
    -- The last circle's center has to be within `room` of the jail. `turn` is the angle between
    -- the light's direction and the jail's.
    room := e.radius_m - 35;
    to_jail := radians(public.bearing_deg(g.start_lat, g.start_lng, jail.lat, jail.lng));
    turn := ang - to_jail;
    if away > room then
      -- A jail this far out needs the light to come its way, far enough.
      for i in 1..50 loop
        turn := case when i < 50 then (2 * random() - 1) * asin(room / away) else 0 end;
        exit when away * cos(turn) - sqrt(greatest(0, room * room - power(away * sin(turn), 2))) <= drift;
      end loop;
      ang := to_jail + turn;
    end if;
    drift := least(drift, away * cos(turn) + sqrt(greatest(0, room * room - power(away * sin(turn), 2))));
  end if;
  select o.o_lat as lat, o.o_lng as lng into last from public.curfew_offset(g.start_lat, g.start_lng, drift, ang) o;
  insert into public.curfew_games(game_id, end_lat, end_lng, end_radius_m, jail_lat, jail_lng)
  values (gid, last.lat, last.lng, e.radius_m, jail.lat, jail.lng);
  insert into public.curfew_players(game_id, user_id, started_as)
  select r.game_id, r.user_id, r.role from public.game_roles r
    join public.game_players p on p.game_id = r.game_id and p.user_id = r.user_id and p.status = 'joined'
   where r.game_id = gid;
end $$;

-- ---------- jail ----------
-- Everyone in jail, longest first. Arrived: their newest location is in or next to the jail and
-- isn't over 60 seconds of play old, so a pause doesn't make anyone leave.
create function public.curfew_in_jail(gid uuid, el double precision)
returns table(user_id uuid, name text, since_s double precision, arrived boolean)
language sql stable security definer set search_path = '' as $$
  select cp.user_id, pr.display_name, cp.caught_s,
         coalesce(pp.accuracy_m <= 35 and el - cp.fix_s <= 60
                  and public.dist_m(pp.lat, pp.lng, c.jail_lat, c.jail_lng) <= 20, false)
    from public.curfew_games c
    join public.curfew_players cp on cp.game_id = c.game_id
    join public.game_players p on p.game_id = cp.game_id and p.user_id = cp.user_id and p.status = 'joined'
    join public.game_roles r on r.game_id = cp.game_id and r.user_id = cp.user_id and r.role = 'jailed'
    join public.profiles pr on pr.id = cp.user_id
    left join public.player_positions pp on pp.game_id = cp.game_id and pp.user_id = cp.user_id
   where c.game_id = gid
   order by cp.caught_s, cp.user_id
$$;

-- Who each free runner in the circle is getting out: a different person each. Their pick if that
-- person is there, else whoever has been in longest; null while there's nobody left to get out.
-- done_only: just the runners who have finished their ten seconds.
create function public.curfew_rescues(gid uuid, el double precision, done_only boolean)
returns table(rescuer uuid, target uuid)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  waiting uuid[];
  r record;
begin
  select coalesce(array_agg(j.user_id order by j.since_s, j.user_id), '{}') into waiting
    from public.curfew_in_jail(gid, el) j where j.arrived;
  for r in
    select cp.user_id, coalesce(cp.rescue_pick = any(waiting), false) as picked, cp.rescue_pick
      from public.curfew_players cp
     where cp.game_id = gid and cp.user_id = any(public.curfew_players_with(gid, 'runner'))
       and cp.jail_since_s is not null and el - cp.jail_near_s <= 60
       and (not done_only or cp.jail_near_s - cp.jail_since_s >= 10)
     order by 2 desc, cp.jail_since_s, cp.user_id
  loop
    rescuer := r.user_id;
    target := case when r.picked and r.rescue_pick = any(waiting) then r.rescue_pick else waiting[1] end;
    waiting := array_remove(waiting, target);
    return next;
  end loop;
end $$;

-- The jail's part of the tick: who is in the circle, and who gets out.
create function public.curfew_jail_tick(gid uuid, el double precision) returns void
language plpgsql security definer set search_path = '' as $$
declare
  g public.games;
  r record;
  freed int := 0;
begin
  select * into g from public.games where id = gid;
  -- Like the lantern: time counts between two locations sent from inside, and more than 30
  -- seconds without one starts it over. One location outside clears everything.
  update public.curfew_players cp
     set jail_since_s = case when not f.near or cp.must_leave then null
                             when cp.jail_since_s is null or cp.fix_s - cp.jail_near_s > 30 then cp.fix_s
                             else cp.jail_since_s end,
         jail_near_s = case when f.near then cp.fix_s end,
         must_leave = cp.must_leave and f.near
    from (select p.user_id, public.dist_m(p.lat, p.lng, c.jail_lat, c.jail_lng) <= 15 as near
            from public.mode_fresh_positions(gid) p, public.curfew_games c
           where c.game_id = gid and p.role in ('runner','hunter')) f
   where cp.game_id = gid and cp.user_id = f.user_id;

  for r in
    select x.rescuer, x.target, pr.display_name as by_name
      from public.curfew_rescues(gid, el, true) x join public.profiles pr on pr.id = x.rescuer
     where x.target is not null
  loop
    freed := freed + 1;
    update public.game_roles set role = 'runner' where game_id = gid and user_id = r.target;
    -- They're standing in the jail too, so they have to step out before they can help anyone else.
    update public.curfew_players
       set jailed_s = jailed_s + greatest(0, el - caught_s), caught_s = null, caught_by = null, safe_until_s = el + 20,
           jail_since_s = null, jail_near_s = el, must_leave = true
     where game_id = gid and user_id = r.target;
    update public.curfew_players
       set rescues = rescues + 1, jail_since_s = null, must_leave = true, rescue_pick = null
     where game_id = gid and user_id = r.rescuer;
    update public.curfew_players set rescue_pick = null where game_id = gid and rescue_pick = r.target;
    if now() < g.ends_at then
      perform public.queue_push(gid, 'moment', array[r.target], '🔓 You''re free',
        r.by_name || ' got you out. Hunters can''t tag you for 20 seconds, so run.');
    end if;
  end loop;
  if freed > 0 and now() < g.ends_at then
    perform public.queue_push(gid, 'moment', public.curfew_players_with(gid, 'hunter'),
      case when freed = 1 then '🔓 Someone broke out of jail' else '🔓 ' || freed || ' people broke out of jail' end,
      'You can''t tag them for 20 seconds.');
  end if;
end $$;

create function public.curfew_pick_rescue(gid uuid, uid uuid) returns void
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_variable
declare
  g public.games;
  there boolean;
begin
  g := public.require_live_mode(gid, 'curfew');
  if not public.curfew_has_jail(g) then raise exception 'There''s no jail in this game' using errcode = 'P0001'; end if;
  if not (select auth.uid()) = any(public.curfew_players_with(gid, 'runner')) then
    raise exception 'Only free runners can get someone out' using errcode = 'P0001';
  end if;
  select j.arrived into there from public.curfew_in_jail(gid, public.mode_elapsed(g)) j where j.user_id = uid;
  if there is null then raise exception 'They''re not in jail' using errcode = 'P0001'; end if;
  if not there then raise exception 'They haven''t reached the jail yet' using errcode = 'P0001'; end if;
  update public.curfew_players cp set rescue_pick = uid where cp.game_id = gid and cp.user_id = (select auth.uid());
end $$;

-- ---------- tick ----------
create or replace function public.curfew_tick(gid uuid, el double precision) returns void
language plpgsql security definer set search_path = '' as $$
declare
  g public.games;
  c public.curfew_games;
  light record;
  later record;
  spot record;
  r record;
  dur double precision;
  every_s int;
  paused_s double precision;
  d double precision;
  due double precision;
  k int;
  shrinks boolean;
  hints boolean;
  lanterns boolean;
begin
  select * into g from public.games where id = gid;
  select * into c from public.curfew_games where game_id = gid for update;
  if c.game_id is null then return; end if;
  dur := (g.config->>'durationMin')::int * 60;
  shrinks := coalesce((g.config->>'lightShrinks')::boolean, true);
  lanterns := coalesce((g.config->>'lanterns')::boolean, true);
  hints := lanterns or coalesce((g.config->>'hints')::boolean, true);

  -- Note new locations in seconds of play. A pause since the last tick is the part of the
  -- wall clock that play didn't move by, and never makes a phone look quiet.
  paused_s := coalesce(greatest(0, extract(epoch from now() - c.tick_at) - (el - c.tick_s)), 0);
  update public.curfew_players cp
     set fix_at = pp.recorded_at,
         fix_s = least(el, greatest(coalesce(cp.fix_s, 0), el - extract(epoch from now() - pp.recorded_at) + paused_s))
    from public.player_positions pp
   where cp.game_id = gid and pp.game_id = gid and pp.user_id = cp.user_id and cp.fix_at is distinct from pp.recorded_at;
  update public.curfew_games set tick_at = now(), tick_s = el where game_id = gid;

  -- Also covers the last runners being removed or deleting their account.
  if cardinality(public.curfew_players_with(gid, 'runner')) = 0 then
    perform public.finish_game(gid, public.curfew_end_reason(gid));
    return;
  end if;
  -- Before the final whistle is checked: ten seconds finished just in time still count.
  if c.jail_lat is not null then perform public.curfew_jail_tick(gid, el); end if;
  if el >= dur then return; end if;

  select * into light from public.curfew_light(g, c, el);

  if shrinks and el >= dur * 0.25 and public.claim_game_push(gid, 'moment', 1) and el < dur * 0.25 + 60 then
    perform public.queue_push(gid, 'moment', public.joined_players(gid),
      '🔦 The light is shrinking', 'It moves as it shrinks. Check your map.');
  end if;

  -- ---------- lantern ----------
  if c.lantern_lit then
    -- Time by the lantern is counted between two locations sent from there, so passing by
    -- and going quiet earns nothing.
    for r in
      select f.user_id, cp.fix_s, cp.near_since_s, cp.near_s,
             public.dist_m(f.lat, f.lng, c.lantern_lat, c.lantern_lng) <= 15 as near
        from public.mode_fresh_positions(gid) f
        join public.curfew_players cp on cp.game_id = gid and cp.user_id = f.user_id
       where f.role = 'runner' and cp.took_lantern < c.lantern_n and cp.fix_s <= c.lantern_ends_s
    loop
      if not r.near then
        update public.curfew_players set near_since_s = null, near_s = null where game_id = gid and user_id = r.user_id;
      elsif r.near_since_s is null or r.fix_s - r.near_s > 30 then
        update public.curfew_players set near_since_s = greatest(r.fix_s, c.lantern_at_s), near_s = greatest(r.fix_s, c.lantern_at_s)
         where game_id = gid and user_id = r.user_id;
      else
        update public.curfew_players set near_s = greatest(near_s, r.fix_s) where game_id = gid and user_id = r.user_id;
      end if;
    end loop;
    -- First to finish their ten seconds, first served.
    for r in
      select cp.user_id from public.curfew_players cp
       where cp.game_id = gid and cp.near_s - cp.near_since_s >= 10
         and cp.user_id = any(public.curfew_players_with(gid, 'runner'))
       order by cp.near_since_s, random() limit c.lantern_spots
    loop
      c.lantern_spots := c.lantern_spots - 1;
      update public.curfew_players set took_lantern = c.lantern_n, unseen_until_s = el + dur * 0.2, near_since_s = null, near_s = null
       where game_id = gid and user_id = r.user_id;
      perform public.queue_push(gid, 'moment', array[r.user_id],
        '🏮 You''re unseen', 'Hunters get no hints about you for ' || public.curfew_minutes(dur * 0.2) || '.');
    end loop;
    c.lantern_lit := c.lantern_spots > 0 and el < c.lantern_ends_s;
    update public.curfew_games set lantern_spots = c.lantern_spots, lantern_lit = c.lantern_lit where game_id = gid;
  end if;

  while lanterns and c.lantern_n < 3 and el >= dur * 0.2 * (c.lantern_n + 1) loop
    c.lantern_n := c.lantern_n + 1;
    due := dur * 0.2 * c.lantern_n;
    update public.curfew_games set lantern_n = c.lantern_n where game_id = gid;
    continue when el >= due + dur * 0.15;        -- nobody's phone was on for all of it
    -- Anywhere within 70% of the light, preferring spots the light still covers when it goes out.
    select * into later from public.curfew_light(g, c, due + dur * 0.15);
    for i in 1..20 loop
      select * into spot from public.curfew_offset(light.lat, light.lng, light.radius_m * 0.7 * sqrt(random()), random() * 2 * pi());
      exit when public.dist_m(spot.o_lat, spot.o_lng, later.lat, later.lng) <= later.radius_m;
    end loop;
    c.lantern_spots := (g.config->>'lanternSpots')::int;
    update public.curfew_games
       set lantern_lit = true, lantern_lat = spot.o_lat, lantern_lng = spot.o_lng, lantern_spots = c.lantern_spots,
           lantern_at_s = el, lantern_ends_s = due + dur * 0.15
     where game_id = gid;
    update public.curfew_players set near_since_s = null, near_s = null where game_id = gid;
    if public.claim_game_push(gid, 'moment', 10 + c.lantern_n) then
      perform public.queue_push(gid, 'moment', public.curfew_players_with(gid, 'runner'), '🏮 A lantern is lit',
        'Stand by it for 10 seconds and hunters get no hints about you for ' || public.curfew_minutes(dur * 0.2) || '. '
          || case when c.lantern_spots = 1 then '1 spot.' else c.lantern_spots || ' spots.' end);
      perform public.queue_push(gid, 'moment', public.curfew_players_with(gid, 'hunter'), '🏮 A lantern is lit',
        'Runners want to reach it. It''s on your map.');
    end if;
  end loop;

  -- ---------- outside the light ----------
  for r in
    select f.*, cp.out_since_s, cp.warned_s
      from public.mode_fresh_positions(gid) f
      join public.curfew_players cp on cp.game_id = gid and cp.user_id = f.user_id
     where f.role = 'runner'
  loop
    d := public.dist_m(r.lat, r.lng, light.lat, light.lng);
    if d <= light.radius_m + least(r.accuracy_m, 15) then
      if r.out_since_s is not null then
        update public.curfew_players set out_since_s = null, exposed = false where game_id = gid and user_id = r.user_id;
      end if;
    elsif r.out_since_s is null then
      update public.curfew_players set out_since_s = el where game_id = gid and user_id = r.user_id;
      if r.warned_s is null or el - r.warned_s >= 120 then
        update public.curfew_players set warned_s = el where game_id = gid and user_id = r.user_id;
        perform public.queue_push(gid, 'light_warning', array[r.user_id],
          case when shrinks then '⚠️ You''re outside the light' else '⚠️ You''re outside the game area' end,
          'Get back in within a minute, or hunters will see where you are.');
      end if;
    end if;
  end loop;
  update public.curfew_players set exposed = true
   where game_id = gid and not exposed and el - out_since_s >= 60;

  -- ---------- hint ----------
  if not hints then return; end if;
  every_s := (g.config->>'hintEveryMin')::int * 60;
  k := floor(el / every_s);
  if k > c.hint_n then
    update public.curfew_games set hint_n = k where game_id = gid;
    select f.lat, f.lng into r
      from public.mode_fresh_positions(gid) f
      join public.curfew_players cp on cp.game_id = gid and cp.user_id = f.user_id
     where f.role = 'runner' and coalesce(cp.unseen_until_s, 0) <= el
     order by random() limit 1;
    if found then
      -- 12 to 38 m off, so the 45 m circle holds the spot without pointing at it.
      select * into spot from public.curfew_offset(r.lat, r.lng, 12 + 26 * random(), random() * 2 * pi());
      update public.curfew_games set hint_lat = spot.o_lat, hint_lng = spot.o_lng, hint_at_s = el where game_id = gid;
      if public.claim_game_push(gid, 'moment', 1000 + k) then
        perform public.queue_push(gid, 'moment', public.curfew_players_with(gid, 'hunter'),
          '👀 New hint', 'A runner is somewhere in the circle on your map. It fades in a minute.');
      end if;
    end if;
  end if;
end $$;

-- ---------- tags ----------
create or replace function public.curfew_tagged(gid uuid, by_user uuid default null) returns void
language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := (select auth.uid());
  g public.games;
  me public.curfew_players;
  jail boolean;
  el double precision;
begin
  g := public.require_live_mode(gid, 'curfew');
  jail := public.curfew_has_jail(g);
  el := public.mode_elapsed(g);
  if not uid = any(public.curfew_players_with(gid, 'runner')) then
    select * into me from public.curfew_players where game_id = gid and user_id = uid;
    if me.caught_s is not null then return; end if;    -- a second tap, or a retry on a bad connection
    raise exception 'Only runners can be tagged' using errcode = 'P0001';
  end if;
  if jail then
    -- Ticks run at most once a second. Settle any rescue that's already done first: it can be this
    -- runner's own, or what keeps the game going after this tag.
    perform public.run_mode_tick(gid, 'curfew', el);
    select * into me from public.curfew_players where game_id = gid and user_id = uid;
    if me.safe_until_s > el then
      raise exception 'You can''t be tagged for % more second%', ceil(me.safe_until_s - el)::int,
        case when ceil(me.safe_until_s - el) = 1 then '' else 's' end using errcode = 'P0001';
    end if;
  end if;
  if by_user is not null and not by_user = any(public.curfew_players_with(gid, 'hunter')) then
    raise exception 'Pick someone who''s a hunter right now' using errcode = 'P0001';
  end if;

  update public.game_roles set role = case when jail then 'jailed' else 'hunter' end::public.player_role where game_id = gid and user_id = uid;
  update public.curfew_players
     set caught_s = el, caught_by = by_user, out_since_s = null, exposed = false,
         near_since_s = null, near_s = null, unseen_until_s = null, safe_until_s = null,
         times_jailed = times_jailed + case when jail then 1 else 0 end,
         jail_since_s = null, jail_near_s = null, must_leave = false, rescue_pick = null
   where game_id = gid and user_id = uid;
  update public.curfew_players set tags = tags + 1 where game_id = gid and user_id = by_user;
  if cardinality(public.curfew_players_with(gid, 'runner')) = 0 then
    perform public.finish_game(gid, public.curfew_end_reason(gid));
  end if;
end $$;

create or replace function public.curfew_undo_tag(gid uuid, uid uuid) returns void
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_variable
declare
  p public.curfew_players;
  g public.games;
  jail boolean;
begin
  perform public.require_organizer(gid);
  g := public.require_live_mode(gid, 'curfew', false);
  jail := public.curfew_has_jail(g);
  select cp.* into p from public.curfew_players cp
    join public.game_players gp on gp.game_id = cp.game_id and gp.user_id = cp.user_id and gp.status = 'joined'
   where cp.game_id = gid and cp.user_id = uid;
  if p.user_id is null then raise exception 'They''re not in this game' using errcode = 'P0001'; end if;
  if p.caught_s is null then raise exception 'They haven''t been tagged' using errcode = 'P0001'; end if;

  update public.game_roles r set role = 'runner' where r.game_id = gid and r.user_id = uid;
  update public.curfew_players cp set tags = greatest(0, cp.tags - 1) where cp.game_id = gid and cp.user_id = p.caught_by;
  -- As if it never happened: this stay in jail isn't counted. Coming out of jail this way they
  -- still have to leave the circle before they can get anyone out.
  update public.curfew_players cp
     set caught_s = null, caught_by = null, times_jailed = greatest(0, cp.times_jailed - 1), must_leave = jail
   where cp.game_id = gid and cp.user_id = uid;
  update public.curfew_players cp set rescue_pick = null where cp.game_id = gid and cp.rescue_pick = uid;
  perform public.queue_push(gid, 'moment', array[uid], '🏃 You''re a runner again', case when jail then 'The organizer took back your tag, so you''re out of jail. ' else 'The organizer put your tag back. ' end
      || case when coalesce((g.config->>'lightShrinks')::boolean, true) then 'Stay in the light.' else 'Stay in the game area.' end);
  perform public.log_action(gid, 'undo_tag', jsonb_build_object('user', uid));
end $$;

-- ---------- what each person may see ----------
create or replace function public.curfew_state(gid uuid, uid uuid, playing boolean) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  g public.games;
  c public.curfew_games;
  me public.curfew_players;
  my_role public.player_role;
  sees_hints boolean;
  el double precision;
  dur int;
  every_s int;
  lit boolean;
  jail boolean;
  shrinks boolean;
  hints boolean;
  lanterns boolean;
begin
  select * into g from public.games where id = gid;
  select * into c from public.curfew_games where game_id = gid;
  if c.game_id is null then return '{}'::jsonb; end if;
  if playing then
    select * into me from public.curfew_players where game_id = gid and user_id = uid;
    select r.role into my_role from public.game_roles r where r.game_id = gid and r.user_id = uid;
  end if;
  sees_hints := not playing or coalesce(my_role = 'hunter', false);
  el := public.mode_elapsed(g);
  dur := (g.config->>'durationMin')::int * 60;
  every_s := (g.config->>'hintEveryMin')::int * 60;
  jail := c.jail_lat is not null;
  shrinks := coalesce((g.config->>'lightShrinks')::boolean, true);
  lanterns := coalesce((g.config->>'lanterns')::boolean, true);
  hints := lanterns or coalesce((g.config->>'hints')::boolean, true);
  lit := lanterns and c.lantern_lit and el < c.lantern_ends_s;

  return jsonb_build_object(
    'rules', jsonb_build_object('on_tag', case when jail then 'jail' else 'join' end,
                                'light_shrinks', shrinks, 'hints', hints, 'lanterns', lanterns),
    'me', case when me.user_id is null then null else jsonb_build_object(
      'role', my_role, 'started_as', me.started_as, 'tags', me.tags, 'tagged_at_s', floor(me.caught_s)::int,
      'unseen_until_s', case when me.unseen_until_s > el then ceil(me.unseen_until_s)::int end,
      'outside', me.out_since_s is not null,
      'outside_s', coalesce(floor(greatest(0, el - me.out_since_s)), 0)::int,
      'exposed', me.exposed,
      'lantern_progress_s', case when lit then coalesce(floor(least(10, greatest(0, el - me.near_since_s))), 0)::int else 0 end,
      'jailed_at_s', case when my_role = 'jailed' then floor(me.caught_s)::int end,
      'at_jail', my_role = 'jailed' and coalesce((select j.arrived from public.curfew_in_jail(gid, el) j where j.user_id = uid), false),
      'safe_until_s', case when my_role = 'runner' and me.safe_until_s > el then ceil(me.safe_until_s)::int end,
      -- In the circle for 20 seconds, by the same count as a rescue.
      'too_close', jail and my_role = 'hunter' and coalesce(el - me.jail_near_s <= 30 and me.jail_near_s - me.jail_since_s >= 20, false),
      'rescues', me.rescues,
      'rescue', case when jail and my_role = 'runner' and el - me.jail_near_s <= 60 then jsonb_build_object(
        'target', (select x.target from public.curfew_rescues(gid, el, false) x where x.rescuer = uid),
        -- Counts on between two locations, but not on and on for a phone that's gone quiet.
        'progress_s', coalesce(floor(least(10, greatest(0, el - me.jail_since_s), me.jail_near_s - me.jail_since_s + 6)), 0)::int,
        'need_s', 10, 'must_leave', me.must_leave) end) end,
    -- Hunters get the place and the number, never the names.
    'jail', case when jail then jsonb_build_object('lat', c.jail_lat, 'lng', c.jail_lng, 'radius_m', 15,
      'people', case when not playing or my_role in ('runner','jailed') then (
        select coalesce(jsonb_agg(jsonb_build_object('user_id', j.user_id, 'name', j.name, 'since_s', floor(j.since_s)::int,
                 'arrived', j.arrived) order by j.since_s, j.user_id), '[]') from public.curfew_in_jail(gid, el) j) else '[]'::jsonb end) end,
    'light', jsonb_build_object(
      'start', jsonb_build_object('lat', g.start_lat, 'lng', g.start_lng, 'radius_m', g.boundary_m),
      'end', jsonb_build_object('lat', c.end_lat, 'lng', c.end_lng, 'radius_m', c.end_radius_m),
      'hold_s', (dur * 0.25)::int, 'shrink_s', (dur * 0.6)::int),
    'lantern', case when lit then jsonb_build_object(
      'n', c.lantern_n, 'lat', c.lantern_lat, 'lng', c.lantern_lng, 'radius_m', 15, 'dwell_s', 10,
      'spots_left', c.lantern_spots, 'lit_at_s', floor(c.lantern_at_s)::int, 'ends_at_s', c.lantern_ends_s::int) end,
    'next_lantern_s', case when lanterns and c.lantern_n < 3 then (dur * 0.2 * (c.lantern_n + 1))::int end,
    'counts', jsonb_build_object('runners', cardinality(public.curfew_players_with(gid, 'runner')),
                                 'hunters', cardinality(public.curfew_players_with(gid, 'hunter')),
                                 'jailed', cardinality(public.curfew_players_with(gid, 'jailed'))),
    'hint', case when hints and sees_hints and c.hint_at_s is not null and el - c.hint_at_s < 60 then jsonb_build_object(
      'lat', c.hint_lat, 'lng', c.hint_lng, 'radius_m', 45, 'at_s', floor(c.hint_at_s)::int) end,
    'next_hint_s', case when hints and (c.hint_n + 1) * every_s < dur then (c.hint_n + 1) * every_s end,
    'taggers', case when my_role = 'runner' then (
      select coalesce(jsonb_agg(jsonb_build_object('user_id', pr.id, 'name', pr.display_name) order by pr.display_name, pr.id), '[]')
        from public.profiles pr where pr.id = any(public.curfew_players_with(gid, 'hunter'))) else '[]'::jsonb end,
    'people', (
      select coalesce(jsonb_agg(jsonb_build_object('user_id', q.user_id, 'name', q.display_name, 'lat', q.lat, 'lng', q.lng,
               'group', case when q.user_id = uid then 'me' else q.role::text end,
               'stale', q.quiet, 'outside', q.outside, 'recorded_at', q.recorded_at) order by q.display_name, q.user_id), '[]')
        from (
          select pp.user_id, pr.display_name, pp.lat, pp.lng, pp.recorded_at, r.role, cp.exposed,
                 cp.out_since_s is not null as outside,
                 -- Quiet for 90 seconds of play. A location that came in since the last tick ends it.
                 el - coalesce(cp.fix_s, 0) >= 90 and pp.recorded_at is not distinct from cp.fix_at as quiet
            from public.player_positions pp
            join public.game_players p on p.game_id = pp.game_id and p.user_id = pp.user_id and p.status = 'joined'
            join public.game_roles r on r.game_id = pp.game_id and r.user_id = pp.user_id
            join public.curfew_players cp on cp.game_id = pp.game_id and cp.user_id = pp.user_id
            join public.profiles pr on pr.id = pp.user_id
           where pp.game_id = gid) q
       where q.user_id = uid
          or not playing
          or (my_role = 'hunter' and (q.role = 'hunter' or (q.role = 'runner' and el >= 0 and (q.exposed or q.quiet))))),
    -- Nothing has ever come from their phone. Same 90 seconds as a phone that goes quiet.
    'no_location', case when el >= 90 and sees_hints then (
      select coalesce(jsonb_agg(jsonb_build_object('user_id', pr.id, 'name', pr.display_name) order by pr.display_name, pr.id), '[]')
        from public.game_players p
        join public.game_roles r on r.game_id = p.game_id and r.user_id = p.user_id
        join public.profiles pr on pr.id = p.user_id
       where p.game_id = gid and p.status = 'joined' and (r.role = 'runner' or not playing)
         and not exists(select 1 from public.player_positions pp where pp.game_id = gid and pp.user_id = p.user_id)) else '[]'::jsonb end)
    -- An organizer who hunts can still take back a mistaken tag. In a game without a jail they'd
    -- see the same people as hunters. Other hunters never get this.
    || case when jail and my_role = 'hunter' and g.organizer_id = uid then jsonb_build_object('undo', (
      select coalesce(jsonb_agg(j.user_id order by j.since_s, j.user_id), '[]') from public.curfew_in_jail(gid, el) j)) else '{}'::jsonb end;
end $$;

-- ---------- results ----------
create or replace function public.curfew_results(gid uuid, uid uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  g public.games;
  played double precision;
  res jsonb;
begin
  select * into g from public.games where id = gid;
  played := greatest(0, public.mode_elapsed(g));
  with everyone as (
    select cp.user_id, pr.display_name as name, cp.started_as, cp.tags, cp.caught_s, r.role,
           cp.caught_s is null as free, cp.rescues, cp.times_jailed,
           -- Time free: stays in jail don't count, and neither does anything after the last tag.
           greatest(0, coalesce(cp.caught_s, played) - cp.jailed_s) as lasted
      from public.curfew_players cp
      join public.game_players p on p.game_id = cp.game_id and p.user_id = cp.user_id and p.status = 'joined'
      join public.game_roles r on r.game_id = cp.game_id and r.user_id = cp.user_id
      join public.profiles pr on pr.id = cp.user_id
     where cp.game_id = gid
  ), ranked as (
    -- Everyone free at the end shares 1st, also after a while in jail. The rest go by time free.
    select e.*, rank() over (order by free desc, case when free then 0 else lasted end desc)::int as place,
           count(*) over (partition by free, case when free then 0 else lasted end) > 1 as shared
      from everyone e where started_as = 'runner'
  ), top as (
    select name, tags, count(*) over () as n, row_number() over (order by name, user_id) as i
      from everyone where tags > 0 and tags = (select max(tags) from everyone)
  ), rescuers as (
    select name, rescues, count(*) over () as n, row_number() over (order by name, user_id) as i
      from everyone where rescues > 0 and rescues = (select max(rescues) from everyone)
  )
  select jsonb_build_object(
    'on_tag', case when public.curfew_has_jail(g) then 'jail' else 'join' end,
    'me', (select jsonb_build_object('user_id', e.user_id, 'name', e.name, 'role', e.role, 'started_as', e.started_as, 'tags', e.tags,
                    'tagged_at_s', floor(e.caught_s)::int, 'place', k.place, 'lasted_s', floor(k.lasted)::int,
                    'survived', coalesce(k.free, false), 'shared', coalesce(k.shared, false),
                    'rescues', e.rescues, 'times_jailed', e.times_jailed)
             from everyone e left join ranked k using (user_id) where e.user_id = uid),
    'survivors', (select coalesce(jsonb_agg(jsonb_build_object('user_id', user_id, 'name', name) order by name, user_id), '[]')
                    from ranked where free),
    'runners', (select coalesce(jsonb_agg(jsonb_build_object('user_id', user_id, 'name', name, 'place', place,
                         'lasted_s', floor(lasted)::int, 'survived', free, 'shared', shared, 'rescues', rescues) order by place, name, user_id), '[]') from ranked),
    -- Starting hunters, plus runners who tagged someone after they were caught.
    'hunters', (select coalesce(jsonb_agg(jsonb_build_object('user_id', user_id, 'name', name, 'tags', tags, 'started', started_as = 'hunter')
                         order by started_as = 'hunter' desc, tags desc, name, user_id), '[]')
                  from everyone where started_as = 'hunter' or tags > 0),
    'most_tags', (select jsonb_build_object('name', case n when 1 then name when 2 then name || ' and ' || (select name from top where i = 2)
                           else name || ' and ' || n - 1 || ' others' end, 'tags', tags) from top where i = 1),
    'most_rescues', (select jsonb_build_object('name', case n when 1 then name when 2 then name || ' and ' || (select name from rescuers where i = 2)
                           else name || ' and ' || n - 1 || ' others' end, 'rescues', rescues) from rescuers where i = 1))
    into res;
  return res;
end $$;

-- ---------- privileges ----------
-- Replaced functions keep the privileges they had.
revoke execute on function
  public.curfew_has_jail(public.games), public.curfew_light_end(public.games), public.curfew_jail_reach(public.games),
  public.curfew_in_jail(uuid, double precision), public.curfew_rescues(uuid, double precision, boolean),
  public.curfew_jail_tick(uuid, double precision),
  public.set_jail(uuid, double precision, double precision), public.game_jail(uuid), public.curfew_pick_rescue(uuid, uuid)
from public, anon, authenticated;
grant execute on function
  public.set_jail(uuid, double precision, double precision), public.game_jail(uuid), public.curfew_pick_rescue(uuid, uuid)
to authenticated;
