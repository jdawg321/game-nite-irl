-- Hot Zone's rules, in a rolled-back transaction (nothing is sent). Player 1 organizes and
-- watches, 2 to 7 play, 8 is an outsider, 9 is another organizer.
begin;
create temp table out(at timestamptz default clock_timestamp(), check_name text, result text) on commit drop;
grant all on out to authenticated;
create temp table ids(k text primary key, v uuid) on commit drop;
grant all on ids to authenticated;
create function pg_temp.ok(name text, cond boolean) returns void language sql as $$
  insert into out(check_name, result) values (name, case when coalesce(cond, false) then 'PASS' else 'FAIL' end) $$;
create function pg_temp.as_user(n int) returns void language sql as $$
  select set_config('request.jwt.claims',
    format('{"sub":"00000000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true); $$;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('00000000-0000-0000-0000-00000000000' || n)::uuid $$;
create function pg_temp.id(name text) returns uuid language sql as $$ select v from ids where k = name $$;
-- Passes only when q fails with a message like `want`.
create function pg_temp.fails(name text, q text, want text) returns void language plpgsql as $$
begin
  execute q;
  insert into out(check_name, result) values (name, 'FAIL: it was allowed');
exception when others then
  insert into out(check_name, result) values (name, case when sqlerrm like want then 'PASS' else 'FAIL: ' || sqlerrm end);
end $$;
-- Moves a started game's clock so that `el` seconds of play have passed, ready to tick.
-- now() stands still inside a transaction, so the once-a-second limit has to be cleared too.
create function pg_temp.play_to(gid uuid, el double precision) returns void language plpgsql as $$
declare d int;
begin
  select (config->>'durationMin')::int * 60 into d from public.games where id = gid;
  update public.games set started_at = now() - interval '1 hour', status = 'ACTIVE', paused_at = null,
         seek_starts_at = now() - make_interval(secs => el), ends_at = now() + make_interval(secs => d - el)
   where id = gid;
  delete from public.mode_ticks where game_id = gid;
end $$;
-- Everything here shares one created_at, and rows aren't always stored in the order they were added.
alter table public.push_outbox add column added bigserial;
create function pg_temp.last(kind_ text) returns public.push_outbox language sql as $$
  select * from public.push_outbox where kind = kind_ order by added desc limit 1 $$;

insert into auth.users(id, instance_id, aud, role, email)
select pg_temp.u(i), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 't' || i || '@test.local'
  from generate_series(1, 9) i;
update public.profiles set display_name = 'Player ' || right(id::text, 1), age_ok = true, rules_ack_at = now()
 where id::text like '00000000-0000-0000-0000-00000000000_';
update public.profiles set is_organizer = true where id in (pg_temp.u(1), pg_temp.u(9));
insert into public.push_devices(token, user_id, env)
select repeat(lpad(i::text, 2, '0'), 32), pg_temp.u(i), 'production' from generate_series(1, 9) i;
create function pg_temp.fast(gid uuid, el double precision) returns void language plpgsql as $$
begin perform pg_temp.play_to(gid, el); perform public.tick_game(gid); end $$;
-- Puts player n in the middle of zone z (0 = far from every zone), `off` metres north of it.
create function pg_temp.stand(gid uuid, n int, z int, age_s int default 0, acc double precision default 6, off double precision default 0)
returns void language sql as $$
  insert into public.player_positions(game_id, user_id, lat, lng, accuracy_m, recorded_at)
  select gid, pg_temp.u(n), coalesce(hz.lat, 40.2) + off / 111195, coalesce(hz.lng, -111.6585), acc, now() - make_interval(secs => age_s)
    from (select 1) one left join public.hot_zone_zones hz on hz.game_id = gid and hz.id = z
  on conflict (game_id, user_id) do update set lat = excluded.lat, lng = excluded.lng, accuracy_m = excluded.accuracy_m, recorded_at = excluded.recorded_at $$;
create function pg_temp.zone(gid uuid, z int) returns public.hot_zone_zones language sql as $$
  select * from public.hot_zone_zones where game_id = gid and id = z $$;
create function pg_temp.score(gid uuid) returns text language sql as $$
  select blue || '-' || gold from public.hot_zone_games where game_id = gid $$;
-- mode_state as player n sees it.
create function pg_temp.st(gid uuid, n int) returns jsonb language plpgsql as $$
begin perform pg_temp.as_user(n); return public.mode_state(gid); end $$;
create function pg_temp.res(gid uuid, n int) returns jsonb language plpgsql as $$
begin perform pg_temp.as_user(n); return public.mode_results(gid); end $$;
-- A pause of `mins` minutes that has just ended. Time stands still in a transaction, so the
-- pause is made by moving everything else back. Phones that go on reporting stay fresh.
create function pg_temp.paused_for(gid uuid, mins int, phones_report boolean default true) returns void language plpgsql as $$
declare gap interval := make_interval(mins => mins);
begin
  perform pg_temp.as_user(1);
  perform public.pause_game(gid, 'Break');
  update public.games set paused_at = paused_at - gap, ends_at = ends_at - gap, seek_starts_at = seek_starts_at - gap where id = gid;
  if not phones_report then update public.player_positions set recorded_at = recorded_at - gap where game_id = gid; end if;
  perform public.tick_game(gid);
  perform public.resume_game(gid);
  delete from public.mode_ticks where game_id = gid;
end $$;
-- `n` spots around the start point, 20 m wide, `spread` metres out. 9 to 11 are twice as far.
create function pg_temp.spots(n int, spread double precision default 100) returns jsonb language sql as $$
  select jsonb_agg(jsonb_build_object('name', (array['Bridge','Oak','Slide','Pond','Field','Gate','Steps','Hill','Court','Arch','Extra'])[i],
      'lat', 40.2338 + spread / 111195 * (array[0,1,-1,0,0,0.7,-0.7,0.7,2,-2,0])[i],
      'lng', -111.6585 + spread / (111195 * cos(radians(40.2338))) * (array[0,0,0,1,-1,0.7,-0.7,-0.7,0,0,2])[i]) order by i)
    from generate_series(1, n) i $$;
-- A game in the lobby with players 2..7: evens on Blue, odds on Gold.
create function pg_temp.new_game(k_ text, cfg jsonb default '{}', zones int default 5) returns uuid language plpgsql as $$
declare gid uuid; i int;
begin
  perform pg_temp.as_user(1);
  gid := public.create_game('Zone Night ' || k_, 'instant', null, 'Provo', '{"rules":2,"minPlayers":2}'::jsonb || cfg, 'hot_zone');
  insert into ids values (k_, gid);
  perform public.set_start_point(gid, 40.2338, -111.6585, 230);
  perform public.set_zones(gid, pg_temp.spots(zones));
  for i in 2..7 loop
    perform pg_temp.as_user(i);
    perform public.join_game((select join_code from public.games where id = gid), array['hot_zone2']);
  end loop;
  perform pg_temp.as_user(1);
  for i in 2..7 loop
    perform public.set_player_role(gid, pg_temp.u(i), case when i % 2 = 0 then 'blue' else 'gold' end::public.player_role);
  end loop;
  perform public.open_lobby(gid);
  return gid;
end $$;
create function pg_temp.live(k_ text, cfg jsonb default '{}', zones int default 5) returns uuid language plpgsql as $$
declare gid uuid := pg_temp.new_game(k_, cfg, zones); i int;
begin
  perform public.start_game(gid);
  for i in 2..7 loop perform pg_temp.stand(gid, i, 0); end loop;
  perform pg_temp.fast(gid, 0);
  return gid;
end $$;

-- Which spots are live, lane by lane, instead of the random ones.
create function pg_temp.put(gid uuid, spots int[]) returns void language plpgsql as $$
declare old record; i int;
begin
  create temp table if not exists was on commit drop as select * from public.hot_zone_zones limit 0;
  delete from was; insert into was select * from public.hot_zone_zones where game_id = gid and lane is not null;
  update public.hot_zone_zones set lane = null, opened_s = null, closes_s = null, owner = null, taking = null, taking_since = null where game_id = gid;
  for old in select * from was loop
    update public.hot_zone_zones set lane = old.lane, opened_s = old.opened_s, closes_s = old.closes_s where game_id = gid and id = spots[old.lane + 1];
  end loop;
end $$;
create function pg_temp.tap(gid uuid, p int, z int, taps int) returns jsonb language plpgsql as $$
begin perform pg_temp.as_user(p); return public.hot_zone_tap(gid, z, taps); end $$;
-- The live zone with this id, as player n sees it.
create function pg_temp.sz1(gid uuid, p int, z int) returns jsonb language sql as $$
  select x from jsonb_array_elements(pg_temp.st(gid, p)->'zones') x where (x->>'id')::int = z $$;

-- ---------- zones ----------
set local role authenticated;
select pg_temp.as_user(1);
insert into ids values ('s', public.create_game('Setup Night', 'instant', null, 'Provo', '{"rules":2,"minPlayers":2}', 'hot_zone'));
insert into ids values ('sard', public.create_game('Fish Night', 'instant', null, 'Provo'));
create function pg_temp.sz(z jsonb, k_ text default 's') returns text language sql as $$
  select format('select public.set_zones(%L, %L::jsonb)', pg_temp.id(k_), z) $$;
select pg_temp.fails('zones: need the start point first', pg_temp.sz(pg_temp.spots(5)), 'Set the start point first');
select public.set_start_point(pg_temp.id('s'), 40.2338, -111.6585, 230);
select pg_temp.fails('zones: not for Sardines', pg_temp.sz(pg_temp.spots(5), 'sard'), 'Spots are only for Hot Zone');
select pg_temp.fails('teams: not for Sardines', format('select public.shuffle_teams(%L)', pg_temp.id('sard')), 'Teams are only for Hot Zone');
select pg_temp.ok('zones: none for Sardines', public.game_zones(pg_temp.id('sard')) = '[]');
select pg_temp.fails('zones: four is too few', pg_temp.sz(pg_temp.spots(4)), 'Pick 5 to 10 spots');
select pg_temp.fails('zones: eleven is too many', pg_temp.sz(pg_temp.spots(11)), 'Pick 5 to 10 spots');
select pg_temp.fails('zones: not a list', pg_temp.sz('{"a":1}'), 'Pick 5 to 10 spots');
select pg_temp.fails('zones: nothing sent', format('select public.set_zones(%L, null)', pg_temp.id('s')), 'Pick 5 to 10 spots');
select pg_temp.fails('zones: odd entries', pg_temp.sz('[1,2,3,4,5]'), 'Spot 1 is missing%');
select pg_temp.fails('zones: a blank name', pg_temp.sz(jsonb_set(pg_temp.spots(5), '{1,name}', '"  "')), 'Spot names need 1 to 16%');
select pg_temp.fails('zones: a 17-character name', pg_temp.sz(jsonb_set(pg_temp.spots(5), '{1,name}', '"12345678901234567"')), 'Spot names need 1 to 16%');
select pg_temp.fails('zones: the same name twice', pg_temp.sz(jsonb_set(pg_temp.spots(5), '{1,name}', '" bridge "')), 'Two spots are called bridge%');
select pg_temp.fails('zones: no place', pg_temp.sz(pg_temp.spots(5) #- '{2,lat}'), 'Slide needs a place%');
select pg_temp.fails('zones: a place as text', pg_temp.sz(jsonb_set(pg_temp.spots(5), '{2,lat}', '"40"')), 'Slide needs a place%');
select pg_temp.fails('zones: off the earth', pg_temp.sz(jsonb_set(pg_temp.spots(5), '{2,lat}', '1e400')), 'Slide needs a place%');
select pg_temp.fails('zones: partly outside the area', pg_temp.sz(pg_temp.spots(5, 215)), 'Oak isn''t fully inside%');
select pg_temp.fails('zones: too close together', pg_temp.sz(pg_temp.spots(5, 45)), 'Bridge and Oak are too close together. Their centers need to be at least 170 feet apart.');
select pg_temp.ok('zones: nothing was saved by a refused list', public.game_zones(pg_temp.id('s')) = '[]');
select public.set_zones(pg_temp.id('s'), pg_temp.spots(5, 210));
select public.set_zones(pg_temp.id('s'), pg_temp.spots(5, 50));
select public.set_zones(pg_temp.id('s'), pg_temp.spots(10));
select public.set_zones(pg_temp.id('s'), jsonb_set(pg_temp.spots(5), '{0,name}', '" Old bridge "'));
select pg_temp.ok('zones: saving again replaces them, numbered in order, names tidied',
  (select jsonb_array_length(z) = 5 and z->0->>'name' = 'Old bridge' and (z->0->>'id')::int = 1 and (z->2->>'id')::int = 3
     and (z->1->>'radius_m')::int = 20 and (z->0->>'lat')::float8 = 40.2338 from (select public.game_zones(pg_temp.id('s')) z) x));
select pg_temp.as_user(9);
select pg_temp.fails('zones: another organizer can''t set them', pg_temp.sz(pg_temp.spots(5)), 'Only this game''s organizer%');
select pg_temp.fails('zones: another organizer can''t read them', format('select public.game_zones(%L)', pg_temp.id('s')), 'You''re not in this game');
select pg_temp.fails('teams: another organizer can''t shuffle', format('select public.shuffle_teams(%L)', pg_temp.id('s')), 'Only this game''s organizer%');

-- ---------- teams and starting ----------
do $$ declare i int; begin
  for i in 2..6 loop
    perform pg_temp.as_user(i);
    perform public.join_game((select join_code from public.games where id = pg_temp.id('s')), array['hot_zone2']);
  end loop;
end $$;
select pg_temp.ok('zones: a player can read them', jsonb_array_length(public.game_zones(pg_temp.id('s'))) = 5);
select pg_temp.fails('zones: a player can''t set them', pg_temp.sz(pg_temp.spots(5)), 'Only this game''s organizer%');
select pg_temp.fails('teams: a player can''t shuffle', format('select public.shuffle_teams(%L)', pg_temp.id('s')), 'Only this game''s organizer%');
select pg_temp.fails('teams: a player can''t switch sides alone', format('select public.set_player_role(%L, %L, ''gold'')', pg_temp.id('s'), pg_temp.u(6)), 'Only this game''s organizer%');
reset role;
select pg_temp.ok('teams: five people join into three and two',
  (select abs(count(*) filter (where role = 'blue') - count(*) filter (where role = 'gold')) = 1 and count(*) filter (where role = 'pending') = 0
     from public.game_roles where game_id = pg_temp.id('s')));
do $$ declare i int; even boolean := true; seen text[] := '{}'; begin
  perform pg_temp.as_user(1);
  for i in 1..40 loop
    perform public.shuffle_teams(pg_temp.id('s'));
    even := even and (select abs(count(*) filter (where role = 'blue') - count(*) filter (where role = 'gold')) = 1 from public.game_roles where game_id = pg_temp.id('s'));
    seen := seen || (select string_agg(left(role::text, 1), '' order by user_id) from public.game_roles where game_id = pg_temp.id('s'));
  end loop;
  perform pg_temp.ok('shuffle: always even', even);
  perform pg_temp.ok('shuffle: random, and either team can get the extra player', (select count(distinct s) > 5
    and bool_or(length(replace(s, 'g', '')) = 3) and bool_or(length(replace(s, 'g', '')) = 2) from unnest(seen) s));
end $$;
update public.game_players set status = 'left' where game_id = pg_temp.id('s') and user_id = pg_temp.u(6);
update public.game_roles set role = 'pending' where game_id = pg_temp.id('s') and user_id = pg_temp.u(6);
select public.shuffle_teams(pg_temp.id('s'));
select pg_temp.ok('shuffle: leaves out people who left', (select count(*) filter (where role = 'blue') = 2 and count(*) filter (where role = 'gold') = 2
  from public.game_roles where game_id = pg_temp.id('s')));

set local role authenticated;
select pg_temp.as_user(1);
select public.open_lobby(pg_temp.id('s'));
create function pg_temp.go(k_ text default 's') returns text language sql as $$ select format('select public.start_game(%L)', pg_temp.id(k_)) $$;
select public.set_start_point(pg_temp.id('s'), 40.2338, -111.6585, 110);
select pg_temp.fails('start: refused after the area shrank past a zone', pg_temp.go(), 'Oak isn''t fully inside%');
select public.set_start_point(pg_temp.id('s'), 40.25, -111.6585, 230);
select pg_temp.fails('start: refused after the start point moved', pg_temp.go(), 'Old bridge isn''t fully inside%');
select public.set_start_point(pg_temp.id('s'), 40.2338, -111.6585, 230);
select public.update_game_config(pg_temp.id('s'), '{"zoneRadiusM":45}');
select pg_temp.fails('start: refused after the zones grew into each other', pg_temp.go(), 'Old bridge and Oak are too close%');
select public.update_game_config(pg_temp.id('s'), '{"zoneRadiusM":20}');
select public.set_player_role(pg_temp.id('s'), pg_temp.u(i), 'blue') from generate_series(2, 5) i;
select pg_temp.fails('start: refused with an empty team', pg_temp.go(), 'Gold has no players%');
select public.set_player_role(pg_temp.id('s'), pg_temp.u(4), 'pending');
select public.set_player_role(pg_temp.id('s'), pg_temp.u(5), 'pending');
select public.start_game(pg_temp.id('s'));
reset role;
select pg_temp.ok('start: people without a team go to the smaller one', (select count(*) filter (where role = 'blue') = 2 and count(*) filter (where role = 'gold') = 2
  from public.game_roles where game_id = pg_temp.id('s')));
select pg_temp.as_user(1);
select pg_temp.fails('zones: locked once it starts', pg_temp.sz(pg_temp.spots(5)), 'Spots are locked%');
select pg_temp.fails('teams: locked once it starts', format('select public.shuffle_teams(%L)', pg_temp.id('s')), 'Teams are locked%');
insert into ids values ('none', public.create_game('No Zones', 'instant', null, '', '{"rules":2,"minPlayers":2}', 'hot_zone'));
insert into public.game_players(game_id, user_id) select pg_temp.id('none'), pg_temp.u(i) from generate_series(2, 3) i;
insert into public.game_roles(game_id, user_id) select pg_temp.id('none'), pg_temp.u(i) from generate_series(2, 3) i;
select public.set_start_point(pg_temp.id('none'), 40.2338, -111.6585, 230);
select public.open_lobby(pg_temp.id('none'));
select pg_temp.fails('start: refused without zones', pg_temp.go('none'), 'Place 5 to 10 spots first');

-- During the countdown.
select pg_temp.stand(pg_temp.id('s'), i, (select id from public.hot_zone_zones where game_id = pg_temp.id('s') and lane = 0)) from generate_series(2, 5) i;
select pg_temp.ok('countdown: zones and teams, no score, and nothing about the other team',
  (select s->>'phase' = 'countdown' and s->'score' = '{"blue":0,"gold":0}' and s->'teams' = '{"blue":2,"gold":2}' and jsonb_array_length(s->'zones') = 2 and jsonb_array_length(s->'spots') = 3
     and jsonb_array_length(s->'people') = 2 and not s->'zones' @> '[{"battle":{}}]' and not s->'zones' @> '[{"taking":"gold"}]' and s->'vote' = 'null' and s->'last_opened' = 'null'
     and (s->>'take_s')::int = 10 from (select pg_temp.st(pg_temp.id('s'), 2) s) x));

-- ---------- being the only team there ----------
-- Zones stay 10 minutes here, so the first close (300 s) is out of the way.
select pg_temp.live('a', '{"takeS":20,"zoneOpenMin":10}');
select pg_temp.put(pg_temp.id('a'), array[1, 2]);
select pg_temp.stand(pg_temp.id('a'), 2, 1); select pg_temp.stand(pg_temp.id('a'), 4, 3);
select pg_temp.fast(pg_temp.id('a'), 10);
select pg_temp.ok('take: the timer starts when they''re seen there', (select owner is null and taking = 'blue' and taking_since = 10 from pg_temp.zone(pg_temp.id('a'), 1)));
select pg_temp.fast(pg_temp.id('a'), 29);
select pg_temp.ok('take: not yet at 19 s', (select owner is null from pg_temp.zone(pg_temp.id('a'), 1)));
select pg_temp.ok('take: progress is sent', (select (z->>'taking_s')::numeric = 19 and z->>'taking' = 'blue' and z->>'owner' is null from (select pg_temp.sz1(pg_temp.id('a'), 3, 1) z) x));
select pg_temp.fast(pg_temp.id('a'), 30);
select pg_temp.ok('take: taken at 20 s', (select owner = 'blue' and taking is null and taking_since is null from pg_temp.zone(pg_temp.id('a'), 1)));
select pg_temp.ok('take: a spot that isn''t live can''t be taken', (select owner is null and taking is null from pg_temp.zone(pg_temp.id('a'), 3)));
select pg_temp.ok('points: the five seconds before a zone is taken don''t count', pg_temp.score(pg_temp.id('a')) = '0-0');
select pg_temp.fast(pg_temp.id('a'), 34.9);
select pg_temp.ok('points: nothing before the slot ends', pg_temp.score(pg_temp.id('a')) = '0-0');
select pg_temp.fast(pg_temp.id('a'), 35.1);
select pg_temp.ok('points: 1 per 5 s', pg_temp.score(pg_temp.id('a')) = '1-0');
select pg_temp.fast(pg_temp.id('a'), 35.1);
select pg_temp.ok('points: ticking twice at the same moment adds nothing', pg_temp.score(pg_temp.id('a')) = '1-0');
select pg_temp.stand(pg_temp.id('a'), 2, 0);
select pg_temp.fast(pg_temp.id('a'), 52);
select pg_temp.ok('points: a zone keeps scoring after you walk off', pg_temp.score(pg_temp.id('a')) = '4-0');
select pg_temp.stand(pg_temp.id('a'), 3, 1); select pg_temp.stand(pg_temp.id('a'), 5, 1);
select pg_temp.fast(pg_temp.id('a'), 60); select pg_temp.fast(pg_temp.id('a'), 79);
select pg_temp.ok('take: the other team''s zone, not yet', (select owner = 'blue' and taking = 'gold' and taking_since = 60 from pg_temp.zone(pg_temp.id('a'), 1)));
select pg_temp.fast(pg_temp.id('a'), 80);
select pg_temp.ok('take: standing alone takes it from the other team', (select owner = 'gold' from pg_temp.zone(pg_temp.id('a'), 1)));
select pg_temp.ok('zones taken: only for people who were there, on the team that took it',
  (select string_agg(right(user_id::text, 1) || ':' || zones_taken, ' ' order by user_id) = '2:1 3:1 4:0 5:1 6:0 7:0' from public.hot_zone_players where game_id = pg_temp.id('a')));
-- The timer belongs to one team.
select pg_temp.stand(pg_temp.id('a'), 2, 2);
select pg_temp.fast(pg_temp.id('a'), 105);
select pg_temp.stand(pg_temp.id('a'), 2, 0); select pg_temp.stand(pg_temp.id('a'), 3, 2);
select pg_temp.fast(pg_temp.id('a'), 120);
select pg_temp.ok('take: the other team arriving alone gets a fresh timer', (select owner is null and taking = 'gold' and taking_since = 120 from pg_temp.zone(pg_temp.id('a'), 2)));
select pg_temp.stand(pg_temp.id('a'), 3, 0); select pg_temp.stand(pg_temp.id('a'), 2, 2);
select pg_temp.fast(pg_temp.id('a'), 126); select pg_temp.fast(pg_temp.id('a'), 145.9);
select pg_temp.ok('take: 19.9 s in a row isn''t enough', (select owner is null from pg_temp.zone(pg_temp.id('a'), 2)));

-- Quiet phones, vague fixes and the edge.
select pg_temp.stand(pg_temp.id('a'), 2, 2, 60);
select pg_temp.fast(pg_temp.id('a'), 147);
select pg_temp.ok('quiet: 60 s of silence doesn''t count, and stops the timer', (select owner is null and taking is null from pg_temp.zone(pg_temp.id('a'), 2)));
select pg_temp.ok('quiet: marked old on the map', (select (p->>'stale')::boolean from jsonb_array_elements(pg_temp.st(pg_temp.id('a'), 4)->'people') p where p->>'user_id' = pg_temp.u(2)::text));
select pg_temp.stand(pg_temp.id('a'), 2, 2, 59);
select pg_temp.fast(pg_temp.id('a'), 148);
select pg_temp.ok('quiet: 59 s still counts', (select taking = 'blue' and taking_since = 148 from pg_temp.zone(pg_temp.id('a'), 2)));
select pg_temp.stand(pg_temp.id('a'), 2, 2, 0, 36);
select pg_temp.fast(pg_temp.id('a'), 149);
select pg_temp.ok('a fix worse than 35 m doesn''t count', (select taking is null from pg_temp.zone(pg_temp.id('a'), 2)));
select pg_temp.stand(pg_temp.id('a'), 2, 2, 0, 6, 21);
select pg_temp.fast(pg_temp.id('a'), 150);
select pg_temp.ok('21 m from the middle is outside', (select taking is null from pg_temp.zone(pg_temp.id('a'), 2)));
select pg_temp.stand(pg_temp.id('a'), 2, 2, 0, 6, 19.5);
select pg_temp.fast(pg_temp.id('a'), 151);
select pg_temp.ok('19.5 m from the middle is inside', (select taking = 'blue' from pg_temp.zone(pg_temp.id('a'), 2)));
-- Someone the organizer removes stops counting.
select pg_temp.as_user(1);
select public.remove_player(pg_temp.id('a'), pg_temp.u(2), 'Went home');
select pg_temp.fast(pg_temp.id('a'), 152);
select pg_temp.ok('removed: no longer counted or shown', (select taking is null from pg_temp.zone(pg_temp.id('a'), 2))
  and (select s->'teams' = '{"blue":2,"gold":3}' and not s->'people' @> jsonb_build_array(jsonb_build_object('user_id', pg_temp.u(2))) from (select pg_temp.st(pg_temp.id('a'), 1) s) x));
select pg_temp.fails('removed: no state', format('select pg_temp.st(%L, 2)', pg_temp.id('a')), 'You''re not in this game');
select pg_temp.fails('removed: no taps', format('select pg_temp.tap(%L, 2, 2, 5)', pg_temp.id('a')), 'You''re not in this game');

-- ---------- time in zones ----------
select pg_temp.live('t', '{"zoneOpenMin":10}');
select pg_temp.put(pg_temp.id('t'), array[1, 2]);
select pg_temp.stand(pg_temp.id('t'), 2, 1); select pg_temp.stand(pg_temp.id('t'), 4, 3);
select pg_temp.fast(pg_temp.id('t'), 10); select pg_temp.fast(pg_temp.id('t'), 15); select pg_temp.fast(pg_temp.id('t'), 22.5);
select pg_temp.stand(pg_temp.id('t'), 2, 0);
select pg_temp.fast(pg_temp.id('t'), 30); select pg_temp.fast(pg_temp.id('t'), 40);
select pg_temp.ok('zone time: only while inside', (select zone_time_s = 12.5 and zone_id is null from public.hot_zone_players where game_id = pg_temp.id('t') and user_id = pg_temp.u(2)));
select pg_temp.ok('zone time: not at a spot that isn''t live', (select zone_time_s = 0 from public.hot_zone_players where game_id = pg_temp.id('t') and user_id = pg_temp.u(4)));
select pg_temp.stand(pg_temp.id('t'), 3, 2);
select pg_temp.fast(pg_temp.id('t'), 50);
select pg_temp.fast(pg_temp.id('t'), 200);
select pg_temp.ok('a long gap between ticks proves nothing: no zone time, and the timer starts over',
  (select zone_time_s = 0 from public.hot_zone_players where game_id = pg_temp.id('t') and user_id = pg_temp.u(3))
  and (select owner is null and taking = 'gold' and taking_since = 200 from pg_temp.zone(pg_temp.id('t'), 2)));
select pg_temp.stand(pg_temp.id('t'), 2, 1); select pg_temp.stand(pg_temp.id('t'), 3, 0);
select pg_temp.fast(pg_temp.id('t'), 290); select pg_temp.fast(pg_temp.id('t'), 310);
select pg_temp.ok('zone time: a late tick stops it when the zone closed', (select zone_time_s = 22.5 from public.hot_zone_players where game_id = pg_temp.id('t') and user_id = pg_temp.u(2)));

-- ---------- opening and closing ----------
-- Every setting from 2 to 10 minutes, 2 and 3 zones, short and long games, on time and late.
-- The expected schedule is worked out here on its own, straight from the rules.
create function pg_temp.schedule_ok(gid uuid) returns text language plpgsql as $$
declare cfg jsonb; dur int; len int; k int; i int; c numeric; want text[] := '{}'; got text[]; r record; live int[][]; bad text;
begin
  select config into cfg from public.games where id = gid;
  dur := (cfg->>'durationMin')::int * 60; len := (cfg->>'zoneOpenMin')::int * 60; k := (cfg->>'zonesLive')::int;
  for i in 0..k - 1 loop
    c := len * (i + 1)::numeric / k;
    while c <= dur - 60 loop
      want := want || format('%s lane%s till %s', lpad(round(c)::text, 6), i, round(case when c + len <= dur - 60 then c + len else dur end));
      c := c + len;
    end loop;
  end loop;
  select array_agg(w order by w) into want from unnest(want) w;
  select array_agg(format('%s lane%s till %s', lpad(closes_s::text, 6), (round - 1) % k, until_s) order by round) into got from public.hot_zone_rounds where game_id = gid;
  if want is distinct from got then return format('schedule: wanted %s, got %s', want, got); end if;
  if exists(select 1 from public.hot_zone_rounds where game_id = gid and (opened_s <> closes_s - 30 or zone_id = closing_zone_id or votes <> 0)) then return 'a bad round'; end if;
  -- A zone that closes was live, and the next one wasn't.
  for r in select a.round, a.zone_id, a.closing_zone_id, a.closes_s from public.hot_zone_rounds a where game_id = gid loop
    if exists(select 1 from public.hot_zone_rounds b where b.game_id = gid and b.round < r.round and b.until_s > r.closes_s and b.zone_id = r.zone_id) then return 'opened twice at once'; end if;
    if r.round > k and r.closing_zone_id <> (select b.zone_id from public.hot_zone_rounds b where b.game_id = gid and b.round = r.round - k) then return 'closed the wrong zone'; end if;
  end loop;
  if (select count(*) from public.hot_zone_zones where game_id = gid and lane is not null) <> k
     or (select max(closes_s) from public.hot_zone_zones where game_id = gid) <> dur then return 'the last zones'; end if;
  return 'ok';
end $$;
do $$
declare gid uuid := pg_temp.new_game('grid'); k int; len int; dur int; step int; el double precision; res text; bad text := ''; runs int := 0; lives boolean := true;
begin
  update public.games set status = 'ACTIVE' where id = gid;
  foreach k in array array[2, 3] loop for len in 2..10 loop foreach dur in array array[1, 2, 3, 5, 11, 20, 45, 180] loop foreach step in array array[0, 7, 100] loop
    if step = 100 and dur = 180 and len not in (2, 10) then continue; end if;
    if step = 7 and (dur > 20 or dur = 11 or (dur = 20 and len not in (2, 5, 10))) then continue; end if;
    update public.games set config = config || jsonb_build_object('zonesLive', k, 'zoneOpenMin', len, 'durationMin', dur) where id = gid;
    perform public.hot_zone_start(gid, 6);
    el := 0;
    while step > 0 and el < dur * 60 loop
      perform public.hot_zone_tick(gid, el);
      lives := lives and (select count(*) = k and count(distinct lane) = k and bool_and(opened_s <= el and closes_s > el) from public.hot_zone_zones where game_id = gid and lane is not null);
      el := el + step * (0.5 + random());
    end loop;
    perform public.hot_zone_tick(gid, dur * 60);
    res := pg_temp.schedule_ok(gid); runs := runs + 1;
    if res <> 'ok' then bad := bad || format(' [%s live, %s min, %s min game, step %s: %s]', k, len, dur, step, left(res, 300)); end if;
  end loop; end loop; end loop; end loop;
  perform pg_temp.ok('schedule: ' || runs || ' games with every setting open and close on time' || bad, bad = '');
  perform pg_temp.ok('schedule: always exactly 2 or 3 live, and none past its time', lives);
end $$;
-- The same game with ticks every second, every 7.3 s and every 50 s. Blue has someone at every
-- spot, so the score only depends on when zones change.
do $$ declare k text; step double precision; el double precision; gid uuid; want int; s int; begin
  foreach step in array array[1, 5, 7.3, 50] loop
    k := 'step' || step;
    gid := pg_temp.live(k);
    update public.game_roles set role = case when user_id = pg_temp.u(7) then 'gold' else 'blue' end::public.player_role where game_id = gid;
    for s in 2..6 loop perform pg_temp.stand(gid, s, s - 1); end loop;
    update public.hot_zone_games set last_el = null where game_id = gid;
    el := 0;
    while el < 1200 loop perform pg_temp.fast(gid, el); el := el + step; end loop;
    perform pg_temp.fast(gid, 1215);
    -- 480 slots, minus the wait for each of the 11 zones: 2 slots when it's seen at once, or up to
    -- a step more when it's not.
    s := (select blue from public.hot_zone_games where game_id = gid);
    perform pg_temp.ok(format('a tick every %s s: the points (%s)', step, s), case when step in (1, 5) then s = 480 - 2 * 11 else s between 480 - 11 * (3 + step / 5) and 480 - 2 * 11 end);
    perform pg_temp.ok('a tick every ' || step || ' s: the same votes and zones', pg_temp.schedule_ok(gid) = 'ok' and
      (select count(*) = 9 and bool_and(team = 'gold') from public.hot_zone_rounds where game_id = gid));
    perform pg_temp.ok('a tick every ' || step || ' s: finished', (select status = 'FINISHED' and end_reason = format('Blue wins %s to 0', s) from public.games where id = gid));
  end loop;
end $$;
-- A zone closing scores up to that moment, then nothing.
select pg_temp.live('close', '{"zoneOpenMin":4}');
select pg_temp.put(pg_temp.id('close'), array[1, 2]);
select pg_temp.stand(pg_temp.id('close'), 2, 1);
select pg_temp.fast(pg_temp.id('close'), 80); select pg_temp.fast(pg_temp.id('close'), 90); select pg_temp.stand(pg_temp.id('close'), 2, 0);
select pg_temp.fast(pg_temp.id('close'), 91); select pg_temp.fast(pg_temp.id('close'), 150);
select pg_temp.ok('closing: points up to the last second it was open, counted by a tick 30 s late', pg_temp.score(pg_temp.id('close')) = '6-0');
select pg_temp.ok('closing: the spot is free again, and the next zone belongs to nobody', (select owner is null and lane is null and opened_s is null and closes_s is null from pg_temp.zone(pg_temp.id('close'), 1))
  and (select z.owner is null and z.lane = 0 and z.opened_s = 120 and z.closes_s = 360 and z.id not in (1, 2) from public.hot_zone_rounds r join public.hot_zone_zones z on z.game_id = r.game_id and z.id = r.zone_id where r.game_id = pg_temp.id('close') and round = 1));
-- One tick that skips a whole vote, close and more.
select pg_temp.live('skip');
select pg_temp.stand(pg_temp.id('skip'), i, i - 1) from generate_series(2, 6) i;
select pg_temp.fast(pg_temp.id('skip'), 85);
select pg_temp.fast(pg_temp.id('skip'), 1200);
select pg_temp.ok('one tick from 85 s to the end: every vote and zone is there', pg_temp.schedule_ok(pg_temp.id('skip')) = 'ok');
select pg_temp.ok('votes nobody could answer and zones long open aren''t announced', not exists(select 1 from public.push_outbox where game_id = pg_temp.id('skip') and kind in ('zone_vote','moment')));
-- Never ticked until it was over.
select pg_temp.new_game('cold'); select public.start_game(pg_temp.id('cold'));
select pg_temp.fast(pg_temp.id('cold'), 1300);
select pg_temp.ok('never ticked until the end: a clean tie', (select status = 'FINISHED' and end_reason = 'Tied at 0' from public.games where id = pg_temp.id('cold')));
select pg_temp.ok('results: a tie, and no team called a zone', (select r->>'winner' = 'tie' and r->'hot_zones' = '[]' from (select pg_temp.res(pg_temp.id('cold'), 2) r) x));
do $$ declare gid uuid := pg_temp.id('grid'); seen int[] := '{}'; i int; begin
  for i in 1..60 loop perform public.hot_zone_start(gid, 6); seen := seen || (select array_agg(id) from public.hot_zone_zones where game_id = gid and lane is not null); end loop;
  perform pg_temp.ok('start: the first zones are random', (select count(distinct s) = 5 from unnest(seen) s));
end $$;

-- ---------- votes ----------
select pg_temp.live('v', '{"zoneOpenMin":10}');
select pg_temp.put(pg_temp.id('v'), array[1, 2]);
create function pg_temp.vt(z int) returns text language sql as $$ select format('select public.hot_zone_vote(%L, %s)', pg_temp.id('v'), z) $$;
-- Blue takes Bridge, so Gold is behind. Bridge closes at 300 s.
select pg_temp.stand(pg_temp.id('v'), 2, 1);
select pg_temp.fast(pg_temp.id('v'), 100); select pg_temp.fast(pg_temp.id('v'), 110);
select pg_temp.stand(pg_temp.id('v'), i, 0) from generate_series(2, 7) i;
select pg_temp.fast(pg_temp.id('v'), 269);
select pg_temp.as_user(3);
select pg_temp.fails('vote: none before the last 30 s', pg_temp.vt(3), 'There''s no vote right now');
select pg_temp.ok('vote: when the next one opens', (select (s->>'next_vote_s')::numeric = 270 and s->'vote' = 'null' and s->'last_opened' = 'null' from (select pg_temp.st(pg_temp.id('v'), 3) s) x));
select pg_temp.fast(pg_temp.id('v'), 272);
select pg_temp.ok('vote: the team behind votes, for 30 s', (select team = 'gold' and opened_s = 270 and closes_s = 300 and zone_id is null and closing_zone_id = 1 from public.hot_zone_rounds where game_id = pg_temp.id('v')));
select pg_temp.ok('vote push: only to the team that votes, saying how long is left',
  (select user_ids @> array[pg_temp.u(3), pg_temp.u(5), pg_temp.u(7)] and cardinality(user_ids) = 3 and body = 'Bridge is closing. You have 28 seconds to vote on where the next zone opens.' from pg_temp.last('zone_vote')));
set local role authenticated;
select pg_temp.as_user(3); select public.hot_zone_vote(pg_temp.id('v'), 3);
select pg_temp.as_user(5); select public.hot_zone_vote(pg_temp.id('v'), 5);
select public.hot_zone_vote(gid => pg_temp.id('v'), zone_id => 4);
select pg_temp.as_user(7); select public.hot_zone_vote(pg_temp.id('v'), 4);
select pg_temp.fails('vote: a spot that isn''t there', pg_temp.vt(6), 'Pick one of the spots%');
select pg_temp.fails('vote: no spot', format('select public.hot_zone_vote(%L, null)', pg_temp.id('v')), 'Pick one of the spots%');
select pg_temp.fails('vote: not the zone that''s closing', pg_temp.vt(1), 'Bridge is live now. Pick another spot.');
select pg_temp.fails('vote: not the other live zone', pg_temp.vt(2), 'Oak is live now. Pick another spot.');
select pg_temp.as_user(2); select pg_temp.fails('vote: not the team that''s ahead', pg_temp.vt(3), 'Only Gold votes this time');
select pg_temp.as_user(1); select pg_temp.fails('vote: not a watching organizer', pg_temp.vt(3), 'You''re not in this game');
select pg_temp.as_user(8); select pg_temp.fails('vote: not an outsider', pg_temp.vt(3), 'You''re not in this game');
reset role;
select pg_temp.ok('vote: the voting team sees the count, and a changed vote counts once',
  pg_temp.st(pg_temp.id('v'), 5)->'vote' = '{"round":1,"team":"gold","closing_zone_id":1,"closes_at_s":300,"voted":3,"voters":3,"my_vote":4,
     "tally":[{"zone_id":3,"votes":1},{"zone_id":4,"votes":2},{"zone_id":5,"votes":0}]}');
select pg_temp.ok('vote: the other team only learns that it''s happening',
  pg_temp.st(pg_temp.id('v'), i)->'vote' = '{"round":1,"team":"gold","closing_zone_id":1,"closes_at_s":300}') from unnest(array[2, 4, 6]) i;
select pg_temp.ok('vote: a watching organizer sees the count, with no vote of their own',
  (select v->>'voted' = '3' and v->>'voters' = '3' and jsonb_array_length(v->'tally') = 3 and not v ? 'my_vote' from (select pg_temp.st(pg_temp.id('v'), 1)->'vote' v) x));

-- A pause in the middle of the vote.
select pg_temp.fast(pg_temp.id('v'), 285);
select pg_temp.as_user(1); select public.pause_game(pg_temp.id('v'), 'Break');
select pg_temp.as_user(3); select pg_temp.fails('vote: not while paused', pg_temp.vt(3), 'The game is paused');
select pg_temp.ok('paused: no vote, zones or people are sent', (select s->>'phase' = 'paused' and not s ?| array['vote','zones','spots','people','me','score','last_opened'] from (select pg_temp.st(pg_temp.id('v'), 3) s) x));
select pg_temp.as_user(1); select public.resume_game(pg_temp.id('v'));
select pg_temp.paused_for(pg_temp.id('v'), 7);
select pg_temp.ok('vote: still open after a 7-minute pause, with the same time left',
  (select (s->>'elapsed_s')::numeric = 285 and (s->'vote'->>'closes_at_s')::numeric = 300 and (s->'vote'->>'my_vote')::int = 3 from (select pg_temp.st(pg_temp.id('v'), 3) s) x));
-- The clock runs out between two ticks.
select pg_temp.play_to(pg_temp.id('v'), 300);
insert into public.mode_ticks values (pg_temp.id('v'), now());
select pg_temp.as_user(3);
select pg_temp.fails('vote: too late, even if the server hasn''t counted yet', pg_temp.vt(3), 'There''s no vote right now');
select pg_temp.ok('vote: gone from the screen on time', pg_temp.st(pg_temp.id('v'), 3)->'vote' = 'null');
select pg_temp.fast(pg_temp.id('v'), 301);
select pg_temp.ok('opened: most votes wins, and everyone hears who called it', (select s->'last_opened' = '{"zone_id":4,"called_by":"gold","opened_s":300,"closed_zone_id":1}'
  and (s->>'next_vote_s')::numeric = 570 and s->'zones' @> '[{"id":4,"name":"Pond","opened_s":300,"closes_s":900,"owner":null,"radius_m":20}]' and jsonb_array_length(s->'zones') = 2
  and s->'spots' @> '[{"id":1,"name":"Bridge"},{"id":3},{"id":5}]' and jsonb_array_length(s->'spots') = 3 from (select pg_temp.st(pg_temp.id('v'), 2) s) x));
select pg_temp.fast(pg_temp.id('v'), 303);
select pg_temp.ok('new zone push: everyone, once', (select title = '📍 New zone: Pond' and body = 'Gold called it. It''s open for 10 minutes.'
  and cardinality(user_ids) = 6 from pg_temp.last('moment')) and (select count(*) = 1 from public.push_outbox where game_id = pg_temp.id('v') and kind = 'moment'));

-- A tied vote goes to one of the tied spots, at random. No votes: any spot that isn't live.
-- Oak closes at 600 s; Oak and Pond are live.
select pg_temp.fast(pg_temp.id('v'), 599);
create temp table saved on commit drop as select * from public.hot_zone_zones where game_id = pg_temp.id('v');
create function pg_temp.draw(ballots int[]) returns int[] language plpgsql as $$
declare got int[] := '{}'; r int; j int;
begin
  for j in 1..60 loop
    delete from public.hot_zone_rounds where game_id = pg_temp.id('v') and round > 1;
    update public.hot_zone_zones z set (lane, opened_s, closes_s) = (select s.lane, s.opened_s, s.closes_s from saved s where s.id = z.id) where game_id = pg_temp.id('v');
    insert into public.hot_zone_rounds(game_id, round, team, opened_s, closes_s, closing_zone_id) values (pg_temp.id('v'), 2, 'gold', 570, 600, 2);
    insert into public.hot_zone_ballots select pg_temp.id('v'), 2, pg_temp.u(1 + 2 * i::int), z from unnest(ballots) with ordinality b(z, i);
    update public.hot_zone_games set last_el = 599 where game_id = pg_temp.id('v');
    perform pg_temp.fast(pg_temp.id('v'), 601);
    select zone_id into r from public.hot_zone_rounds where game_id = pg_temp.id('v') and round = 2;
    got := got || r;
  end loop;
  return (select array_agg(distinct x order by x) from unnest(got) x);
end $$;
select pg_temp.ok('vote: a tie is broken at random between the tied spots', pg_temp.draw(array[1, 5]) = array[1, 5]);
update public.game_players set status = 'removed' where game_id = pg_temp.id('v') and user_id in (pg_temp.u(3), pg_temp.u(5));
select pg_temp.ok('vote: a removed player''s vote doesn''t count', pg_temp.draw(array[1, 1, 5]) = array[5]);
update public.game_players set status = 'joined' where game_id = pg_temp.id('v');
select pg_temp.ok('vote: nobody voted, so any spot that isn''t live', pg_temp.draw('{}') = array[1, 3, 5]);
select pg_temp.ok('opened: nobody called it', pg_temp.st(pg_temp.id('v'), 2)->'last_opened'->'called_by' = 'null');
select pg_temp.ok('new zone push: once per zone', (select count(*) = 2 from public.push_outbox where game_id = pg_temp.id('v') and kind = 'moment'));
-- Level scores: either team can be asked. Someone who's behind now, not at the start.
do $$ declare got text[] := '{}'; i int; gid uuid := pg_temp.live('even'); begin
  for i in 1..40 loop
    delete from public.hot_zone_rounds where game_id = gid;
    update public.hot_zone_games set last_el = 89 where game_id = gid;
    perform pg_temp.fast(gid, 90);
    got := got || (select team::text from public.hot_zone_rounds where game_id = gid);
  end loop;
  perform pg_temp.ok('vote: level scores pick a team at random', 'blue' = any(got) and 'gold' = any(got));
end $$;
-- The point that lands as the vote opens decides it.
delete from public.hot_zone_rounds where game_id = pg_temp.id('even');
update public.hot_zone_games set last_el = 88, blue = 3, gold = 3 where game_id = pg_temp.id('even');
update public.hot_zone_zones set owner = 'gold' where game_id = pg_temp.id('even') and lane = 1;
select pg_temp.fast(pg_temp.id('even'), 100);
select pg_temp.ok('vote: the team behind at the moment it opens', (select team = 'blue' from public.hot_zone_rounds where game_id = pg_temp.id('even')));

-- ---------- tap battles ----------
select pg_temp.live('b', '{"zoneOpenMin":10}');
select pg_temp.put(pg_temp.id('b'), array[1, 2]);
select pg_temp.stand(pg_temp.id('b'), 2, 1);
select pg_temp.fast(pg_temp.id('b'), 5); select pg_temp.fast(pg_temp.id('b'), 15);
select pg_temp.ok('tap: nothing to tap for while you''re alone', pg_temp.tap(pg_temp.id('b'), 2, 1, 10) = '{"meter":0,"counted":0,"battle":false,"owner":"blue"}');
select pg_temp.stand(pg_temp.id('b'), 3, 1); select pg_temp.stand(pg_temp.id('b'), 5, 1);
select pg_temp.fast(pg_temp.id('b'), 20);
select pg_temp.ok('battle: both teams see it, the bar in the middle, nobody taking', pg_temp.sz1(pg_temp.id('b'), 2, 1) @> '{"battle":{"meter":0},"taking":null,"taking_s":0,"owner":"blue"}'
  and pg_temp.sz1(pg_temp.id('b'), 7, 1) @> '{"battle":{"meter":0}}' and pg_temp.sz1(pg_temp.id('b'), 7, 2) @> '{"battle":null}');
select pg_temp.ok('battle push: the people inside, from both teams', (select user_ids @> array[pg_temp.u(2), pg_temp.u(3), pg_temp.u(5)] and cardinality(user_ids) = 3
  and title = '👆 Both teams are at Bridge' and body = 'Open Game Nite and tap.' from pg_temp.last('moment')));
select pg_temp.fast(pg_temp.id('b'), 40);
select pg_temp.ok('battle: more people doesn''t take it any more', (select owner = 'blue' and taking is null from pg_temp.zone(pg_temp.id('b'), 1)) and pg_temp.score(pg_temp.id('b')) = '5-0');
select pg_temp.play_to(pg_temp.id('b'), 42);
select pg_temp.ok('tap: moves the bar one each, toward your team', pg_temp.tap(pg_temp.id('b'), 3, 1, 7) = '{"meter":-7,"counted":7,"battle":true,"owner":"blue"}');
select pg_temp.ok('tap: the same batch again counts nothing', pg_temp.tap(pg_temp.id('b'), 3, 1, 7) = '{"meter":-7,"counted":0,"battle":true,"owner":"blue"}');
select pg_temp.ok('tap: and the other way', pg_temp.tap(pg_temp.id('b'), 2, 1, 5) = '{"meter":-2,"counted":5,"battle":true,"owner":"blue"}');
select pg_temp.play_to(pg_temp.id('b'), 44);
select pg_temp.ok('tap: a huge number is 6 a second', pg_temp.tap(pg_temp.id('b'), 3, 1, 2000000000) = '{"meter":-14,"counted":12,"battle":true,"owner":"blue"}');
select pg_temp.ok('tap: none, less than none and nothing at all', bool_and(pg_temp.tap(pg_temp.id('b'), 5, 1, i) = '{"meter":-14,"counted":0,"battle":true,"owner":"blue"}')) from unnest(array[0, -50, null, -2147483648]) i;
select pg_temp.play_to(pg_temp.id('b'), 60);
select pg_temp.ok('tap: at most 4 s of credit after a rest', (pg_temp.tap(pg_temp.id('b'), 5, 1, 500)->>'counted')::int = 24);
select pg_temp.ok('tap: your total', (pg_temp.st(pg_temp.id('b'), 3)->'me'->>'taps')::int = 19 and (pg_temp.st(pg_temp.id('b'), 5)->'me'->>'taps')::int = 24);

-- Who and where.
select pg_temp.stand(pg_temp.id('b'), 7, 0); select pg_temp.stand(pg_temp.id('b'), 4, 3); select pg_temp.stand(pg_temp.id('b'), 6, 2);
create function pg_temp.meter(gid uuid, z int) returns int language sql as $$ select meter from public.hot_zone_zones where game_id = gid and id = z $$;
create temp table m0 on commit drop as select pg_temp.meter(pg_temp.id('b'), 1) m;
select pg_temp.play_to(pg_temp.id('b'), 63);
select pg_temp.ok('tap: from outside counts nothing', (pg_temp.tap(pg_temp.id('b'), 7, 1, 12)) @> '{"counted":0,"battle":false}');
select pg_temp.ok('tap: from another zone counts nothing', (pg_temp.tap(pg_temp.id('b'), 6, 1, 12)) @> '{"counted":0,"battle":false}');
select pg_temp.stand(pg_temp.id('b'), 6, 0);
select pg_temp.ok('tap: at a spot that isn''t live', pg_temp.tap(pg_temp.id('b'), 4, 3, 12) = '{"meter":0,"counted":0,"battle":false,"owner":null}');
select pg_temp.ok('tap: at a spot that isn''t there', pg_temp.tap(pg_temp.id('b'), 3, 99, 12) @> '{"counted":0,"battle":false}' and pg_temp.tap(pg_temp.id('b'), 3, null, 12) @> '{"counted":0,"battle":false}');
select pg_temp.stand(pg_temp.id('b'), 3, 1, 61);
select pg_temp.ok('tap: from a quiet phone', pg_temp.tap(pg_temp.id('b'), 3, 1, 12) @> '{"counted":0,"battle":false}');
select pg_temp.stand(pg_temp.id('b'), 3, 1, 0, 40);
select pg_temp.ok('tap: from a vague location', pg_temp.tap(pg_temp.id('b'), 3, 1, 12) @> '{"counted":0,"battle":false}');
select pg_temp.stand(pg_temp.id('b'), 3, 1, 0, 6, 25);
select pg_temp.ok('tap: from 5 m past the edge', pg_temp.tap(pg_temp.id('b'), 3, 1, 12) @> '{"counted":0,"battle":false}');
select pg_temp.stand(pg_temp.id('b'), 3, 1);
select pg_temp.ok('tap: none of those moved the bar', pg_temp.meter(pg_temp.id('b'), 1) = m) from m0;
select pg_temp.fails('tap: not an outsider', format('select pg_temp.tap(%L, 8, 1, 5)', pg_temp.id('b')), 'You''re not in this game');
select pg_temp.fails('tap: not a watching organizer', format('select pg_temp.tap(%L, 1, 1, 5)', pg_temp.id('b')), 'You''re not in this game');
select pg_temp.fails('tap: no game', 'select pg_temp.tap(null, 2, 1, 5)', 'You''re not in this game');

-- A pause in the middle of the battle.
select pg_temp.fast(pg_temp.id('b'), 64);
select pg_temp.as_user(1); select public.pause_game(pg_temp.id('b'), 'Break');
select pg_temp.ok('pause: taps count nothing, without an error', pg_temp.tap(pg_temp.id('b'), 3, 1, 12) @> '{"counted":0,"battle":false}');
select pg_temp.as_user(1); select public.resume_game(pg_temp.id('b'));
select pg_temp.paused_for(pg_temp.id('b'), 20);
select pg_temp.fast(pg_temp.id('b'), 65);
select pg_temp.ok('pause: the bar is where it was', pg_temp.meter(pg_temp.id('b'), 1) = m and (select battle_since = 20 from pg_temp.zone(pg_temp.id('b'), 1))) from m0;
select pg_temp.ok('pause: the 20 minutes give nobody taps', (pg_temp.tap(pg_temp.id('b'), 5, 1, 500)->>'counted')::int = 24);
select pg_temp.play_to(pg_temp.id('b'), 66);
select pg_temp.paused_for(pg_temp.id('b'), 20);
select pg_temp.ok('pause: one straight after a batch gives only the second that was played', (pg_temp.tap(pg_temp.id('b'), 5, 1, 500)->>'counted')::int = 6);

-- How fast the bar moves. Gold is two people tapping as fast as they can.
create function pg_temp.reset_bar(gid uuid, z int) returns void language sql as $$
  update public.hot_zone_zones set meter = 0, pool = 0, room = 0, tap_s = null, battle_left_s = null, battle_since = (select last_el from public.hot_zone_games where game_id = gid) where game_id = gid and id = z;
  update public.hot_zone_players set tap_s = null where game_id = gid $$;
select pg_temp.fast(pg_temp.id('b'), 100);
select pg_temp.reset_bar(pg_temp.id('b'), 1);
do $$ declare gid uuid := pg_temp.id('b'); i int; m int; ok boolean := true; at_ int; r jsonb; begin
  for i in 1..12 loop
    perform pg_temp.play_to(gid, 100 + i);
    perform pg_temp.tap(gid, 3, 1, 9); r := pg_temp.tap(gid, 5, 1, 9);
    ok := ok and (r->>'meter')::int >= -10 * i;
    if (r->>'meter')::int = -100 then at_ := coalesce(at_, i); end if;
  end loop;
  perform pg_temp.ok('bar: never more than 10 a second, so 10 s from the middle at best', ok and at_ = 10);
  perform pg_temp.ok('bar: full means the zone is Gold''s at once, before any tick', r->>'owner' = 'gold' and (select owner = 'gold' from pg_temp.zone(gid, 1)));
end $$;
select pg_temp.ok('taken by tapping: a tick is still to come', (select was = 'blue' and team = 'gold' and at_s = 110 from public.hot_zone_flips where game_id = pg_temp.id('b')));
select pg_temp.ok('taken by tapping: everyone sees it now', pg_temp.sz1(pg_temp.id('b'), 2, 1) @> '{"owner":"gold","battle":{"meter":-100}}');
select pg_temp.ok('taken by tapping: points before it are Blue''s, points after are Gold''s', pg_temp.score(pg_temp.id('b')) = '19-0');
select pg_temp.fast(pg_temp.id('b'), 121);
select pg_temp.ok('taken by tapping: one takeover each for the two inside, and no more', (select string_agg(right(user_id::text, 1) || ':' || zones_taken, ' ' order by user_id) = '2:1 3:1 4:0 5:1 6:0 7:0' from public.hot_zone_players where game_id = pg_temp.id('b'))
  and not exists(select 1 from public.hot_zone_flips where game_id = pg_temp.id('b')));
-- Holding on: the bar stays there, and can be pushed all the way back.
select pg_temp.play_to(pg_temp.id('b'), 123);
select pg_temp.ok('holder: more taps at the end change nothing', pg_temp.tap(pg_temp.id('b'), 3, 1, 9) = '{"meter":-100,"counted":9,"battle":true,"owner":"gold"}');
do $$ declare gid uuid := pg_temp.id('b'); r jsonb; el double precision := 123; mid text; began double precision; begin
  loop
    el := el + 2; exit when el > 200;
    perform pg_temp.play_to(gid, el);
    r := pg_temp.tap(gid, 2, 1, 14);
    began := coalesce(began, el);
    if (r->>'meter')::int > 0 then mid := coalesce(mid, r->>'owner'); end if;
    exit when r->>'owner' = 'blue';
    perform public.tick_game(gid);
  end loop;
  perform pg_temp.ok('pushed back: the holder keeps it past the middle, until the other end', mid = 'gold' and r = '{"meter":100,"counted":12,"battle":true,"owner":"blue"}');
  perform pg_temp.ok('pushed back: one person needs about 34 s of tapping', el - 123 between 32 and 36);
end $$;
select pg_temp.fast(pg_temp.id('b'), 160);
select pg_temp.ok('pushed back: counts as a takeover', (select zones_taken = 2 from public.hot_zone_players where game_id = pg_temp.id('b') and user_id = pg_temp.u(2)));

-- One team goes, and comes back.
select pg_temp.reset_bar(pg_temp.id('b'), 1);
select pg_temp.play_to(pg_temp.id('b'), 162); select pg_temp.tap(pg_temp.id('b'), 3, 1, 9);
select pg_temp.stand(pg_temp.id('b'), 2, 1, 0, 6, 300);
select pg_temp.fast(pg_temp.id('b'), 164);
select pg_temp.ok('jump: one team left, so the bar waits and taps don''t count', pg_temp.sz1(pg_temp.id('b'), 3, 1) @> '{"battle":{"meter":-9},"blue":0,"taking":null,"taking_s":0,"owner":"blue"}'
  and pg_temp.tap(pg_temp.id('b'), 3, 1, 9) @> '{"counted":0,"battle":false}');
select pg_temp.ok('jump: from anywhere else the battle is off the map', pg_temp.sz1(pg_temp.id('b'), 2, 1) @> '{"battle":null,"taking":null}'
  and pg_temp.sz1(pg_temp.id('b'), 1, 1) @> '{"battle":null,"taking":null}');
select pg_temp.stand(pg_temp.id('b'), 2, 1);
select pg_temp.fast(pg_temp.id('b'), 173);
select pg_temp.ok('jump: back within 10 s, the bar is where it was', pg_temp.sz1(pg_temp.id('b'), 3, 1) @> '{"battle":{"meter":-9}}');
select pg_temp.stand(pg_temp.id('b'), 2, 0);
select pg_temp.fast(pg_temp.id('b'), 180); select pg_temp.fast(pg_temp.id('b'), 189.5);
select pg_temp.stand(pg_temp.id('b'), 2, 1);
select pg_temp.play_to(pg_temp.id('b'), 189.9);
select pg_temp.ok('jump: taps alone bring the battle back too', pg_temp.tap(pg_temp.id('b'), 2, 1, 4) = '{"meter":-5,"counted":4,"battle":true,"owner":"blue"}');
select pg_temp.stand(pg_temp.id('b'), 2, 0);
select pg_temp.fast(pg_temp.id('b'), 200); select pg_temp.fast(pg_temp.id('b'), 209);
select pg_temp.ok('gone: the time to take it hasn''t started', (select owner = 'blue' from pg_temp.zone(pg_temp.id('b'), 1)) and pg_temp.sz1(pg_temp.id('b'), 3, 1) @> '{"battle":{"meter":-5},"blue":0,"taking":null}');
select pg_temp.fast(pg_temp.id('b'), 213);
select pg_temp.ok('gone: after 10 s the bar resets and the time starts', (select meter = 0 and battle_since is null and taking = 'gold' and taking_since = 210 from pg_temp.zone(pg_temp.id('b'), 1))
  and pg_temp.sz1(pg_temp.id('b'), 3, 1) @> '{"battle":null,"taking":"gold","taking_s":3}');
select pg_temp.fast(pg_temp.id('b'), 219.9);
select pg_temp.ok('gone: not yet', (select owner = 'blue' from pg_temp.zone(pg_temp.id('b'), 1)));
select pg_temp.fast(pg_temp.id('b'), 220);
select pg_temp.ok('gone: taken after 10 s more alone', (select owner = 'gold' from pg_temp.zone(pg_temp.id('b'), 1)));
select pg_temp.stand(pg_temp.id('b'), 2, 1);
select pg_temp.fast(pg_temp.id('b'), 222);
select pg_temp.ok('battle: a new one starts in the middle', pg_temp.sz1(pg_temp.id('b'), 2, 1) @> '{"battle":{"meter":0},"owner":"gold"}');
select pg_temp.ok('battle push: again, because the last was over a minute ago', (select count(*) = 2 from public.push_outbox where game_id = pg_temp.id('b') and title like '%Both teams%'));
select pg_temp.stand(pg_temp.id('b'), 2, 0); select pg_temp.fast(pg_temp.id('b'), 223); select pg_temp.fast(pg_temp.id('b'), 235);
select pg_temp.stand(pg_temp.id('b'), 2, 1); select pg_temp.fast(pg_temp.id('b'), 240); select pg_temp.fast(pg_temp.id('b'), 290);
select pg_temp.ok('battle push: not twice in a minute, not even later in the same battle', (select battle_since = 240 from pg_temp.zone(pg_temp.id('b'), 1))
  and (select count(*) = 2 from public.push_outbox where game_id = pg_temp.id('b') and title like '%Both teams%'));
-- Taps from before the first tick that sees the battle.
select pg_temp.stand(pg_temp.id('b'), 6, 2); select pg_temp.stand(pg_temp.id('b'), 7, 2);
select pg_temp.play_to(pg_temp.id('b'), 291.5);
select pg_temp.ok('battle: taps can start it, for the time since the last tick', pg_temp.tap(pg_temp.id('b'), 7, 2, 30) = '{"meter":-9,"counted":9,"battle":true,"owner":null}');
select pg_temp.fast(pg_temp.id('b'), 292);
select pg_temp.ok('battle: and the next tick keeps it going', (select meter = -9 and battle_since = 290 from pg_temp.zone(pg_temp.id('b'), 2)));

-- The zone closes in the middle of it: Bridge, at 300 s, with Gold about to lose it.
update public.hot_zone_zones set meter = 95, tap_s = 298, room = 0, pool = 0 where game_id = pg_temp.id('b') and id = 1;
select pg_temp.fast(pg_temp.id('b'), 299);
create temp table before_close on commit drop as select blue, gold from public.hot_zone_games where game_id = pg_temp.id('b');
select pg_temp.play_to(pg_temp.id('b'), 299.8);
select pg_temp.ok('closing: taps count to the last moment', pg_temp.tap(pg_temp.id('b'), 2, 1, 12) @> '{"meter":100,"owner":"blue","battle":true}');
select pg_temp.play_to(pg_temp.id('b'), 300);
select pg_temp.ok('closing: and not after it, even before the tick', pg_temp.tap(pg_temp.id('b'), 3, 1, 12) @> '{"counted":0,"battle":false}');
select pg_temp.fast(pg_temp.id('b'), 303);
select pg_temp.ok('closing: the last point goes to who won it just before', (select g.blue = b.blue + 1 and g.gold = b.gold from public.hot_zone_games g, before_close b where g.game_id = pg_temp.id('b')));
select pg_temp.ok('closing: the bar goes with the zone', (select lane is null and owner is null and meter = 0 and battle_since is null and battle_push_s is null from pg_temp.zone(pg_temp.id('b'), 1))
  and pg_temp.tap(pg_temp.id('b'), 2, 1, 12) = '{"meter":0,"counted":0,"battle":false,"owner":null}');
-- A zone that opens with both teams already waiting there.
select pg_temp.stand(pg_temp.id('b'), i, 0) from generate_series(2, 7) i;
select pg_temp.fast(pg_temp.id('b'), 580);
select pg_temp.stand(pg_temp.id('b'), 2, 1); select pg_temp.stand(pg_temp.id('b'), 3, 1);
insert into public.hot_zone_ballots select pg_temp.id('b'), 2, r.user_id, 1 from public.game_roles r, public.hot_zone_rounds v
 where r.game_id = pg_temp.id('b') and v.game_id = r.game_id and v.round = 2 and r.role = v.team and exists(select 1 from pg_temp.zone(r.game_id, 1) where lane is null);
select pg_temp.fast(pg_temp.id('b'), 601);
select pg_temp.ok('opening: both teams already there is a battle at once', pg_temp.sz1(pg_temp.id('b'), 2, 1) @> '{"battle":{"meter":0},"owner":null,"opened_s":600}');
select pg_temp.play_to(pg_temp.id('b'), 603);
select pg_temp.ok('opening: and they can tap', (pg_temp.tap(pg_temp.id('b'), 2, 1, 30)->>'counted')::int = 12);
-- Waiting for it alone: the time starts when it opens.
select pg_temp.live('wait'); select pg_temp.put(pg_temp.id('wait'), array[1, 2]);
select pg_temp.stand(pg_temp.id('wait'), i, 1 + i / 2) from unnest(array[4, 6]) i; select pg_temp.stand(pg_temp.id('wait'), 2, 5);
select pg_temp.fast(pg_temp.id('wait'), 100); select pg_temp.fast(pg_temp.id('wait'), 120); select pg_temp.fast(pg_temp.id('wait'), 129);
select pg_temp.ok('opening: waiting at a spot gives no head start', (select owner is null and taking = 'blue' and taking_since = 120 and opened_s = 120 from public.hot_zone_zones where game_id = pg_temp.id('wait') and lane = 0));
select pg_temp.fast(pg_temp.id('wait'), 130);
select pg_temp.ok('opening: taken 10 s after it opens', (select owner = 'blue' from public.hot_zone_zones where game_id = pg_temp.id('wait') and lane = 0));

-- A tick 30 s late, with the zone won twice since the last one.
select pg_temp.live('late', '{"zoneOpenMin":10}'); select pg_temp.put(pg_temp.id('late'), array[1, 2]);
select pg_temp.stand(pg_temp.id('late'), 2, 1); select pg_temp.stand(pg_temp.id('late'), 3, 1);
select pg_temp.fast(pg_temp.id('late'), 100);
update public.hot_zone_zones set meter = 99, room = 5, tap_s = 100 where game_id = pg_temp.id('late') and id = 1;
select pg_temp.play_to(pg_temp.id('late'), 104);
select pg_temp.ok('late tick: Blue wins it at 104 s', pg_temp.tap(pg_temp.id('late'), 2, 1, 5) @> '{"meter":100,"owner":"blue"}');
update public.hot_zone_zones set meter = -99 where game_id = pg_temp.id('late') and id = 1;
select pg_temp.play_to(pg_temp.id('late'), 117);
select pg_temp.ok('late tick: Gold at 117 s', pg_temp.tap(pg_temp.id('late'), 3, 1, 5) @> '{"meter":-100,"owner":"gold"}');
select pg_temp.fast(pg_temp.id('late'), 130);
select pg_temp.ok('late tick: each team gets the points for its own time', pg_temp.score(pg_temp.id('late')) = '3-3'
  and (select string_agg(right(user_id::text, 1) || ':' || zones_taken, ' ' order by user_id) = '2:1 3:1 4:0 5:0 6:0 7:0' from public.hot_zone_players where game_id = pg_temp.id('late')));
-- Taps that waited while a tick was saved carry an earlier time than that tick.
update public.hot_zone_zones set meter = 99, room = 5, pool = 0, tap_s = 129 where game_id = pg_temp.id('late') and id = 1;
select pg_temp.play_to(pg_temp.id('late'), 129.6);
select pg_temp.ok('waited: counted, and won', pg_temp.tap(pg_temp.id('late'), 2, 1, 5) @> '{"meter":100,"owner":"blue"}');
select pg_temp.fast(pg_temp.id('late'), 135);
select pg_temp.ok('waited: points already given stay, the next one is Blue''s', pg_temp.score(pg_temp.id('late')) = '4-3');

-- Fair, whoever's batch lands first: 13 against 12, everyone tapping as fast as counts.
do $$ declare gid uuid; r int; i int; p int; m int; wins int := 0; order_ int[]; el double precision; team text; begin
  insert into auth.users(id, aud, role, email) select ('00000000-0000-0000-0000-0000000001' || lpad(c::text, 2, '0'))::uuid, 'authenticated', 'authenticated', 'c' || c || '@test.local' from generate_series(1, 25) c;
  update public.profiles set display_name = 'Crowd ' || right(id::text, 2) where id::text like '00000000-0000-0000-0000-0000000001__';
  gid := pg_temp.live('crowd', '{"zoneOpenMin":10,"durationMin":180}');
  perform pg_temp.put(gid, array[1, 2]);
  insert into public.game_players(game_id, user_id) select gid, ('00000000-0000-0000-0000-0000000001' || lpad(c::text, 2, '0'))::uuid from generate_series(1, 25) c;
  insert into public.game_roles(game_id, user_id, role) select gid, ('00000000-0000-0000-0000-0000000001' || lpad(c::text, 2, '0'))::uuid, case when c <= 13 then 'blue' else 'gold' end::public.player_role from generate_series(1, 25) c;
  insert into public.hot_zone_players(game_id, user_id) select gid, ('00000000-0000-0000-0000-0000000001' || lpad(c::text, 2, '0'))::uuid from generate_series(1, 25) c;
  insert into public.player_positions(game_id, user_id, lat, lng, accuracy_m, recorded_at) select gid, ('00000000-0000-0000-0000-0000000001' || lpad(c::text, 2, '0'))::uuid, 40.2338, -111.6585, 5, now() from generate_series(1, 25) c;
  perform pg_temp.fast(gid, 10);
  for r in 1..12 loop
    update public.hot_zone_zones set owner = null where game_id = gid;
    perform pg_temp.reset_bar(gid, 1);
    order_ := (select array_agg(c order by random()) from generate_series(1, 25) c);
    el := (select last_el from public.hot_zone_games where game_id = gid);
    for i in 0..60 loop          -- 60 rounds of 2 s; each person sends at their own moment in it
      foreach p in array order_ loop
        el := el + 2.0 / 25;
        perform set_config('request.jwt.claims', format('{"sub":"00000000-0000-0000-0000-0000000001%s","role":"authenticated"}', lpad(p::text, 2, '0')), true);
        update public.games set ends_at = now() + make_interval(secs => 10800 - el) where id = gid;
        perform public.hot_zone_tap(gid, 1, 12);
      end loop;
      select owner::text into team from public.hot_zone_zones where game_id = gid and id = 1;
      exit when team is not null;
    end loop;
    if team = 'blue' then wins := wins + 1; end if;
    perform public.hot_zone_tick(gid, el);
  end loop;
  perform pg_temp.ok(format('fair: one more person tapping wins (%s of 12)', wins), wins >= 11);
end $$;

-- ---------- pauses in the middle of a takeover ----------
select pg_temp.live('p', '{"takeS":20,"zoneOpenMin":10}');
select pg_temp.put(pg_temp.id('p'), array[1, 2]);
select pg_temp.stand(pg_temp.id('p'), 2, 1);
select pg_temp.fast(pg_temp.id('p'), 50); select pg_temp.fast(pg_temp.id('p'), 60);
select pg_temp.paused_for(pg_temp.id('p'), 5);
select pg_temp.fast(pg_temp.id('p'), 69);
select pg_temp.ok('pause: the time paused doesn''t help take a zone', (select owner is null and taking_since = 50 from pg_temp.zone(pg_temp.id('p'), 1)));
select pg_temp.fast(pg_temp.id('p'), 70);
select pg_temp.ok('pause: the takeover picks up where it was', (select owner = 'blue' from pg_temp.zone(pg_temp.id('p'), 1)));
select pg_temp.fast(pg_temp.id('p'), 78);
select pg_temp.paused_for(pg_temp.id('p'), 30);
select pg_temp.fast(pg_temp.id('p'), 80);
select pg_temp.ok('pause: half-finished scoring slots carry over, and the pause scores nothing', pg_temp.score(pg_temp.id('p')) = '2-0');
select pg_temp.ok('pause: zone time doesn''t count it', (select zone_time_s = 30 from public.hot_zone_players where game_id = pg_temp.id('p') and user_id = pg_temp.u(2)));
select pg_temp.stand(pg_temp.id('p'), 4, 2);
select pg_temp.fast(pg_temp.id('p'), 90);
select pg_temp.paused_for(pg_temp.id('p'), 5, false);
select pg_temp.fast(pg_temp.id('p'), 91);
select pg_temp.ok('pause: a phone that went quiet during it has to start over', (select taking is null from pg_temp.zone(pg_temp.id('p'), 2)));

-- ---------- privacy ----------
select pg_temp.live('x', '{"zonesLive":3,"zoneOpenMin":10}');
select pg_temp.put(pg_temp.id('x'), array[1, 2, 3]);
select pg_temp.stand(pg_temp.id('x'), 2, 1); select pg_temp.stand(pg_temp.id('x'), 4, 2); select pg_temp.stand(pg_temp.id('x'), 6, 5);
select pg_temp.stand(pg_temp.id('x'), 3, 1); select pg_temp.stand(pg_temp.id('x'), 5, 1); select pg_temp.stand(pg_temp.id('x'), 7, 3);
select pg_temp.fast(pg_temp.id('x'), 171);
insert into public.hot_zone_ballots select pg_temp.id('x'), 1, r.user_id, 4 from public.game_roles r, public.hot_zone_rounds v where r.game_id = pg_temp.id('x') and v.game_id = r.game_id and r.role = v.team;
do $$ declare i int; s jsonb; ok boolean := true; counts boolean := true; votes boolean := true; voting text; begin
  select team::text into voting from public.hot_zone_rounds where game_id = pg_temp.id('x');
  for i in 2..7 loop
    s := pg_temp.st(pg_temp.id('x'), i);
    ok := ok and (select count(*) = 3 and bool_and(right(p->>'user_id', 1)::int % 2 = i % 2)
                    and count(*) filter (where p->>'group' = 'me' and p->>'user_id' = pg_temp.u(i)::text) = 1
                    and count(*) filter (where p->>'group' = case when i % 2 = 0 then 'blue' else 'gold' end) = 2
                    from jsonb_array_elements(s->'people') p)
      -- Nowhere else in the reply either.
      and not exists(select 1 from generate_series(2, 7) o where o % 2 <> i % 2 and s::text like '%' || pg_temp.u(o) || '%');
    counts := counts and (select count(*) = 3 and bool_and(case when z->'id' = s->'me'->'zone_id' then z->>'blue' is not null and z->>'gold' is not null
                                               else z->>'blue' is null and z->>'gold' is null end) from jsonb_array_elements(s->'zones') z);
    votes := votes and case when s->'me'->>'team' = voting then s->'vote' ?& array['tally','voted','voters','my_vote']
                            else (select array_agg(k order by k) from jsonb_object_keys(s->'vote') k) = array['closes_at_s','closing_zone_id','round','team'] end;
  end loop;
  perform pg_temp.ok('privacy: every player gets their own team and nobody else', ok);
  perform pg_temp.ok('privacy: head counts only for the zone you''re standing in', counts);
  perform pg_temp.ok('privacy: how the vote is going, only for the team that votes', votes);
  perform pg_temp.ok('privacy: the vote push names no spot but the one that''s closing', (select body !~ 'Pond|Oak|Slide|Field' from pg_temp.last('zone_vote')));
  perform pg_temp.ok('privacy: a tap says nothing about people', (select array_agg(k order by k) from jsonb_object_keys(pg_temp.tap(pg_temp.id('x'), 2, 1, 3)) k) = array['battle','counted','meter','owner']);
end $$;
select pg_temp.ok('me: team, zone and totals', pg_temp.st(pg_temp.id('x'), 4)->'me' = '{"team":"blue","zone_id":2,"zones_taken":0,"zone_time_s":0,"taps":0}');
select pg_temp.ok('me: a spot that isn''t live isn''t a zone', pg_temp.st(pg_temp.id('x'), 6)->'me'->'zone_id' = 'null');
select pg_temp.ok('in a zone: the counts and the bar', pg_temp.sz1(pg_temp.id('x'), 2, 1) @> '{"blue":1,"gold":2,"taking":null,"battle":{}}');
select pg_temp.ok('watching organizer: everyone and every count, no team', (select s->'me' = 'null' and (s->>'organizer_view')::boolean and jsonb_array_length(s->'people') = 6
  and (s->'zones'->1->>'blue')::int = 1 and (s->'zones'->2->>'gold')::int = 1 from (select pg_temp.st(pg_temp.id('x'), 1) s) x));
select pg_temp.fails('state: not for outsiders', format('select pg_temp.st(%L, 8)', pg_temp.id('x')), 'You''re not in this game');
select pg_temp.fails('zones: not for outsiders', format('select pg_temp.as_user(8), public.game_zones(%L)', pg_temp.id('x')), 'You''re not in this game');
-- An organizer who plays is only a player.
insert into public.game_players(game_id, user_id) values (pg_temp.id('x'), pg_temp.u(1));
insert into public.game_roles(game_id, user_id, role) select pg_temp.id('x'), pg_temp.u(1), case when team = 'blue' then 'gold' else 'blue' end::public.player_role from public.hot_zone_rounds where game_id = pg_temp.id('x');
insert into public.hot_zone_players(game_id, user_id) values (pg_temp.id('x'), pg_temp.u(1));
select pg_temp.ok('playing organizer: only their own team, and not the other team''s vote', (select not (s->>'organizer_view')::boolean and jsonb_array_length(s->'people') = 3 and s->'zones'->1->>'blue' is null
  and s->'me'->>'team' <> s->'vote'->>'team' and not s->'vote' ? 'tally' from (select pg_temp.st(pg_temp.id('x'), 1) s) x));
set local role authenticated;
select pg_temp.as_user(2);
select pg_temp.ok('the old map and positions table give nothing', not exists(select 1 from public.visible_positions(pg_temp.id('x'))));
select pg_temp.ok('players can''t read the other team''s roster', (select count(*) = 1 from public.game_roles where game_id = pg_temp.id('x')));
reset role;

-- ---------- the end ----------
select pg_temp.live('e', '{"takeS":20,"zoneOpenMin":10}');
select pg_temp.put(pg_temp.id('e'), array[1, 2]);
select pg_temp.stand(pg_temp.id('e'), 3, 1); select pg_temp.stand(pg_temp.id('e'), 5, 1);
select pg_temp.fast(pg_temp.id('e'), 10); select pg_temp.fast(pg_temp.id('e'), 30); select pg_temp.fast(pg_temp.id('e'), 40);
select pg_temp.stand(pg_temp.id('e'), 5, 0); select pg_temp.stand(pg_temp.id('e'), 4, 2);
select pg_temp.fast(pg_temp.id('e'), 50); select pg_temp.fast(pg_temp.id('e'), 70);
select pg_temp.stand(pg_temp.id('e'), 3, 0); select pg_temp.stand(pg_temp.id('e'), 4, 0);
select pg_temp.fast(pg_temp.id('e'), 71);
select pg_temp.ok('results: nothing until it''s over', pg_temp.res(pg_temp.id('e'), 3) is null);
update public.hot_zone_games set blue = 655, gold = 702 where game_id = pg_temp.id('e');
insert into public.hot_zone_rounds(game_id, round, team, opened_s, closes_s, zone_id, until_s, closing_zone_id, votes) values (pg_temp.id('e'), 1, 'blue', 270, 300, 3, 900, 1, 2),
  (pg_temp.id('e'), 2, 'gold', 570, 600, 4, 1200, 2, 0), (pg_temp.id('e'), 3, 'gold', 870, 900, 1, 1200, 3, 1);
update public.hot_zone_players set taps = 40 where game_id = pg_temp.id('e') and user_id = pg_temp.u(3);
update public.hot_zone_games set last_el = 1200 where game_id = pg_temp.id('e');
select pg_temp.fast(pg_temp.id('e'), 1200);
select pg_temp.ok('end: the winner first', (select status = 'FINISHED' and end_reason = 'Gold wins 702 to 655' from public.games where id = pg_temp.id('e')));
select pg_temp.ok('end: push', (select body = 'Gold wins 702 to 655. Tap to see the results.' from pg_temp.last('game_over')));
select pg_temp.ok('results: headline and your own numbers', (select r->>'winner' = 'gold' and r->'score' = '{"blue":655,"gold":702}' and r->>'mode' = 'hot_zone'
  and r->'me' = '{"team":"gold","zones_taken":1,"zone_time_s":60,"taps":40}' from (select pg_temp.res(pg_temp.id('e'), 3) r) x));
select pg_temp.ok('results: ranked by zones taken, then time in zones, equal shares the place',
  (select string_agg(concat_ws(' ', right(p->>'user_id', 1), p->>'team', p->>'zones_taken', p->>'zone_time_s', p->>'taps', p->>'place'), ', ' order by n)
     = '3 gold 1 60 40 1, 5 gold 1 30 0 2, 4 blue 1 20 0 3, 2 blue 0 0 0 4, 6 blue 0 0 0 4, 7 gold 0 0 0 4' from jsonb_array_elements(pg_temp.res(pg_temp.id('e'), 3)->'players') with ordinality x(p, n)));
select pg_temp.ok('results: the zones a team called, in order', pg_temp.res(pg_temp.id('e'), 2)->'hot_zones'
  = '[{"zone":"Slide","called_by":"blue","at_s":300},{"zone":"Bridge","called_by":"gold","at_s":900}]');
select pg_temp.ok('results: the organizer has no numbers of their own, and nobody''s location is in there',
  (select r->'me' = 'null' and r::text not like '%"lat"%' from (select pg_temp.res(pg_temp.id('e'), 1) r) x));
select pg_temp.fails('results: not for outsiders', format('select pg_temp.res(%L, 8)', pg_temp.id('e')), 'You''re not in this game');
select pg_temp.as_user(3);
select pg_temp.ok('tap: after it''s over counts nothing, without an error', pg_temp.tap(pg_temp.id('e'), 3, 1, 9) @> '{"counted":0,"battle":false}');
select pg_temp.fails('vote: not after it''s over', format('select public.hot_zone_vote(%L, 1)', pg_temp.id('e')), 'This game is over');
-- Stopped early by the organizer.
select pg_temp.as_user(1);
select public.terminate_game(pg_temp.id('p'), 'Rain');
select pg_temp.ok('stopped early: results with the score so far', (select r->>'winner' = 'blue' and r->>'end_reason' = 'Rain' from (select pg_temp.res(pg_temp.id('p'), 2) r) x));

-- ---------- a real phone's path: report, then state ----------
select pg_temp.live('phone');
select pg_temp.put(pg_temp.id('phone'), array[1, 2]);
set local role authenticated;
do $$ declare i int; begin
  for i in 0..5 loop
    set local role postgres;
    perform pg_temp.play_to(pg_temp.id('phone'), 5 + i * 5);
    set local role authenticated;
    perform pg_temp.as_user(2);
    perform public.report_location(pg_temp.id('phone'), 40.2338, -111.6585, 8, now());
  end loop;
end $$;
select pg_temp.ok('reporting a location every 5 s is enough to take a zone', (select s->'zones'->0->>'owner' = 'blue' and s->'zones'->0->>'id' = '1' and (s->'me'->>'zones_taken')::int = 1 from (select pg_temp.st(pg_temp.id('phone'), 2) s) x));
reset role;

-- ---------- deleting ----------
select pg_temp.fast(pg_temp.id('v'), 880);
insert into public.hot_zone_ballots select pg_temp.id('v'), 3, pg_temp.u(5), id from public.hot_zone_zones where game_id = pg_temp.id('v') and lane is null limit 1;
select pg_temp.as_user(5);
select public.delete_account();
select pg_temp.ok('deleting an account takes its votes and numbers with it', not exists(select 1 from public.hot_zone_ballots where user_id = pg_temp.u(5))
  and not exists(select 1 from public.hot_zone_players where user_id = pg_temp.u(5)) and exists(select 1 from public.hot_zone_rounds where game_id = pg_temp.id('v')));
select pg_temp.fast(pg_temp.id('v'), 905);
select pg_temp.ok('and the game goes on', (select last_el = 905 from public.hot_zone_games where game_id = pg_temp.id('v')));
select pg_temp.as_user(1);
select public.delete_game(pg_temp.id('e'));
select pg_temp.ok('deleting a game takes everything with it', not exists(select 1 from public.hot_zone_zones where game_id = pg_temp.id('e'))
  and not exists(select 1 from public.hot_zone_games where game_id = pg_temp.id('e')) and not exists(select 1 from public.hot_zone_players where game_id = pg_temp.id('e'))
  and not exists(select 1 from public.hot_zone_rounds where game_id = pg_temp.id('e')));

-- ---------- who may call what ----------
select pg_temp.ok('private: ' || f, not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'))
  from unnest(array['public.hot_zone_problem(uuid)', 'public.hot_zone_inside(uuid)', 'public.hot_zone_close_at(jsonb, int)', 'public.hot_zone_start(uuid, int)',
    'public.hot_zone_tick(uuid, double precision)', 'public.hot_zone_end_reason(uuid)', 'public.hot_zone_state(uuid, uuid, boolean)', 'public.hot_zone_results(uuid, uuid)']) f;
select pg_temp.ok('signed-in only: ' || f, has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'))
  from unnest(array['public.set_zones(uuid, jsonb)', 'public.game_zones(uuid)', 'public.shuffle_teams(uuid)', 'public.hot_zone_vote(uuid, int)', 'public.hot_zone_tap(uuid, int, int)']) f;
select pg_temp.ok('private table: ' || relname, relrowsecurity and not has_table_privilege('authenticated', oid, 'select, insert, update, delete')
    and not has_table_privilege('anon', oid, 'select, insert, update, delete') and not exists(select 1 from pg_policies where tablename = relname)
    and not exists(select 1 from pg_publication_tables where tablename = relname))
  from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and relname like 'hot\_zone\_%';

do $$ begin
  raise exception 'TEST RESULTS %', (select json_agg(json_build_object('check', check_name, 'result', result) order by at) from out);
end $$;
rollback;
