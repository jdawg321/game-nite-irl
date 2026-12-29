-- Curfew: runners stay free inside a shrinking light while hunters tag them.
-- Fills in the curfew_* hooks from migration 16 and adds two client functions:
--   curfew_tagged(gid, by_user)   a runner says they were tagged and becomes a hunter
--   curfew_undo_tag(gid, uid)     the organizer puts a mistaken tag back
--
-- Every *_s column is seconds of play (see mode_elapsed), so pauses never count.
-- Who sees whom is decided only in curfew_state:
--   runners   themselves
--   hunters   each other, plus runners who are exposed (too long outside the light) or silent.
--             A runner with no location at all has no spot to show, so they get the name
--   organizer everyone, only while not playing

create table public.curfew_games (
  game_id uuid primary key references public.games(id) on delete cascade,
  -- The light starts as the whole game area and ends as this circle.
  end_lat double precision not null,
  end_lng double precision not null,
  end_radius_m double precision not null,
  -- Last tick, on both clocks. The difference between two ticks tells how long a pause was.
  tick_at timestamptz,
  tick_s double precision,
  hint_n int not null default 0,                 -- last hint time that has been dealt with
  hint_lat double precision,
  hint_lng double precision,
  hint_at_s double precision,
  lantern_n int not null default 0,              -- last lantern that was lit or missed
  lantern_lit boolean not null default false,
  lantern_lat double precision,
  lantern_lng double precision,
  lantern_spots int not null default 0,          -- spots left
  lantern_at_s double precision,
  lantern_ends_s double precision
);

create table public.curfew_players (
  game_id uuid not null references public.games(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  started_as public.player_role not null,
  tags int not null default 0,
  caught_s double precision,                     -- null for starting hunters and free runners
  caught_by uuid references public.profiles(id) on delete set null,
  fix_at timestamptz,                            -- newest location the ticks have seen, on both clocks
  fix_s double precision,
  out_since_s double precision,                  -- outside the light since; null when inside
  exposed boolean not null default false,        -- hunters see them until they're back in
  warned_s double precision,
  near_since_s double precision,                 -- by the lantern: first and latest location in a row
  near_s double precision,
  took_lantern int not null default 0,
  unseen_until_s double precision,
  primary key (game_id, user_id)
);
create index curfew_players_user_idx on public.curfew_players(user_id);
create index curfew_players_caught_by_idx on public.curfew_players(caught_by);

alter table public.curfew_games enable row level security;
alter table public.curfew_players enable row level security;
-- No policies on purpose: clients only get what curfew_state and curfew_results return.
revoke all on public.curfew_games, public.curfew_players from public, anon, authenticated;

-- ---------- helpers ----------
-- The point `d` meters from another, at angle `ang` (radians, 0 = north). Matches dist_m.
create function public.curfew_offset(lat double precision, lng double precision, d double precision, ang double precision,
                                     out o_lat double precision, out o_lng double precision)
language sql immutable set search_path = '' as $$
  select lat + degrees(d * cos(ang) / 6371000), lng + degrees(d * sin(ang) / (6371000 * cos(radians(lat))))
$$;

-- The light at second `el`: full for the first 25% of play, moves in a straight line to the
-- end circle over the next 60%, then holds still.
create function public.curfew_light(g public.games, c public.curfew_games, el double precision,
                                    out lat double precision, out lng double precision, out radius_m double precision)
language sql stable set search_path = '' as $$
  select g.start_lat + (c.end_lat - g.start_lat) * f, g.start_lng + (c.end_lng - g.start_lng) * f,
         g.boundary_m + (c.end_radius_m - g.boundary_m) * f
    from (select least(1, greatest(0, (el / ((g.config->>'durationMin')::int * 60) - 0.25) / 0.6)) as f) x
$$;

create function public.curfew_players_with(gid uuid, p_role public.player_role) returns uuid[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(r.user_id), '{}') from public.game_roles r
    join public.game_players p on p.game_id = r.game_id and p.user_id = r.user_id and p.status = 'joined'
   where r.game_id = gid and r.role = p_role
$$;

create function public.curfew_minutes(s double precision) returns text
language sql immutable set search_path = '' as $$
  select case when s < 90 then round(s)::int || ' seconds' else
         case when s::numeric % 60 = 0 then '' else 'about ' end || round(s / 60)::int || ' minutes' end
$$;

-- ---------- start ----------
create or replace function public.curfew_start(gid uuid, n int) returns void
language plpgsql security definer set search_path = '' as $$
declare
  g public.games;
  want int;
  method text;
  r1 double precision;
  e record;
begin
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

  -- The end circle sits wholly inside the area the organizer walked.
  r1 := least(g.boundary_m, greatest(40, g.boundary_m * (g.config->>'lightEndPct')::int / 100.0));
  select * into e from public.curfew_offset(g.start_lat, g.start_lng, least(49, g.boundary_m - r1), random() * 2 * pi());
  insert into public.curfew_games(game_id, end_lat, end_lng, end_radius_m) values (gid, e.o_lat, e.o_lng, r1);
  insert into public.curfew_players(game_id, user_id, started_as)
  select r.game_id, r.user_id, r.role from public.game_roles r
    join public.game_players p on p.game_id = r.game_id and p.user_id = r.user_id and p.status = 'joined'
   where r.game_id = gid;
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
begin
  select * into g from public.games where id = gid;
  select * into c from public.curfew_games where game_id = gid for update;
  if c.game_id is null then return; end if;
  dur := (g.config->>'durationMin')::int * 60;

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
  if el >= dur then return; end if;

  select * into light from public.curfew_light(g, c, el);

  if el >= dur * 0.25 and public.claim_game_push(gid, 'moment', 1) and el < dur * 0.25 + 60 then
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

  while c.lantern_n < 3 and el >= dur * 0.2 * (c.lantern_n + 1) loop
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
          '⚠️ You''re outside the light', 'Get back in within a minute, or hunters will see where you are.');
      end if;
    end if;
  end loop;
  update public.curfew_players set exposed = true
   where game_id = gid and not exposed and el - out_since_s >= 60;

  -- ---------- hint ----------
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

create or replace function public.curfew_end_reason(gid uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case when n = 1 then '1 runner made it'
              when n > 1 then n || ' runners made it'
              when exists(select 1 from public.curfew_players cp
                            join public.game_players p on p.game_id = cp.game_id and p.user_id = cp.user_id and p.status = 'joined'
                           where cp.game_id = gid and cp.started_as = 'runner') then 'Every runner was caught'
              else 'No runners are left' end
    from (select cardinality(public.curfew_players_with(gid, 'runner')) as n) x
$$;

-- ---------- tags ----------
create function public.curfew_tagged(gid uuid, by_user uuid default null) returns void
language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := (select auth.uid());
  g public.games;
  me public.curfew_players;
begin
  g := public.require_live_mode(gid, 'curfew');
  if not uid = any(public.curfew_players_with(gid, 'runner')) then
    select * into me from public.curfew_players where game_id = gid and user_id = uid;
    if me.caught_s is not null then return; end if;    -- a second tap, or a retry on a bad connection
    raise exception 'Only runners can be tagged' using errcode = 'P0001';
  end if;
  if by_user is not null and not by_user = any(public.curfew_players_with(gid, 'hunter')) then
    raise exception 'Pick someone who''s a hunter right now' using errcode = 'P0001';
  end if;

  update public.game_roles set role = 'hunter' where game_id = gid and user_id = uid;
  update public.curfew_players
     set caught_s = public.mode_elapsed(g), caught_by = by_user, out_since_s = null, exposed = false,
         near_since_s = null, near_s = null, unseen_until_s = null
   where game_id = gid and user_id = uid;
  update public.curfew_players set tags = tags + 1 where game_id = gid and user_id = by_user;
  if cardinality(public.curfew_players_with(gid, 'runner')) = 0 then
    perform public.finish_game(gid, public.curfew_end_reason(gid));
  end if;
end $$;

create function public.curfew_undo_tag(gid uuid, uid uuid) returns void
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_variable
declare p public.curfew_players;
begin
  perform public.require_organizer(gid);
  perform public.require_live_mode(gid, 'curfew', false);
  select cp.* into p from public.curfew_players cp
    join public.game_players gp on gp.game_id = cp.game_id and gp.user_id = cp.user_id and gp.status = 'joined'
   where cp.game_id = gid and cp.user_id = uid;
  if p.user_id is null then raise exception 'They''re not in this game' using errcode = 'P0001'; end if;
  if p.caught_s is null then raise exception 'They haven''t been tagged' using errcode = 'P0001'; end if;

  update public.game_roles r set role = 'runner' where r.game_id = gid and r.user_id = uid;
  update public.curfew_players cp set tags = greatest(0, cp.tags - 1) where cp.game_id = gid and cp.user_id = p.caught_by;
  update public.curfew_players cp set caught_s = null, caught_by = null where cp.game_id = gid and cp.user_id = uid;
  perform public.queue_push(gid, 'moment', array[uid], '🏃 You''re a runner again', 'The organizer put your tag back. Stay in the light.');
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
  lit := c.lantern_lit and el < c.lantern_ends_s;

  return jsonb_build_object(
    'me', case when me.user_id is null then null else jsonb_build_object(
      'role', my_role, 'started_as', me.started_as, 'tags', me.tags, 'tagged_at_s', floor(me.caught_s)::int,
      'unseen_until_s', case when me.unseen_until_s > el then ceil(me.unseen_until_s)::int end,
      'outside', me.out_since_s is not null,
      'outside_s', coalesce(floor(greatest(0, el - me.out_since_s)), 0)::int,
      'exposed', me.exposed,
      'lantern_progress_s', case when lit then coalesce(floor(least(10, greatest(0, el - me.near_since_s))), 0)::int else 0 end) end,
    'light', jsonb_build_object(
      'start', jsonb_build_object('lat', g.start_lat, 'lng', g.start_lng, 'radius_m', g.boundary_m),
      'end', jsonb_build_object('lat', c.end_lat, 'lng', c.end_lng, 'radius_m', c.end_radius_m),
      'hold_s', (dur * 0.25)::int, 'shrink_s', (dur * 0.6)::int),
    'lantern', case when lit then jsonb_build_object(
      'n', c.lantern_n, 'lat', c.lantern_lat, 'lng', c.lantern_lng, 'radius_m', 15, 'dwell_s', 10,
      'spots_left', c.lantern_spots, 'lit_at_s', floor(c.lantern_at_s)::int, 'ends_at_s', c.lantern_ends_s::int) end,
    'next_lantern_s', case when c.lantern_n < 3 then (dur * 0.2 * (c.lantern_n + 1))::int end,
    'counts', jsonb_build_object('runners', cardinality(public.curfew_players_with(gid, 'runner')),
                                 'hunters', cardinality(public.curfew_players_with(gid, 'hunter'))),
    'hint', case when sees_hints and c.hint_at_s is not null and el - c.hint_at_s < 60 then jsonb_build_object(
      'lat', c.hint_lat, 'lng', c.hint_lng, 'radius_m', 45, 'at_s', floor(c.hint_at_s)::int) end,
    'next_hint_s', case when (c.hint_n + 1) * every_s < dur then (c.hint_n + 1) * every_s end,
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
         and not exists(select 1 from public.player_positions pp where pp.game_id = gid and pp.user_id = p.user_id)) else '[]'::jsonb end);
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
           cp.caught_s is null as free, coalesce(cp.caught_s, played) as lasted
      from public.curfew_players cp
      join public.game_players p on p.game_id = cp.game_id and p.user_id = cp.user_id and p.status = 'joined'
      join public.game_roles r on r.game_id = cp.game_id and r.user_id = cp.user_id
      join public.profiles pr on pr.id = cp.user_id
     where cp.game_id = gid
  ), ranked as (
    select e.*, rank() over (order by free desc, lasted desc)::int as place, count(*) over (partition by free, lasted) > 1 as shared
      from everyone e where started_as = 'runner'
  ), top as (
    select name, tags, count(*) over () as n, row_number() over (order by name, user_id) as i
      from everyone where tags > 0 and tags = (select max(tags) from everyone)
  )
  select jsonb_build_object(
    'me', (select jsonb_build_object('user_id', e.user_id, 'name', e.name, 'role', e.role, 'started_as', e.started_as, 'tags', e.tags,
                    'tagged_at_s', floor(e.caught_s)::int, 'place', k.place, 'lasted_s', floor(k.lasted)::int,
                    'survived', coalesce(k.free, false), 'shared', coalesce(k.shared, false))
             from everyone e left join ranked k using (user_id) where e.user_id = uid),
    'survivors', (select coalesce(jsonb_agg(jsonb_build_object('user_id', user_id, 'name', name) order by name, user_id), '[]')
                    from ranked where free),
    'runners', (select coalesce(jsonb_agg(jsonb_build_object('user_id', user_id, 'name', name, 'place', place,
                         'lasted_s', floor(lasted)::int, 'survived', free, 'shared', shared) order by place, name, user_id), '[]') from ranked),
    -- Starting hunters, plus runners who tagged someone after they were caught.
    'hunters', (select coalesce(jsonb_agg(jsonb_build_object('user_id', user_id, 'name', name, 'tags', tags, 'started', started_as = 'hunter')
                         order by started_as = 'hunter' desc, tags desc, name, user_id), '[]')
                  from everyone where started_as = 'hunter' or tags > 0),
    'most_tags', (select jsonb_build_object('name', case n when 1 then name when 2 then name || ' and ' || (select name from top where i = 2)
                           else name || ' and ' || n - 1 || ' others' end, 'tags', tags) from top where i = 1))
    into res;
  return res;
end $$;

-- ---------- privileges ----------
-- The curfew_* hooks keep the locked-down privileges migration 16 gave them.
revoke execute on function
  public.curfew_offset(double precision, double precision, double precision, double precision),
  public.curfew_light(public.games, public.curfew_games, double precision),
  public.curfew_players_with(uuid, public.player_role), public.curfew_minutes(double precision),
  public.curfew_tagged(uuid, uuid), public.curfew_undo_tag(uuid, uuid)
from public, anon, authenticated;
grant execute on function public.curfew_tagged(uuid, uuid), public.curfew_undo_tag(uuid, uuid) to authenticated;
