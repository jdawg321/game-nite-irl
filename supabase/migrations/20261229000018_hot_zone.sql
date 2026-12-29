-- Hot Zone: two teams take zones and hold them for points. This fills in the hooks that
-- migration 16 left as stand-ins, and adds what the organizer and players call.
--
-- Every time below is in seconds of play (mode_elapsed), so pauses never count.
-- In hot_zone_state, until_s, closes_at_s and next_vote_s are moments on that clock, and
-- taking_s is how many seconds of the takeover are done so far.

-- ---------- tables (private: clients only see what the functions return) ----------
create table public.hot_zone_zones (
  game_id uuid not null references public.games(id) on delete cascade,
  id int not null check (id between 1 and 7),
  name text not null check (char_length(name) between 1 and 16),
  lat double precision not null,
  lng double precision not null,
  owner public.player_role check (owner::text in ('blue','gold')),
  taking public.player_role check (taking::text in ('blue','gold')),   -- the other team, while it has more people inside
  taking_since double precision,
  primary key (game_id, id)
);

create table public.hot_zone_games (
  game_id uuid primary key references public.games(id) on delete cascade,
  blue int not null default 0,
  gold int not null default 0,
  last_el double precision            -- how far the game has been worked out
);

create table public.hot_zone_players (
  game_id uuid not null references public.games(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  zone_id int,                        -- where they were at the last tick
  zones_taken int not null default 0,
  zone_time_s double precision not null default 0,
  primary key (game_id, user_id)
);
create index hot_zone_players_user_idx on public.hot_zone_players(user_id);

-- One row per vote. zone_id and until_s are filled in when it closes.
create table public.hot_zone_rounds (
  game_id uuid not null references public.games(id) on delete cascade,
  round int not null check (round between 1 and 3),
  team public.player_role not null check (team::text in ('blue','gold')),
  opened_s double precision not null,
  closes_s double precision not null,
  zone_id int,
  until_s double precision,
  primary key (game_id, round),
  foreign key (game_id, zone_id) references public.hot_zone_zones(game_id, id) on delete cascade
);

create table public.hot_zone_ballots (
  game_id uuid not null,
  round int not null,
  user_id uuid not null references public.profiles(id) on delete cascade,
  zone_id int not null,
  primary key (game_id, round, user_id),
  foreign key (game_id, round) references public.hot_zone_rounds(game_id, round) on delete cascade,
  foreign key (game_id, zone_id) references public.hot_zone_zones(game_id, id) on delete cascade
);
create index hot_zone_ballots_user_idx on public.hot_zone_ballots(user_id);

alter table public.hot_zone_zones enable row level security;
alter table public.hot_zone_games enable row level security;
alter table public.hot_zone_players enable row level security;
alter table public.hot_zone_rounds enable row level security;
alter table public.hot_zone_ballots enable row level security;
revoke all on public.hot_zone_zones, public.hot_zone_games, public.hot_zone_players,
  public.hot_zone_rounds, public.hot_zone_ballots from public, anon, authenticated;

-- ---------- setting up ----------
-- What's wrong with where the zones are, in plain English, or null. The app measures distance
-- slightly differently, so 2 m of slack keeps a zone it allowed from being refused here.
create function public.hot_zone_problem(gid uuid) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  g public.games;
  r int;
  a text;
  b text;
begin
  select * into g from public.games where id = gid;
  r := (g.config->>'zoneRadiusM')::int;
  if (select count(*) from public.hot_zone_zones where game_id = gid) not between 3 and 7 then
    return 'Place 3 to 7 zones first';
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

-- Replaces all the zones. They're numbered 1, 2, 3… in the order given.
create function public.set_zones(gid uuid, p_zones jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  g public.games;
  z jsonb;
  i int := 0;
  nm text;
  problem text;
begin
  g := public.require_organizer(gid);
  if g.mode <> 'hot_zone' then raise exception 'Zones are only for Hot Zone' using errcode = 'P0001'; end if;
  if g.status not in ('DRAFT','LOBBY') then
    raise exception 'Zones are locked once the game starts' using errcode = 'P0001';
  end if;
  if g.start_lat is null or g.start_lng is null then raise exception 'Set the start point first' using errcode = 'P0001'; end if;
  if p_zones is null or jsonb_typeof(p_zones) <> 'array' or jsonb_array_length(p_zones) not between 3 and 7 then
    raise exception 'Pick 3 to 7 zones' using errcode = 'P0001';
  end if;

  delete from public.hot_zone_zones where game_id = gid;
  for z in select value from jsonb_array_elements(p_zones) with ordinality order by ordinality loop
    i := i + 1;
    if jsonb_typeof(z) <> 'object' then raise exception 'Zone % is missing its name or place', i using errcode = 'P0001'; end if;
    nm := regexp_replace(coalesce(z->>'name', ''), '^\s+|\s+$', '', 'g');
    if char_length(nm) not between 1 and 16 then
      raise exception 'Zone names need 1 to 16 characters' using errcode = 'P0001';
    end if;
    if exists(select 1 from public.hot_zone_zones where game_id = gid and lower(name) = lower(nm)) then
      raise exception 'Two zones are called %. Give each its own name.', nm using errcode = 'P0001';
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

create function public.game_zones(gid uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare g public.games;
begin
  select * into g from public.games where id = gid;
  if g.id is null or not (public.is_game_member(gid) or g.organizer_id is not distinct from (select auth.uid())) then
    raise exception 'You''re not in this game' using errcode = '42501';
  end if;
  if g.mode <> 'hot_zone' then return '[]'::jsonb; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', z.id, 'name', z.name, 'lat', z.lat, 'lng', z.lng,
                                                       'radius_m', (g.config->>'zoneRadiusM')::int) order by z.id), '[]'::jsonb)
            from public.hot_zone_zones z where z.game_id = gid);
end $$;

create function public.shuffle_teams(gid uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  g public.games;
  flip int := floor(random() * 2)::int;    -- which team gets the odd player
begin
  g := public.require_organizer(gid);
  if g.mode <> 'hot_zone' then raise exception 'Teams are only for Hot Zone' using errcode = 'P0001'; end if;
  if g.status not in ('DRAFT','LOBBY') then
    raise exception 'Teams are locked once the game starts' using errcode = 'P0001';
  end if;
  update public.game_roles r
     set role = case when (s.n + flip) % 2 = 0 then 'blue' else 'gold' end::public.player_role
    from (select p.user_id, row_number() over (order by random()) n
            from public.game_players p where p.game_id = gid and p.status = 'joined') s
   where r.game_id = gid and r.user_id = s.user_id;
  perform public.log_action(gid, 'shuffle_teams');
end $$;

create or replace function public.hot_zone_start(gid uuid, n int) returns void
language plpgsql security definer set search_path = '' as $$
declare
  u uuid;
  t text;
  problem text := public.hot_zone_problem(gid);
begin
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

  update public.hot_zone_zones set owner = null, taking = null, taking_since = null where game_id = gid;
  delete from public.hot_zone_rounds where game_id = gid;
  delete from public.hot_zone_players where game_id = gid;
  delete from public.hot_zone_games where game_id = gid;
  insert into public.hot_zone_games(game_id) values (gid);
  insert into public.hot_zone_players(game_id, user_id)
    select gid, p.user_id from public.game_players p where p.game_id = gid and p.status = 'joined';
end $$;

-- ---------- the game ----------
-- Who is standing in which zone, counting only phones heard from in the last 60 s.
create function public.hot_zone_inside(gid uuid) returns table(user_id uuid, team public.player_role, zone_id int)
language sql stable security definer set search_path = '' as $$
  select f.user_id, f.role, z.id
    from public.mode_fresh_positions(gid, 60) f
    join public.games g on g.id = gid
    cross join lateral (
      select hz.id, public.dist_m(f.lat, f.lng, hz.lat, hz.lng) d
        from public.hot_zone_zones hz where hz.game_id = gid order by 2 limit 1) z
   where f.role::text in ('blue','gold') and z.d <= (g.config->>'zoneRadiusM')::int
$$;

-- When vote n (1 to 3) opens.
create function public.hot_zone_vote_at(n int, dur int) returns double precision
language sql immutable set search_path = '' as $$
  select dur * (array[50, 70, 85])[n] / 100.0::double precision
$$;

-- Works the game out from the last tick up to `el`, one event at a time and in order: points
-- every 5 s, takeovers, the hot zone ending, votes closing and opening. However late a tick
-- is, the result is the same as if it had been on time.
create or replace function public.hot_zone_tick(gid uuid, el double precision) returns void
language plpgsql security definer set search_path = '' as $$
declare
  st public.hot_zone_games;
  cfg jsonb;
  dur int;
  take int;
  mult int;
  prev double precision;
  gap boolean;                          -- too long since the last tick to say anyone stayed put
  t double precision;                   -- the event being handled
  slot int;                             -- the next 5 s slot to score
  n int;                                -- how many zones; their ids are 1..n
  names text[];
  owners text[];
  takers text[];                        -- the team with more people inside, unless it owns the zone
  since double precision[];
  flips double precision[];             -- when that team takes it, if that has happened by now
  z record;
  i int;
  lead text;
  rnd public.hot_zone_rounds;           -- the latest vote
  hot int;
  hot_until double precision;
  behind public.player_role;
  left_s int;
begin
  select * into st from public.hot_zone_games where game_id = gid for update;
  if not found or el <= st.last_el then return; end if;
  select config into cfg from public.games where id = gid;
  dur := (cfg->>'durationMin')::int * 60;
  take := (cfg->>'takeS')::int;
  mult := (cfg->>'multiplier')::int;
  prev := coalesce(st.last_el, 0);
  gap := el - prev > 60;

  -- Where everyone is now.
  n := 0;
  for z in
    select hz.*, coalesce(c.blue, 0) blue, coalesce(c.gold, 0) gold
      from public.hot_zone_zones hz
      left join (select ins.zone_id, count(*) filter (where ins.team = 'blue') blue, count(*) filter (where ins.team = 'gold') gold
                   from public.hot_zone_inside(gid) ins group by 1) c on c.zone_id = hz.id
     where hz.game_id = gid order by hz.id
  loop
    n := n + 1;
    lead := case when z.blue > z.gold then 'blue' when z.gold > z.blue then 'gold' end;
    if lead = z.owner::text then lead := null; end if;
    names[n] := z.name;
    owners[n] := z.owner::text;
    takers[n] := lead;
    since[n] := case when lead is null then null
                     when lead = z.taking::text and not gap then z.taking_since else el end;
    flips[n] := case when since[n] + take <= el then greatest(since[n] + take, prev) end;
  end loop;

  if n = 0 then return; end if;         -- a vote needs a zone to pick

  select * into rnd from public.hot_zone_rounds where game_id = gid order by round desc limit 1;
  select r.zone_id, r.until_s into hot, hot_until from public.hot_zone_rounds r
   where r.game_id = gid and r.zone_id is not null order by r.round desc limit 1;
  if hot_until <= prev then hot := null; hot_until := null; end if;
  slot := floor(prev / 5)::int + 1;

  loop
    -- least() skips the nulls. The game's last point lands on the final second.
    t := least(slot * 5,
               (select min(f) from unnest(flips) f),
               hot_until,
               case when rnd.round is not null and rnd.zone_id is null then rnd.closes_s end,
               public.hot_zone_vote_at(coalesce(rnd.round, 0) + 1, dur));
    exit when t > el;

    -- Points first: they're for the five seconds that just ended.
    if slot * 5 <= t then
      for i in 1..n loop
        if owners[i] = 'blue' then st.blue := st.blue + case when i = hot then mult else 1 end;
        elsif owners[i] = 'gold' then st.gold := st.gold + case when i = hot then mult else 1 end; end if;
      end loop;
      slot := slot + 1;
    end if;

    for i in 1..n loop
      if flips[i] <= t then
        owners[i] := takers[i];
        update public.hot_zone_players p set zones_taken = p.zones_taken + 1
          from public.hot_zone_inside(gid) ins
         where p.game_id = gid and p.user_id = ins.user_id and ins.zone_id = i and ins.team::text = takers[i];
        takers[i] := null; since[i] := null; flips[i] := null;
      end if;
    end loop;

    if hot_until <= t then hot := null; hot_until := null; end if;

    -- Close the vote: most votes, ties at random, any zone if nobody voted.
    if rnd.round is not null and rnd.zone_id is null and rnd.closes_s <= t then
      select hz.id into hot
        from public.hot_zone_zones hz
        left join (public.hot_zone_ballots b
                   join public.game_players p on p.game_id = b.game_id and p.user_id = b.user_id and p.status = 'joined')
          on b.game_id = gid and b.round = rnd.round and b.zone_id = hz.id
       where hz.game_id = gid
       group by hz.id order by count(b.user_id) desc, random() limit 1;
      hot_until := least(rnd.closes_s + dur * 15 / 100.0::double precision, dur);
      update public.hot_zone_rounds set zone_id = hot, until_s = hot_until
       where game_id = gid and round = rnd.round returning * into rnd;
    end if;

    -- Open the next one, for the team that's behind at that moment. 20 s, or less in a game so
    -- short that the votes would overlap.
    if public.hot_zone_vote_at(coalesce(rnd.round, 0) + 1, dur) <= t then
      behind := case when st.blue < st.gold then 'blue' when st.gold < st.blue then 'gold'
                     when random() < 0.5 then 'blue' else 'gold' end;
      insert into public.hot_zone_rounds(game_id, round, team, opened_s, closes_s)
      values (gid, coalesce(rnd.round, 0) + 1, behind, t, t + least(20, dur * 15 / 100.0::double precision))
      returning * into rnd;
    end if;
  end loop;

  -- Save it.
  for i in 1..n loop
    update public.hot_zone_zones hz
       set owner = owners[i]::public.player_role, taking = takers[i]::public.player_role, taking_since = since[i]
     where hz.game_id = gid and hz.id = i
       and (hz.owner::text, hz.taking::text, hz.taking_since) is distinct from (owners[i], takers[i], since[i]);
  end loop;
  -- Time in zones counts while you're in the same zone from one tick to the next.
  update public.hot_zone_players p
     set zone_time_s = p.zone_time_s + case when p.zone_id = w.zone_id and not gap then el - prev else 0 end,
         zone_id = w.zone_id
    from (select hp.user_id, ins.zone_id from public.hot_zone_players hp
            left join public.hot_zone_inside(gid) ins on ins.user_id = hp.user_id
           where hp.game_id = gid) w
   where p.game_id = gid and p.user_id = w.user_id and (p.zone_id is not null or w.zone_id is not null);
  update public.hot_zone_games set blue = st.blue, gold = st.gold, last_el = el where game_id = gid;

  -- Pushes, only for what's still going on.
  if rnd.round is not null and rnd.zone_id is null then
    left_s := ceil(rnd.closes_s - el)::int;
    if left_s >= 3 and public.claim_game_push(gid, 'zone_vote', rnd.round) then
      perform public.queue_push(gid, 'zone_vote',
        (select coalesce(array_agg(p.user_id), '{}') from public.game_players p join public.game_roles r using (game_id, user_id)
          where p.game_id = gid and p.status = 'joined' and r.role = rnd.team),
        '🗳️ Call the hot zone', format('%s picks the next hot zone. You have %s seconds to vote.', initcap(rnd.team::text), left_s));
    end if;
  end if;
  if hot is not null and hot_until - el >= 10 then
    -- The zone that's hot now may come from an earlier vote than the one that's open.
    select r.round, r.team into i, behind from public.hot_zone_rounds r
     where r.game_id = gid and r.zone_id is not null order by r.round desc limit 1;
    if public.claim_game_push(gid, 'moment', i) then
      left_s := round(hot_until - el)::int;
      perform public.queue_push(gid, 'moment', public.joined_players(gid), '🔥 ' || names[hot] || ' is the hot zone',
        format('%s called it. It scores %s for the next %s.', initcap(behind::text),
          case mult when 2 then 'double' when 3 then 'triple' else mult || ' times as much' end,
          case when left_s < 90 then left_s || ' seconds' else round(left_s / 60.0) || ' minutes' end));
    end if;
  end if;
end $$;

-- Votes, or changes your vote.
create function public.hot_zone_vote(gid uuid, zone_id int) returns void
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare
  uid uuid := (select auth.uid());
  g public.games;
  rnd public.hot_zone_rounds;
begin
  g := public.require_live_mode(gid, 'hot_zone');
  select * into rnd from public.hot_zone_rounds r where r.game_id = g.id order by r.round desc limit 1;
  if rnd.round is null or rnd.zone_id is not null or public.mode_elapsed(g) >= rnd.closes_s then
    raise exception 'There''s no vote right now' using errcode = 'P0001';
  end if;
  if not exists(select 1 from public.game_roles r where r.game_id = g.id and r.user_id = uid and r.role = rnd.team) then
    raise exception 'Only % votes this time', initcap(rnd.team::text) using errcode = 'P0001';
  end if;
  if not exists(select 1 from public.hot_zone_zones z where z.game_id = g.id and z.id = hot_zone_vote.zone_id) then
    raise exception 'Pick one of the zones in this game' using errcode = 'P0001';
  end if;
  insert into public.hot_zone_ballots as b (game_id, round, user_id, zone_id) values (g.id, rnd.round, uid, hot_zone_vote.zone_id)
    on conflict (game_id, round, user_id) do update set zone_id = excluded.zone_id;
end $$;

create or replace function public.hot_zone_end_reason(gid uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case when s.blue > s.gold then format('Blue wins %s to %s', s.blue, s.gold)
              when s.gold > s.blue then format('Gold wins %s to %s', s.gold, s.blue)
              else format('Tied at %s', s.blue) end
    from public.hot_zone_games s where s.game_id = gid
$$;

-- ---------- what the app reads ----------
-- A player gets their own team's locations and never the other team's: only whether a zone is
-- being taken or contested, and head counts for the zone they're standing in themselves.
create or replace function public.hot_zone_state(gid uuid, uid uuid, playing boolean) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  g public.games;
  st public.hot_zone_games;
  el double precision;
  r int;
  take int;
  dur int;
  my_team public.player_role;
  my_zone int;
  hot public.hot_zone_rounds;           -- the vote that made a zone hot
  rnd public.hot_zone_rounds;           -- the latest vote
  me jsonb;
  vote jsonb;
  res jsonb;
begin
  select * into g from public.games where id = gid;
  select * into st from public.hot_zone_games where game_id = gid;
  el := public.mode_elapsed(g);
  r := (g.config->>'zoneRadiusM')::int;
  take := (g.config->>'takeS')::int;
  dur := (g.config->>'durationMin')::int * 60;

  if playing then
    select gr.role into my_team from public.game_roles gr where gr.game_id = gid and gr.user_id = uid;
    select ins.zone_id into my_zone from public.hot_zone_inside(gid) ins where ins.user_id = uid;
    select jsonb_build_object('team', my_team, 'zone_id', my_zone, 'zones_taken', p.zones_taken, 'zone_time_s', round(p.zone_time_s)::int)
      into me from public.hot_zone_players p where p.game_id = gid and p.user_id = uid;
  end if;

  select * into rnd from public.hot_zone_rounds x where x.game_id = gid order by x.round desc limit 1;
  select * into hot from public.hot_zone_rounds x where x.game_id = gid and x.zone_id is not null order by x.round desc limit 1;
  if hot.until_s <= el then hot := null; end if;

  if rnd.round is not null and rnd.zone_id is null and el < rnd.closes_s then
    vote := jsonb_build_object('round', rnd.round, 'team', rnd.team, 'closes_at_s', rnd.closes_s);
    if my_team = rnd.team then
      vote := vote || jsonb_build_object(
        'my_vote', (select b.zone_id from public.hot_zone_ballots b where b.game_id = gid and b.round = rnd.round and b.user_id = uid),
        'tally', (select jsonb_agg(jsonb_build_object('zone_id', c.id, 'votes', c.votes) order by c.id)
                    from (select z.id, count(p.user_id) votes from public.hot_zone_zones z
                            left join public.hot_zone_ballots b on b.game_id = gid and b.round = rnd.round and b.zone_id = z.id
                            left join public.game_players p on p.game_id = gid and p.user_id = b.user_id and p.status = 'joined'
                           where z.game_id = gid group by z.id) c));
    end if;
  end if;

  res := jsonb_build_object(
    'me', me,
    'score', jsonb_build_object('blue', st.blue, 'gold', st.gold),
    'teams', (select jsonb_build_object('blue', count(*) filter (where gr.role = 'blue'), 'gold', count(*) filter (where gr.role = 'gold'))
                from public.game_roles gr join public.game_players p using (game_id, user_id)
               where gr.game_id = gid and p.status = 'joined'),
    'zones', (select coalesce(jsonb_agg(jsonb_build_object(
                'id', z.id, 'name', z.name, 'lat', z.lat, 'lng', z.lng, 'radius_m', r,
                'owner', z.owner, 'taking', z.taking,
                'taking_s', case when z.taking is null then 0 else round(least(greatest(el - z.taking_since, 0), take)::numeric, 1) end,
                -- Both teams have someone inside. Not before play begins, when it would only give people away.
                'contested', el >= 0 and coalesce(c.blue, 0) > 0 and coalesce(c.gold, 0) > 0,
                'hot', z.id is not distinct from hot.zone_id,
                'blue', case when not playing or z.id = my_zone then coalesce(c.blue, 0) end,
                'gold', case when not playing or z.id = my_zone then coalesce(c.gold, 0) end) order by z.id), '[]'::jsonb)
                from public.hot_zone_zones z
                left join (select ins.zone_id, count(*) filter (where ins.team = 'blue') blue, count(*) filter (where ins.team = 'gold') gold
                             from public.hot_zone_inside(gid) ins group by 1) c on c.zone_id = z.id
               where z.game_id = gid),
    'hot', case when hot.zone_id is not null then
             jsonb_build_object('zone_id', hot.zone_id, 'called_by', hot.team, 'until_s', hot.until_s) end,
    'next_vote_s', public.hot_zone_vote_at(coalesce(rnd.round, 0) + 1, dur),
    'vote', vote,
    'people', (select coalesce(jsonb_agg(jsonb_build_object(
                 'user_id', pp.user_id, 'name', coalesce(pr.display_name, 'Player'), 'lat', pp.lat, 'lng', pp.lng,
                 'group', case when pp.user_id = uid then 'me' else gr.role::text end,
                 'stale', pp.recorded_at <= now() - interval '60 seconds', 'recorded_at', pp.recorded_at) order by pr.display_name, pp.user_id), '[]'::jsonb)
                 from public.player_positions pp
                 join public.game_players p on p.game_id = pp.game_id and p.user_id = pp.user_id and p.status = 'joined'
                 join public.game_roles gr on gr.game_id = pp.game_id and gr.user_id = pp.user_id
                 join public.profiles pr on pr.id = pp.user_id
                where pp.game_id = gid and (not playing or pp.user_id = uid or gr.role = my_team)));
  return res;
end $$;

-- Ranked by zones you helped take, then by time in zones. Equal on both shares the place.
create or replace function public.hot_zone_results(gid uuid, uid uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  with s as (select blue, gold from public.hot_zone_games where game_id = gid),
  ranked as (
    select p.user_id, coalesce(pr.display_name, 'Player') as name, r.role as team, p.zones_taken, round(p.zone_time_s)::int as zone_time_s,
           rank() over (order by p.zones_taken desc, round(p.zone_time_s) desc) as place
      from public.hot_zone_players p
      join public.game_players gp on gp.game_id = p.game_id and gp.user_id = p.user_id and gp.status = 'joined'
      join public.game_roles r on r.game_id = p.game_id and r.user_id = p.user_id
      join public.profiles pr on pr.id = p.user_id
     where p.game_id = gid)
  select jsonb_build_object(
    'winner', case when s.blue > s.gold then 'blue' when s.gold > s.blue then 'gold' else 'tie' end,
    'score', jsonb_build_object('blue', s.blue, 'gold', s.gold),
    'me', (select jsonb_build_object('team', m.team, 'zones_taken', m.zones_taken, 'zone_time_s', m.zone_time_s) from ranked m where m.user_id = uid),
    'players', (select coalesce(jsonb_agg(jsonb_build_object('user_id', x.user_id, 'name', x.name, 'team', x.team, 'zones_taken', x.zones_taken,
                       'zone_time_s', x.zone_time_s, 'place', x.place) order by x.place, x.name, x.user_id), '[]'::jsonb) from ranked x),
    'hot_zones', (select coalesce(jsonb_agg(jsonb_build_object('zone', z.name, 'called_by', v.team, 'at_s', v.closes_s) order by v.round), '[]'::jsonb)
                    from public.hot_zone_rounds v join public.hot_zone_zones z on z.game_id = v.game_id and z.id = v.zone_id
                   where v.game_id = gid))
    from s
$$;

-- ---------- privileges ----------
revoke execute on function
  public.hot_zone_problem(uuid), public.set_zones(uuid, jsonb), public.game_zones(uuid), public.shuffle_teams(uuid),
  public.hot_zone_inside(uuid), public.hot_zone_vote_at(int, int), public.hot_zone_vote(uuid, int),
  public.hot_zone_start(uuid, int), public.hot_zone_tick(uuid, double precision), public.hot_zone_end_reason(uuid),
  public.hot_zone_state(uuid, uuid, boolean), public.hot_zone_results(uuid, uuid)
from public, anon, authenticated;
grant execute on function
  public.set_zones(uuid, jsonb), public.game_zones(uuid), public.shuffle_teams(uuid), public.hot_zone_vote(uuid, int)
to authenticated;
