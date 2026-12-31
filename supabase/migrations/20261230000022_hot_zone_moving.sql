-- Hot Zone, rules version 2: 2 or 3 zones are live at a time and move between the organizer's
-- spots, the team that's behind votes on where the next one opens, and when both teams are in
-- a zone they tap for it.
--
-- Words: a "spot" is a place the organizer put on the map (a row in hot_zone_zones). A "zone"
-- is a spot that's live now (the same row with a lane, opened_s and closes_s).
--
-- Every time is in seconds of play (mode_elapsed), so pauses never count.
--
-- Locks. A tick holds games, then hot_zone_games, then every zone row in order, then player
-- rows. A batch of taps never touches games: it holds one zone row, then the tapper's own
-- player row. Both take them in the same order, so they can wait for each other but never
-- deadlock.
--
-- Finished version 1 games keep their rows and their results.

-- ---------- tables ----------
alter table public.hot_zone_zones drop constraint hot_zone_zones_id_check;
alter table public.hot_zone_zones add constraint hot_zone_zones_id_check check (id between 1 and 10);
alter table public.hot_zone_zones
  add column lane int,                          -- 0, 1 or 2 while live, otherwise null
  add column opened_s double precision,
  add column closes_s double precision,         -- the end of the game for the last ones
  add column battle_since double precision,     -- both teams inside since; also set while the bar is being kept
  add column battle_left_s double precision,    -- when one team was first seen gone, while the bar is being kept
  add column battle_push_s double precision,    -- the last "both teams are here" push
  add column meter int not null default 0 check (meter between -100 and 100),  -- -100 Gold, 100 Blue
  add column pool int not null default 0,       -- taps the bar hasn't had room to move for yet
  add column room double precision not null default 0,  -- how far the bar may move right now
  add column tap_s double precision;            -- when room was last worked out

alter table public.hot_zone_players
  add column taps int not null default 0,
  add column tap_s double precision;            -- their last counted batch

alter table public.hot_zone_rounds drop constraint hot_zone_rounds_round_check;
alter table public.hot_zone_rounds add constraint hot_zone_rounds_round_check check (round >= 1);
alter table public.hot_zone_rounds
  add column closing_zone_id int,
  add column votes int;                         -- how many voted; 0 means the spot was random; null in version 1

-- Zones won by tapping since the last tick. The zone's owner changes at once; the tick uses
-- these to give every point before that moment to whoever held it then.
create table public.hot_zone_flips (
  id bigint generated always as identity primary key,
  game_id uuid not null,
  zone_id int not null,
  at_s double precision not null,
  was public.player_role,
  team public.player_role not null,
  user_ids uuid[] not null,                     -- that team's players inside at the time
  foreign key (game_id, zone_id) references public.hot_zone_zones(game_id, id) on delete cascade
);
create index hot_zone_flips_zone_idx on public.hot_zone_flips(game_id, zone_id);
alter table public.hot_zone_flips enable row level security;
revoke all on public.hot_zone_flips from public, anon, authenticated;

-- ---------- setting up ----------
create or replace function public.hot_zone_problem(gid uuid) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  g public.games;
  r int;
  a text;
  b text;
begin
  select * into g from public.games where id = gid;
  r := (g.config->>'zoneRadiusM')::int;
  if (select count(*) from public.hot_zone_zones where game_id = gid) not between 5 and 10 then
    return 'Place 5 to 10 spots first';
  end if;
  select z.name into a from public.hot_zone_zones z
   where z.game_id = gid and public.dist_m(z.lat, z.lng, g.start_lat, g.start_lng) + r > g.boundary_m + 2
   order by z.id limit 1;
  if a is not null then
    return a || ' isn''t fully inside the game area. Move it in or make the area bigger.';
  end if;
  select z.name, y.name into a, b from public.hot_zone_zones z
    join public.hot_zone_zones y on y.game_id = z.game_id and y.id > z.id
   where z.game_id = gid and public.dist_m(z.lat, z.lng, y.lat, y.lng) < 2.5 * r - 2
   order by z.id, y.id limit 1;
  if a is not null then
    return format('%s and %s are too close together. Their centers need to be at least %s feet apart.',
                  a, b, ceil(2.5 * r * 3.28084 / 10)::int * 10);
  end if;
  return null;
end $$;

-- Replaces all the spots. They're numbered 1, 2, 3… in the order given.
create or replace function public.set_zones(gid uuid, p_zones jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  g public.games;
  z jsonb;
  i int := 0;
  nm text;
  problem text;
begin
  g := public.require_organizer(gid);
  if g.mode <> 'hot_zone' then raise exception 'Spots are only for Hot Zone' using errcode = 'P0001'; end if;
  if g.status not in ('DRAFT','LOBBY') then
    raise exception 'Spots are locked once the game starts' using errcode = 'P0001';
  end if;
  if g.start_lat is null or g.start_lng is null then raise exception 'Set the start point first' using errcode = 'P0001'; end if;
  if p_zones is null or jsonb_typeof(p_zones) <> 'array' or jsonb_array_length(p_zones) not between 5 and 10 then
    raise exception 'Pick 5 to 10 spots' using errcode = 'P0001';
  end if;

  delete from public.hot_zone_zones where game_id = gid;
  for z in select value from jsonb_array_elements(p_zones) with ordinality order by ordinality loop
    i := i + 1;
    if jsonb_typeof(z) <> 'object' then raise exception 'Spot % is missing its name or place', i using errcode = 'P0001'; end if;
    nm := regexp_replace(coalesce(z->>'name', ''), '^\s+|\s+$', '', 'g');
    if char_length(nm) not between 1 and 16 then
      raise exception 'Spot names need 1 to 16 characters' using errcode = 'P0001';
    end if;
    if exists(select 1 from public.hot_zone_zones where game_id = gid and lower(name) = lower(nm)) then
      raise exception 'Two spots are called %. Give each its own name.', nm using errcode = 'P0001';
    end if;
    if jsonb_typeof(z->'lat') is distinct from 'number' or jsonb_typeof(z->'lng') is distinct from 'number' then
      raise exception '% needs a place on the map', nm using errcode = 'P0001';
    end if;
    if abs((z->>'lat')::numeric) > 90 or abs((z->>'lng')::numeric) > 180 then
      raise exception '% needs a place on the map', nm using errcode = 'P0001';
    end if;
    insert into public.hot_zone_zones(game_id, id, name, lat, lng)
    values (gid, i, nm, (z->>'lat')::double precision, (z->>'lng')::double precision);
  end loop;

  problem := public.hot_zone_problem(gid);
  if problem is not null then raise exception '%', problem using errcode = 'P0001'; end if;
  perform public.log_action(gid, 'set_zones', jsonb_build_object('zones', i));
end $$;

-- When the nth close of the game happens, or null if it doesn't. Closes are L/k apart and go
-- round the lanes: close n is lane (n - 1) % k. None land in the last 60 s.
create function public.hot_zone_close_at(cfg jsonb, n int) returns double precision
language sql immutable set search_path = '' as $$
  select case when c <= (cfg->>'durationMin')::int * 60 - 60 then c end
    from (select (cfg->>'zoneOpenMin')::int * 60 * n / (cfg->>'zonesLive')::double precision c) x
$$;

create or replace function public.hot_zone_start(gid uuid, n int) returns void
language plpgsql security definer set search_path = '' as $$
declare
  u uuid;
  t text;
  cfg jsonb;
  problem text := public.hot_zone_problem(gid);
begin
  perform public.require_updated_players(gid);
  if problem is not null then raise exception '%', problem using errcode = 'P0001'; end if;

  -- Anyone without a team goes to the smaller one.
  for u in select r.user_id from public.game_roles r join public.game_players p
               on p.game_id = r.game_id and p.user_id = r.user_id and p.status = 'joined'
            where r.game_id = gid and r.role::text not in ('blue','gold') order by random() loop
    update public.game_roles set role = public.smaller_team(gid, u) where game_id = gid and user_id = u;
  end loop;
  foreach t in array array['blue','gold'] loop
    if not exists(select 1 from public.game_roles r join public.game_players p
                      on p.game_id = r.game_id and p.user_id = r.user_id and p.status = 'joined'
                   where r.game_id = gid and r.role::text = t) then
      raise exception '% has no players. Move someone over or shuffle the teams.', initcap(t) using errcode = 'P0001';
    end if;
  end loop;

  delete from public.hot_zone_flips where game_id = gid;
  delete from public.hot_zone_rounds where game_id = gid;
  delete from public.hot_zone_players where game_id = gid;
  delete from public.hot_zone_games where game_id = gid;
  insert into public.hot_zone_games(game_id) values (gid);
  insert into public.hot_zone_players(game_id, user_id)
    select gid, p.user_id from public.game_players p where p.game_id = gid and p.status = 'joined';

  -- The first zones: random spots, one per lane.
  select config into cfg from public.games where id = gid;
  update public.hot_zone_zones z
     set owner = null, taking = null, taking_since = null, battle_since = null, battle_left_s = null, battle_push_s = null,
         meter = 0, pool = 0, room = 0, tap_s = null,
         lane = s.lane, opened_s = case when s.lane is not null then 0 end,
         closes_s = case when s.lane is not null
                         then coalesce(public.hot_zone_close_at(cfg, s.lane + 1), (cfg->>'durationMin')::int * 60) end
    from (select id, case when o <= (cfg->>'zonesLive')::int then o - 1 end lane
            from (select id, row_number() over (order by random())::int o from public.hot_zone_zones where game_id = gid) x) s
   where z.game_id = gid and z.id = s.id;
end $$;

-- ---------- the game ----------
-- Who is standing at which spot, live or not, counting only phones heard from in the last 60 s.
-- Spots never overlap, so nobody is at two.
create or replace function public.hot_zone_inside(gid uuid) returns table(user_id uuid, team public.player_role, zone_id int)
language sql stable security definer set search_path = '' as $$
  select f.user_id, f.role, z.id
    from public.mode_fresh_positions(gid, 60) f
    join public.games g on g.id = gid
    cross join lateral (
      select hz.id, public.dist_m(f.lat, f.lng, hz.lat, hz.lng) d
        from public.hot_zone_zones hz where hz.game_id = gid order by 2 limit 1) z
   where f.role::text in ('blue','gold') and z.d <= (g.config->>'zoneRadiusM')::int
$$;

-- Works the game out from the last tick up to `el`, one event at a time and in order: points
-- every 5 s, takeovers, zones closing and opening, votes opening. However late a tick is,
-- those happen at the moments they should have.
create or replace function public.hot_zone_tick(gid uuid, el double precision) returns void
language plpgsql security definer set search_path = '' as $$
declare
  keep constant int := 10;              -- how long the bar is kept once a team has gone
  st public.hot_zone_games;
  cfg jsonb;
  dur int;
  take int;
  prev double precision;
  gap boolean;                          -- too long since the last tick to say anyone stayed put
  t double precision;                   -- the event being handled
  slot int;                             -- the next 5 s slot to score
  n int := 0;                           -- how many spots; their ids are 1..n
  -- One entry per spot. The first three don't change: its name and who's there now.
  names text[];
  alone text[];                         -- the only team there
  mixed boolean[];
  lanes int[];                          -- null unless live
  opened double precision[];
  closes double precision[];
  owners text[];
  takers text[];                        -- the team that's alone, unless it owns the zone
  since double precision[];
  flips double precision[];             -- when that team takes it, if that has happened by now
  battle double precision[];
  gone double precision[];
  pushed double precision[];
  clear boolean[];                      -- put the bar back in the middle
  live_s double precision[];            -- how long it was live since the last tick
  -- One entry per person standing at a spot.
  who uuid[];
  who_team text[];
  who_spot int[];
  won public.hot_zone_flips[];          -- zones won by tapping since the last tick
  w int := 1;
  z record;
  i int;
  lead text;
  rnd public.hot_zone_rounds;           -- the latest vote
  pick int;
  n_votes int;
  behind public.player_role;
  left_s int;
begin
  select * into st from public.hot_zone_games where game_id = gid for update;
  if not found or el <= st.last_el then return; end if;
  -- Waits for any batch of taps that's being counted, and holds the rest until this is saved.
  perform 1 from public.hot_zone_zones where game_id = gid order by id for update;
  select config into cfg from public.games where id = gid;
  dur := (cfg->>'durationMin')::int * 60;
  take := (cfg->>'takeS')::int;
  prev := coalesce(st.last_el, 0);
  gap := el - prev > 60;

  select array_agg(ins.user_id), array_agg(ins.team::text), array_agg(ins.zone_id) into who, who_team, who_spot
    from public.hot_zone_inside(gid) ins;
  select array_agg(f order by f.at_s, f.id) into won from public.hot_zone_flips f where f.game_id = gid;

  for z in
    select hz.*, coalesce(c.blue, 0) blue, coalesce(c.gold, 0) gold,
           (select f.was::text from public.hot_zone_flips f where f.game_id = gid and f.zone_id = hz.id order by f.at_s, f.id limit 1) was,
           exists(select 1 from public.hot_zone_flips f where f.game_id = gid and f.zone_id = hz.id) flipped
      from public.hot_zone_zones hz
      left join (select u.s, count(*) filter (where u.team = 'blue') blue, count(*) filter (where u.team = 'gold') gold
                   from unnest(who_spot, who_team) u(s, team) group by 1) c on c.s = hz.id
     where hz.game_id = gid order by hz.id
  loop
    n := n + 1;
    names[n] := z.name;
    mixed[n] := z.blue > 0 and z.gold > 0;
    alone[n] := case when z.blue > 0 and z.gold = 0 then 'blue' when z.gold > 0 and z.blue = 0 then 'gold' end;
    lanes[n] := z.lane;
    opened[n] := z.opened_s;
    closes[n] := z.closes_s;
    owners[n] := case when z.flipped then z.was else z.owner::text end;   -- as it was at the last tick
    battle[n] := z.battle_since;
    gone[n] := z.battle_left_s;
    pushed[n] := z.battle_push_s;
    clear[n] := false;
    live_s[n] := 0;
    takers[n] := null; since[n] := null; flips[n] := null;
    if z.lane is null then continue; end if;

    if mixed[n] then
      if battle[n] is null or gap or gone[n] + keep <= el then
        battle[n] := el;
        clear[n] := true;
      end if;
      gone[n] := null;
    else
      if battle[n] is not null then
        if gap then
          battle[n] := null; gone[n] := null; clear[n] := true;
        else
          gone[n] := coalesce(gone[n], el);
        end if;
      end if;
      -- A team left alone after a battle waits until the bar has gone, then its time starts.
      lead := case when alone[n] is distinct from z.owner::text then alone[n] end;
      takers[n] := lead;
      since[n] := case when lead is null then null
                       when lead = z.taking::text and not gap then z.taking_since
                       else greatest(el, gone[n] + keep) end;
      flips[n] := case when since[n] + take <= el then greatest(since[n] + take, prev) end;
      if gone[n] + keep <= el then
        battle[n] := null; gone[n] := null; clear[n] := true;
      end if;
    end if;
  end loop;
  if n = 0 then return; end if;

  select * into rnd from public.hot_zone_rounds where game_id = gid order by round desc limit 1;
  slot := floor(prev / 5)::int + 1;

  loop
    -- least() skips the nulls. The game's last point lands on the final second.
    t := least(slot * 5,
               (select min(f) from unnest(flips) f),
               case when won[w].id is not null then least(greatest(won[w].at_s, prev), el) end,   -- one counted while this tick waited lands on el
               case when rnd.round is not null and rnd.zone_id is null then rnd.closes_s end,
               public.hot_zone_close_at(cfg, coalesce(rnd.round, 0) + 1) - 30);
    exit when t > el;

    -- Points first: they're for the five seconds that just ended.
    if slot * 5 <= t then
      for i in 1..n loop
        if lanes[i] is null then continue; end if;
        if owners[i] = 'blue' then st.blue := st.blue + 1;
        elsif owners[i] = 'gold' then st.gold := st.gold + 1; end if;
      end loop;
      slot := slot + 1;
    end if;

    -- Taken by tapping.
    while won[w].id is not null and least(greatest(won[w].at_s, prev), el) <= t loop
      owners[won[w].zone_id] := won[w].team::text;
      update public.hot_zone_players p set zones_taken = p.zones_taken + 1
       where p.game_id = gid and p.user_id = any(won[w].user_ids);
      w := w + 1;
    end loop;

    -- Taken by being the only team there.
    for i in 1..n loop
      if flips[i] <= t then
        owners[i] := takers[i];
        update public.hot_zone_players p set zones_taken = p.zones_taken + 1
          from unnest(who, who_team, who_spot) u(user_id, team, s)
         where p.game_id = gid and p.user_id = u.user_id and u.s = i and u.team = takers[i];
        takers[i] := null; since[i] := null; flips[i] := null;
      end if;
    end loop;

    -- A zone closes and the next one opens: most votes, ties at random, any spot if nobody voted.
    if rnd.round is not null and rnd.zone_id is null and rnd.closes_s <= t then
      select c.id, c.total into pick, n_votes from (
        select s.id, count(p.user_id) votes, (sum(count(p.user_id)) over ())::int total
          from generate_series(1, n) s(id)
          left join public.hot_zone_ballots b on b.game_id = gid and b.round = rnd.round and b.zone_id = s.id
          left join public.game_players p on p.game_id = b.game_id and p.user_id = b.user_id and p.status = 'joined'
         where lanes[s.id] is null
         group by s.id) c
       order by c.votes desc, random() limit 1;
      i := rnd.closing_zone_id;
      pick := coalesce(pick, i);        -- never happens with 5 spots, but a tick must not get stuck
      live_s[i] := live_s[i] + t - greatest(prev, opened[i]);
      lanes[i] := null; opened[i] := null; closes[i] := null; owners[i] := null;
      takers[i] := null; since[i] := null; flips[i] := null;
      battle[i] := null; gone[i] := null; pushed[i] := null; clear[i] := true;

      lanes[pick] := (rnd.round - 1) % (cfg->>'zonesLive')::int;
      opened[pick] := t;
      closes[pick] := coalesce(public.hot_zone_close_at(cfg, rnd.round + (cfg->>'zonesLive')::int), dur);
      -- People already there start from when they're seen in it, which is now.
      if mixed[pick] then battle[pick] := el;
      else takers[pick] := alone[pick]; since[pick] := case when alone[pick] is not null then el end; end if;
      update public.hot_zone_rounds set zone_id = pick, until_s = closes[pick], votes = coalesce(n_votes, 0)
       where game_id = gid and round = rnd.round returning * into rnd;
    end if;

    -- A vote opens, for the team that's behind at that moment.
    if public.hot_zone_close_at(cfg, coalesce(rnd.round, 0) + 1) - 30 <= t then
      behind := case when st.blue < st.gold then 'blue' when st.gold < st.blue then 'gold'
                     when random() < 0.5 then 'blue' else 'gold' end;
      insert into public.hot_zone_rounds(game_id, round, team, opened_s, closes_s, closing_zone_id)
      values (gid, coalesce(rnd.round, 0) + 1, behind, t, t + 30,
              array_position(lanes, coalesce(rnd.round, 0) % (cfg->>'zonesLive')::int))
      returning * into rnd;
    end if;
  end loop;

  -- Both teams just met here. At most one push a minute for each zone.
  for i in 1..n loop
    if lanes[i] is not null then
      live_s[i] := live_s[i] + el - greatest(prev, opened[i]);
      if mixed[i] and el - battle[i] <= 5 and el < dur and (pushed[i] is null or (battle[i] > pushed[i] and el - pushed[i] >= 60)) then
        pushed[i] := el;
        perform public.queue_push(gid, 'moment', (select array_agg(u.user_id) from unnest(who, who_spot) u(user_id, s) where u.s = i),
          '👆 Both teams are at ' || names[i], 'Open Game Nite and tap.');
      end if;
    end if;
  end loop;

  -- Save it.
  update public.hot_zone_zones hz
     set lane = s.lane, opened_s = s.opened_s, closes_s = s.closes_s,
         owner = s.owner::public.player_role, taking = s.taking::public.player_role, taking_since = s.taking_since,
         battle_since = s.battle_since, battle_left_s = s.battle_left_s, battle_push_s = s.battle_push_s,
         meter = case when s.clear then 0 else hz.meter end, pool = case when s.clear then 0 else hz.pool end,
         room = case when s.clear then 0 else hz.room end, tap_s = case when s.clear then null else hz.tap_s end
    from unnest(lanes, opened, closes, owners, takers, since, battle, gone, pushed, clear)
         with ordinality s(lane, opened_s, closes_s, owner, taking, taking_since, battle_since, battle_left_s, battle_push_s, clear, id)
   where hz.game_id = gid and hz.id = s.id
     and (s.clear or (hz.lane, hz.opened_s, hz.closes_s, hz.owner::text, hz.taking::text, hz.taking_since, hz.battle_since, hz.battle_left_s, hz.battle_push_s)
            is distinct from (s.lane, s.opened_s, s.closes_s, s.owner, s.taking, s.taking_since, s.battle_since, s.battle_left_s, s.battle_push_s));
  if won is not null then delete from public.hot_zone_flips where game_id = gid; end if;
  -- Time in zones counts while you're at the same spot from one tick to the next and it's live.
  update public.hot_zone_players p
     set zone_time_s = p.zone_time_s + case when p.zone_id = x.s and not gap then live_s[x.s] else 0 end,
         zone_id = x.s
    from (select hp.user_id, u.s from public.hot_zone_players hp
            left join unnest(who, who_spot) u(user_id, s) on u.user_id = hp.user_id
           where hp.game_id = gid) x
   where p.game_id = gid and p.user_id = x.user_id
     and (p.zone_id is distinct from x.s or live_s[x.s] > 0);
  update public.hot_zone_games set blue = st.blue, gold = st.gold, last_el = el where game_id = gid;

  -- Pushes, only for what's still news.
  if rnd.round is not null and rnd.zone_id is null then
    left_s := ceil(rnd.closes_s - el)::int;
    if left_s >= 3 and public.claim_game_push(gid, 'zone_vote', rnd.round) then
      perform public.queue_push(gid, 'zone_vote',
        (select coalesce(array_agg(p.user_id), '{}') from public.game_players p join public.game_roles r using (game_id, user_id)
          where p.game_id = gid and p.status = 'joined' and r.role = rnd.team),
        '🗳️ Call the next zone', format('%s is closing. You have %s seconds to vote on where the next zone opens.', names[rnd.closing_zone_id], left_s));
    end if;
  end if;
  select * into rnd from public.hot_zone_rounds where game_id = gid and zone_id is not null order by round desc limit 1;
  if rnd.round is not null and el - rnd.closes_s <= 30 and el < dur and public.claim_game_push(gid, 'moment', rnd.round) then
    left_s := round((rnd.until_s - el) / 60)::int;
    perform public.queue_push(gid, 'moment', public.joined_players(gid), '📍 New zone: ' || names[rnd.zone_id],
      case when rnd.votes > 0 then initcap(rnd.team::text) || ' called it.' else 'Nobody voted, so it was picked at random.' end
      || ' It''s open for ' || case when left_s <= 1 then 'about a minute.' else left_s || ' minutes.' end);
  end if;
end $$;

-- Votes, or changes your vote.
create or replace function public.hot_zone_vote(gid uuid, zone_id int) returns void
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare
  uid uuid := (select auth.uid());
  g public.games;
  rnd public.hot_zone_rounds;
  z public.hot_zone_zones;
begin
  g := public.require_live_mode(gid, 'hot_zone');
  select * into rnd from public.hot_zone_rounds r where r.game_id = g.id order by r.round desc limit 1;
  if rnd.round is null or rnd.zone_id is not null or public.mode_elapsed(g) >= rnd.closes_s then
    raise exception 'There''s no vote right now' using errcode = 'P0001';
  end if;
  if not exists(select 1 from public.game_roles r where r.game_id = g.id and r.user_id = uid and r.role = rnd.team) then
    raise exception 'Only % votes this time', initcap(rnd.team::text) using errcode = 'P0001';
  end if;
  select * into z from public.hot_zone_zones hz where hz.game_id = g.id and hz.id = hot_zone_vote.zone_id;
  if z.id is null then raise exception 'Pick one of the spots in this game' using errcode = 'P0001'; end if;
  if z.lane is not null then raise exception '% is live now. Pick another spot.', z.name using errcode = 'P0001'; end if;
  insert into public.hot_zone_ballots as b (game_id, round, user_id, zone_id) values (g.id, rnd.round, uid, z.id)
    on conflict (game_id, round, user_id) do update set zone_id = excluded.zone_id;
end $$;

-- ---------- tap battles ----------
-- A batch of taps. Counts only while you and someone from the other team are inside a live
-- zone; anything else is counted 0 and is never an error, because it happens all the time
-- (the zone just closed, you stepped out, the game was paused).
--
-- Two limits. Each person: 6 taps for every second of play since their last batch, up to 4 s,
-- so sending a batch twice or a huge number gains nothing. The bar: 10 for every second, up to
-- the 2 s one batch covers. Taps it has no room for wait in `pool`, Blue's against Gold's, so
-- who wins depends on who taps more and not on whose batch arrives first. The pool holds one
-- full bar, and is emptied when the bar reaches an end or nobody has tapped for 4 s.
--
-- Up to 25 phones call this every 2 seconds or so. It doesn't tick and doesn't lock the game,
-- and the zone row is locked only after the slower part (who's inside) is done.
create function public.hot_zone_tap(gid uuid, zone_id int, n int) returns jsonb
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare
  uid uuid := (select auth.uid());
  g public.games;
  z public.hot_zone_zones;
  el double precision;
  blues uuid[];
  golds uuid[];
  is_blue boolean;
  last_s double precision;
  counted int := 0;
  move int;
  side public.player_role;
begin
  if not public.is_game_member(gid) then
    raise exception 'You''re not in this game' using errcode = '42501';
  end if;
  select * into g from public.games where id = gid;
  if g.mode <> 'hot_zone' then raise exception 'That isn''t part of this game' using errcode = 'P0001'; end if;
  select * into z from public.hot_zone_zones hz where hz.game_id = gid and hz.id = hot_zone_tap.zone_id;
  el := public.mode_elapsed(g);
  if g.status = 'ACTIVE' and el >= 0 and z.opened_s <= el and el < z.closes_s then
    -- The latitude check is only there to skip most of the distance math.
    select array_agg(f.user_id) filter (where f.role = 'blue'), array_agg(f.user_id) filter (where f.role = 'gold') into blues, golds
      from public.mode_fresh_positions(gid, 60) f
     where abs(f.lat - z.lat) * 111000 <= (g.config->>'zoneRadiusM')::int
       and public.dist_m(f.lat, f.lng, z.lat, z.lng) <= (g.config->>'zoneRadiusM')::int;
  end if;
  is_blue := uid = any(blues);
  if not coalesce(is_blue, false) and not coalesce(uid = any(golds), false) or blues is null or golds is null then
    return jsonb_build_object('meter', case when z.opened_s <= el and el < z.closes_s then z.meter else 0 end,
                              'counted', 0, 'battle', false, 'owner', z.owner);
  end if;
  is_blue := coalesce(is_blue, false);

  select * into z from public.hot_zone_zones hz where hz.game_id = gid and hz.id = hot_zone_tap.zone_id for update;
  -- It may have closed, or the game ended or paused, while this waited.
  if z.opened_s is null or el < z.opened_s or el >= z.closes_s
     or not exists(select 1 from public.games gm where gm.id = gid and gm.status = 'ACTIVE') then
    return jsonb_build_object('meter', 0, 'counted', 0, 'battle', false, 'owner', z.owner);
  end if;

  if z.battle_since is null or z.battle_left_s + 10 <= el then
    -- No tick has seen both teams here yet, so they met after the last one.
    z.battle_since := greatest(el - 2, z.opened_s, (select h.last_el from public.hot_zone_games h where h.game_id = gid));
    z.meter := 0; z.pool := 0; z.room := 0; z.tap_s := null;
  end if;

  if n > 0 then
    select p.tap_s into last_s from public.hot_zone_players p where p.game_id = gid and p.user_id = uid for update;
    if found then
      counted := least(n, floor(6 * least(greatest(el - greatest(last_s, z.battle_since), 0), 4)))::int;
    end if;
  end if;
  if counted > 0 then
    update public.hot_zone_players p set taps = p.taps + counted, tap_s = el where p.game_id = gid and p.user_id = uid;
    if el - z.tap_s > 4 then z.pool := 0; end if;
    z.room := least(20, z.room + 10 * greatest(el - coalesce(z.tap_s, z.battle_since), 0));
    z.tap_s := greatest(z.tap_s, el);
    z.pool := z.pool + case when is_blue then counted else -counted end;
    move := sign(z.pool) * least(abs(z.pool), floor(z.room));
    move := greatest(-100, least(100, z.meter + move)) - z.meter;
    z.meter := z.meter + move;
    z.room := z.room - abs(move);
    z.pool := greatest(-100, least(100, z.pool - move));
    if abs(z.meter) = 100 then
      z.pool := 0;
      side := case when z.meter > 0 then 'blue' else 'gold' end;
      if z.owner is distinct from side then
        insert into public.hot_zone_flips(game_id, zone_id, at_s, was, team, user_ids)
        values (gid, z.id, el, z.owner, side, case when side = 'blue' then blues else golds end);
        z.owner := side;
      end if;
    end if;
  end if;
  update public.hot_zone_zones hz
     set owner = z.owner, taking = null, taking_since = null, battle_since = z.battle_since, battle_left_s = null,
         meter = z.meter, pool = z.pool, room = z.room, tap_s = z.tap_s
   where hz.game_id = gid and hz.id = z.id;
  return jsonb_build_object('meter', z.meter, 'counted', counted, 'battle', true, 'owner', z.owner);
end $$;

-- ---------- what the app reads ----------
-- A player gets their own team's locations and never the other team's: only that a zone is
-- being taken or fought over, and head counts for the zone they're standing in themselves.
-- Only the team that votes (and an organizer who isn't playing) sees how a vote is going.
create or replace function public.hot_zone_state(gid uuid, uid uuid, playing boolean) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  g public.games;
  st public.hot_zone_games;
  el double precision;
  r int;
  take int;
  my_team public.player_role;
  my_zone int;
  who uuid[];
  who_team text[];
  who_spot int[];
  rnd public.hot_zone_rounds;           -- the latest vote
  last public.hot_zone_rounds;          -- the latest one that opened a zone
  me jsonb;
  vote jsonb;
begin
  select * into g from public.games where id = gid;
  select * into st from public.hot_zone_games where game_id = gid;
  el := public.mode_elapsed(g);
  r := (g.config->>'zoneRadiusM')::int;
  take := (g.config->>'takeS')::int;
  select array_agg(ins.user_id), array_agg(ins.team::text), array_agg(ins.zone_id) into who, who_team, who_spot
    from public.hot_zone_inside(gid) ins join public.hot_zone_zones z on z.game_id = gid and z.id = ins.zone_id and z.lane is not null;

  if playing then
    select gr.role into my_team from public.game_roles gr where gr.game_id = gid and gr.user_id = uid;
    my_zone := who_spot[array_position(who, uid)];
    select jsonb_build_object('team', my_team, 'zone_id', my_zone, 'zones_taken', p.zones_taken,
                              'zone_time_s', round(p.zone_time_s)::int, 'taps', p.taps)
      into me from public.hot_zone_players p where p.game_id = gid and p.user_id = uid;
  end if;

  select * into rnd from public.hot_zone_rounds x where x.game_id = gid order by x.round desc limit 1;
  select * into last from public.hot_zone_rounds x where x.game_id = gid and x.zone_id is not null order by x.round desc limit 1;

  if rnd.round is not null and rnd.zone_id is null and el < rnd.closes_s then
    vote := jsonb_build_object('round', rnd.round, 'team', rnd.team, 'closing_zone_id', rnd.closing_zone_id, 'closes_at_s', rnd.closes_s);
    if not playing or my_team = rnd.team then
      vote := vote || (
        select jsonb_build_object(
          'tally', (select coalesce(jsonb_agg(jsonb_build_object('zone_id', z.id, 'votes', (select count(*) from unnest(b.picks) k where k = z.id)) order by z.id), '[]'::jsonb)
                      from public.hot_zone_zones z where z.game_id = gid and z.lane is null),
          'voted', coalesce(cardinality(b.picks), 0),
          'voters', (select count(*) from public.game_players p join public.game_roles gr using (game_id, user_id)
                      where p.game_id = gid and p.status = 'joined' and gr.role = rnd.team))
          from (select array_agg(x.zone_id) picks from public.hot_zone_ballots x
                  join public.game_players p on p.game_id = gid and p.user_id = x.user_id and p.status = 'joined'
                 where x.game_id = gid and x.round = rnd.round) b);
    end if;
    if playing and my_team = rnd.team then
      vote := vote || jsonb_build_object('my_vote',
        (select b.zone_id from public.hot_zone_ballots b where b.game_id = gid and b.round = rnd.round and b.user_id = uid));
    end if;
  end if;

  return jsonb_build_object(
    'me', me,
    'score', jsonb_build_object('blue', st.blue, 'gold', st.gold),
    'teams', (select jsonb_build_object('blue', count(*) filter (where gr.role = 'blue'), 'gold', count(*) filter (where gr.role = 'gold'))
                from public.game_roles gr join public.game_players p using (game_id, user_id)
               where gr.game_id = gid and p.status = 'joined'),
    'zones', (select coalesce(jsonb_agg(jsonb_build_object(
                'id', z.id, 'name', z.name, 'lat', z.lat, 'lng', z.lng, 'radius_m', r, 'owner', z.owner,
                'taking', case when z.taking_since <= el and not x.fight then z.taking end,
                'taking_s', case when z.taking_since <= el and not x.fight then round(least(el - z.taking_since, take)::numeric, 1) else 0 end,
                'opened_s', z.opened_s, 'closes_s', z.closes_s,
                -- A bar left over from before one team went away is already back in the middle after 10 s.
                'battle', case when x.fight then jsonb_build_object('meter',
                    case when z.battle_since is null or z.battle_left_s + 10 <= el then 0 else z.meter end)
                  -- Everyone else in it just left. Whoever is still there keeps seeing the bar for as long as
                  -- it's kept, and the head counts tell them taps don't count now.
                  when z.id = my_zone and z.battle_since is not null and coalesce(z.battle_left_s + 10 > el, true)
                    then jsonb_build_object('meter', z.meter) end,
                'blue', case when not playing or z.id = my_zone then c.blue end,
                'gold', case when not playing or z.id = my_zone then c.gold end) order by z.id), '[]'::jsonb)
                from public.hot_zone_zones z
                cross join lateral (select count(*) filter (where u.team = 'blue') blue, count(*) filter (where u.team = 'gold') gold
                                      from unnest(who_spot, who_team) u(s, team) where u.s = z.id) c
                -- Not before play begins, when it would only give people away.
                cross join lateral (select el >= 0 and c.blue > 0 and c.gold > 0 fight) x
               where z.game_id = gid and z.lane is not null),
    'spots', (select coalesce(jsonb_agg(jsonb_build_object('id', z.id, 'name', z.name, 'lat', z.lat, 'lng', z.lng) order by z.id), '[]'::jsonb)
                from public.hot_zone_zones z where z.game_id = gid and z.lane is null),
    'vote', vote,
    'next_vote_s', public.hot_zone_close_at(g.config, coalesce(rnd.round, 0) + 1) - 30,
    'last_opened', case when last.round is not null then jsonb_build_object('zone_id', last.zone_id,
       'called_by', case when last.votes > 0 then last.team end, 'opened_s', last.closes_s, 'closed_zone_id', last.closing_zone_id) end,
    'take_s', take,
    'people', (select coalesce(jsonb_agg(jsonb_build_object(
                 'user_id', pp.user_id, 'name', coalesce(pr.display_name, 'Player'), 'lat', pp.lat, 'lng', pp.lng,
                 'group', case when pp.user_id = uid then 'me' else gr.role::text end,
                 'stale', pp.recorded_at <= now() - interval '60 seconds', 'recorded_at', pp.recorded_at) order by pr.display_name, pp.user_id), '[]'::jsonb)
                 from public.player_positions pp
                 join public.game_players p on p.game_id = pp.game_id and p.user_id = pp.user_id and p.status = 'joined'
                 join public.game_roles gr on gr.game_id = pp.game_id and gr.user_id = pp.user_id
                 join public.profiles pr on pr.id = pp.user_id
                where pp.game_id = gid and (not playing or pp.user_id = uid or gr.role = my_team)));
end $$;

-- Ranked by zones you helped take, then by time in zones. Equal on both shares the place.
-- hot_zones lists the zones a team called: not the first ones, and not the ones nobody voted
-- for. Version 1 games didn't record that, so theirs are all listed, as before.
create or replace function public.hot_zone_results(gid uuid, uid uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  with s as (select blue, gold from public.hot_zone_games where game_id = gid),
  ranked as (
    select p.user_id, coalesce(pr.display_name, 'Player') as name, r.role as team, p.zones_taken, round(p.zone_time_s)::int as zone_time_s, p.taps,
           rank() over (order by p.zones_taken desc, round(p.zone_time_s) desc) as place
      from public.hot_zone_players p
      join public.game_players gp on gp.game_id = p.game_id and gp.user_id = p.user_id and gp.status = 'joined'
      join public.game_roles r on r.game_id = p.game_id and r.user_id = p.user_id
      join public.profiles pr on pr.id = p.user_id
     where p.game_id = gid)
  select jsonb_build_object(
    'winner', case when s.blue > s.gold then 'blue' when s.gold > s.blue then 'gold' else 'tie' end,
    'score', jsonb_build_object('blue', s.blue, 'gold', s.gold),
    'me', (select jsonb_build_object('team', m.team, 'zones_taken', m.zones_taken, 'zone_time_s', m.zone_time_s, 'taps', m.taps) from ranked m where m.user_id = uid),
    'players', (select coalesce(jsonb_agg(jsonb_build_object('user_id', x.user_id, 'name', x.name, 'team', x.team, 'zones_taken', x.zones_taken,
                       'zone_time_s', x.zone_time_s, 'taps', x.taps, 'place', x.place) order by x.place, x.name, x.user_id), '[]'::jsonb) from ranked x),
    'hot_zones', (select coalesce(jsonb_agg(jsonb_build_object('zone', z.name, 'called_by', v.team, 'at_s', v.closes_s) order by v.round), '[]'::jsonb)
                    from public.hot_zone_rounds v join public.hot_zone_zones z on z.game_id = v.game_id and z.id = v.zone_id
                   where v.game_id = gid and coalesce(v.votes, 1) > 0))
    from s
$$;

-- ---------- privileges ----------
-- Replaced functions keep the privileges they had.
drop function public.hot_zone_vote_at(int, int);
revoke execute on function public.hot_zone_close_at(jsonb, int), public.hot_zone_tap(uuid, int, int) from public, anon, authenticated;
grant execute on function public.hot_zone_tap(uuid, int, int) to authenticated;
