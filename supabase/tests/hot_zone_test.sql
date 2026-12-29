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
create function pg_temp.last(kind_ text) returns public.push_outbox language sql as $$
  select * from public.push_outbox where kind = kind_ order by ctid desc limit 1 $$;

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
-- Five zones 100 m apart around the start point, 20 m wide. `n` of them, `spread` metres out.
create function pg_temp.spots(n int, spread double precision default 100) returns jsonb language sql as $$
  select jsonb_agg(jsonb_build_object('name', (array['Bridge','Oak','Slide','Pond','Field','Gate','Steps','Extra'])[i],
      'lat', 40.2338 + spread / 111195 * (array[0,1,-1,0,0,0.7,-0.7,0.7])[i],
      'lng', -111.6585 + spread / (111195 * cos(radians(40.2338))) * (array[0,0,0,1,-1,0.7,-0.7,-0.7])[i]) order by i)
    from generate_series(1, n) i $$;
-- A game in the lobby with players 2..7: evens on Blue, odds on Gold.
create function pg_temp.new_game(k_ text, cfg jsonb default '{}', zones int default 3) returns uuid language plpgsql as $$
declare gid uuid; i int;
begin
  perform pg_temp.as_user(1);
  gid := public.create_game('Zone Night ' || k_, 'instant', null, 'Provo', '{"minPlayers":2}'::jsonb || cfg, 'hot_zone');
  insert into ids values (k_, gid);
  perform public.set_start_point(gid, 40.2338, -111.6585, 230);
  perform public.set_zones(gid, pg_temp.spots(zones));
  for i in 2..7 loop
    perform pg_temp.as_user(i);
    perform public.join_game((select join_code from public.games where id = gid), array['hot_zone']);
  end loop;
  perform pg_temp.as_user(1);
  for i in 2..7 loop
    perform public.set_player_role(gid, pg_temp.u(i), case when i % 2 = 0 then 'blue' else 'gold' end::public.player_role);
  end loop;
  perform public.open_lobby(gid);
  return gid;
end $$;
create function pg_temp.live(k_ text, cfg jsonb default '{}', zones int default 3) returns uuid language plpgsql as $$
declare gid uuid := pg_temp.new_game(k_, cfg, zones); i int;
begin
  perform public.start_game(gid);
  for i in 2..7 loop perform pg_temp.stand(gid, i, 0); end loop;
  perform pg_temp.fast(gid, 0);
  return gid;
end $$;

-- ---------- zones ----------
set local role authenticated;
select pg_temp.as_user(1);
insert into ids values ('s', public.create_game('Setup Night', 'instant', null, 'Provo', '{"minPlayers":2}', 'hot_zone'));
insert into ids values ('sard', public.create_game('Fish Night', 'instant', null, 'Provo'));
create function pg_temp.sz(z jsonb, k_ text default 's') returns text language sql as $$
  select format('select public.set_zones(%L, %L::jsonb)', pg_temp.id(k_), z) $$;
select pg_temp.fails('zones: need the start point first', pg_temp.sz(pg_temp.spots(3)), 'Set the start point first');
select public.set_start_point(pg_temp.id('s'), 40.2338, -111.6585, 230);
select pg_temp.fails('zones: not for Sardines', pg_temp.sz(pg_temp.spots(3), 'sard'), 'Zones are only for Hot Zone');
select pg_temp.fails('teams: not for Sardines', format('select public.shuffle_teams(%L)', pg_temp.id('sard')), 'Teams are only for Hot Zone');
select pg_temp.ok('zones: none for Sardines', public.game_zones(pg_temp.id('sard')) = '[]');
select pg_temp.fails('zones: two is too few', pg_temp.sz(pg_temp.spots(2)), 'Pick 3 to 7 zones');
select pg_temp.fails('zones: eight is too many', pg_temp.sz(pg_temp.spots(8)), 'Pick 3 to 7 zones');
select pg_temp.fails('zones: not a list', pg_temp.sz('{"a":1}'), 'Pick 3 to 7 zones');
select pg_temp.fails('zones: nothing sent', format('select public.set_zones(%L, null)', pg_temp.id('s')), 'Pick 3 to 7 zones');
select pg_temp.fails('zones: odd entries', pg_temp.sz('[1,2,3]'), 'Zone 1 is missing%');
select pg_temp.fails('zones: a blank name', pg_temp.sz(jsonb_set(pg_temp.spots(3), '{1,name}', '"  "')), 'Zone names need 1 to 16%');
select pg_temp.fails('zones: a 17-character name', pg_temp.sz(jsonb_set(pg_temp.spots(3), '{1,name}', '"12345678901234567"')), 'Zone names need 1 to 16%');
select pg_temp.fails('zones: the same name twice', pg_temp.sz(jsonb_set(pg_temp.spots(3), '{1,name}', '" bridge "')), 'Two zones are called bridge%');
select pg_temp.fails('zones: no place', pg_temp.sz(pg_temp.spots(3) #- '{2,lat}'), 'Slide needs a place%');
select pg_temp.fails('zones: a place as text', pg_temp.sz(jsonb_set(pg_temp.spots(3), '{2,lat}', '"40"')), 'Slide needs a place%');
select pg_temp.fails('zones: off the earth', pg_temp.sz(jsonb_set(pg_temp.spots(3), '{2,lat}', '1e400')), 'Slide needs a place%');
select pg_temp.fails('zones: partly outside the area', pg_temp.sz(pg_temp.spots(3, 215)), 'Oak isn''t fully inside%');
select pg_temp.fails('zones: too close together', pg_temp.sz(pg_temp.spots(3, 45)), 'Bridge and Oak are too close together. Their centers need to be at least 170 feet apart.');
select pg_temp.ok('zones: nothing was saved by a refused list', public.game_zones(pg_temp.id('s')) = '[]');
select public.set_zones(pg_temp.id('s'), pg_temp.spots(3, 210));
select public.set_zones(pg_temp.id('s'), pg_temp.spots(3, 50));
select public.set_zones(pg_temp.id('s'), pg_temp.spots(7));
select public.set_zones(pg_temp.id('s'), jsonb_set(pg_temp.spots(3), '{0,name}', '" Old bridge "'));
select pg_temp.ok('zones: saving again replaces them, numbered in order, names tidied',
  (select jsonb_array_length(z) = 3 and z->0->>'name' = 'Old bridge' and (z->0->>'id')::int = 1 and (z->2->>'id')::int = 3
     and (z->1->>'radius_m')::int = 20 and (z->0->>'lat')::float8 = 40.2338 from (select public.game_zones(pg_temp.id('s')) z) x));
select pg_temp.as_user(9);
select pg_temp.fails('zones: another organizer can''t set them', pg_temp.sz(pg_temp.spots(3)), 'Only this game''s organizer%');
select pg_temp.fails('zones: another organizer can''t read them', format('select public.game_zones(%L)', pg_temp.id('s')), 'You''re not in this game');
select pg_temp.fails('teams: another organizer can''t shuffle', format('select public.shuffle_teams(%L)', pg_temp.id('s')), 'Only this game''s organizer%');

-- ---------- teams and starting ----------
do $$ declare i int; begin
  for i in 2..6 loop
    perform pg_temp.as_user(i);
    perform public.join_game((select join_code from public.games where id = pg_temp.id('s')), array['hot_zone']);
  end loop;
end $$;
select pg_temp.ok('zones: a player can read them', jsonb_array_length(public.game_zones(pg_temp.id('s'))) = 3);
select pg_temp.fails('zones: a player can''t set them', pg_temp.sz(pg_temp.spots(3)), 'Only this game''s organizer%');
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
select pg_temp.fails('zones: locked once it starts', pg_temp.sz(pg_temp.spots(3)), 'Zones are locked%');
select pg_temp.fails('teams: locked once it starts', format('select public.shuffle_teams(%L)', pg_temp.id('s')), 'Teams are locked%');
insert into ids values ('none', public.create_game('No Zones', 'instant', null, '', '{"minPlayers":2}', 'hot_zone'));
insert into public.game_players(game_id, user_id) select pg_temp.id('none'), pg_temp.u(i) from generate_series(2, 3) i;
insert into public.game_roles(game_id, user_id) select pg_temp.id('none'), pg_temp.u(i) from generate_series(2, 3) i;
select public.set_start_point(pg_temp.id('none'), 40.2338, -111.6585, 230);
select public.open_lobby(pg_temp.id('none'));
select pg_temp.fails('start: refused without zones', pg_temp.go('none'), 'Place 3 to 7 zones first');

-- During the countdown.
select pg_temp.stand(pg_temp.id('s'), i, 1) from generate_series(2, 5) i;
select pg_temp.ok('countdown: zones and teams, no score, and nothing about the other team',
  (select s->>'phase' = 'countdown' and s->'score' = '{"blue":0,"gold":0}' and s->'teams' = '{"blue":2,"gold":2}' and jsonb_array_length(s->'zones') = 3
     and jsonb_array_length(s->'people') = 2 and not (s->'zones'->0->>'contested')::boolean and s->'vote' = 'null' from (select pg_temp.st(pg_temp.id('s'), 2) s) x));

-- ---------- taking a zone ----------
select pg_temp.live('a');
select pg_temp.stand(pg_temp.id('a'), 2, 1);
select pg_temp.fast(pg_temp.id('a'), 10);
select pg_temp.ok('take: the timer starts when they''re seen there', (select owner is null and taking = 'blue' and taking_since = 10 from pg_temp.zone(pg_temp.id('a'), 1)));
select pg_temp.fast(pg_temp.id('a'), 29);
select pg_temp.ok('take: not yet at 19 s', (select owner is null from pg_temp.zone(pg_temp.id('a'), 1)));
select pg_temp.ok('take: progress is sent', (select (z->>'taking_s')::numeric = 19 and z->>'taking' = 'blue' and z->>'owner' is null from (select pg_temp.st(pg_temp.id('a'), 3)->'zones'->0 z) x));
select pg_temp.fast(pg_temp.id('a'), 30);
select pg_temp.ok('take: taken at 20 s', (select owner = 'blue' and taking is null and taking_since is null from pg_temp.zone(pg_temp.id('a'), 1)));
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

-- Ties and lost leads.
select pg_temp.stand(pg_temp.id('a'), 3, 1);
select pg_temp.fast(pg_temp.id('a'), 60);
select pg_temp.stand(pg_temp.id('a'), 2, 1);
select pg_temp.ok('contested: both teams inside', (select (z->>'contested')::boolean from (select pg_temp.st(pg_temp.id('a'), 2)->'zones'->0 z) x));
select pg_temp.fast(pg_temp.id('a'), 79);
select pg_temp.ok('take: a tie stops the timer', (select owner = 'blue' and taking is null from pg_temp.zone(pg_temp.id('a'), 1)));
select pg_temp.stand(pg_temp.id('a'), 5, 1);
select pg_temp.fast(pg_temp.id('a'), 81);
select pg_temp.fast(pg_temp.id('a'), 100);
select pg_temp.ok('take: and it starts over after the tie', (select owner = 'blue' and taking = 'gold' and taking_since = 81 from pg_temp.zone(pg_temp.id('a'), 1)));
select pg_temp.fast(pg_temp.id('a'), 101);
select pg_temp.ok('take: two beat one, and the zone changes hands', (select owner = 'gold' from pg_temp.zone(pg_temp.id('a'), 1)));
select pg_temp.ok('zones taken: only for people who were there, on the team that took it',
  (select string_agg(right(user_id::text, 1) || ':' || zones_taken, ' ' order by user_id) = '2:1 3:1 4:0 5:1 6:0 7:0' from public.hot_zone_players where game_id = pg_temp.id('a')));

-- The lead changes hands while nobody owns it.
select pg_temp.stand(pg_temp.id('a'), 2, 2);
select pg_temp.fast(pg_temp.id('a'), 105);
select pg_temp.stand(pg_temp.id('a'), 3, 2); select pg_temp.stand(pg_temp.id('a'), 5, 2);
select pg_temp.fast(pg_temp.id('a'), 120);
select pg_temp.ok('take: losing the lead gives the other team a fresh timer', (select owner is null and taking = 'gold' and taking_since = 120 from pg_temp.zone(pg_temp.id('a'), 2)));
select pg_temp.stand(pg_temp.id('a'), 3, 0); select pg_temp.stand(pg_temp.id('a'), 5, 0);
select pg_temp.fast(pg_temp.id('a'), 126);
select pg_temp.fast(pg_temp.id('a'), 145.9);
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

-- ---------- time in zones ----------
select pg_temp.live('t');
select pg_temp.stand(pg_temp.id('t'), 2, 1);
select pg_temp.fast(pg_temp.id('t'), 10);
select pg_temp.fast(pg_temp.id('t'), 15);
select pg_temp.fast(pg_temp.id('t'), 22.5);
select pg_temp.stand(pg_temp.id('t'), 2, 0);
select pg_temp.fast(pg_temp.id('t'), 30);
select pg_temp.fast(pg_temp.id('t'), 40);
select pg_temp.ok('zone time: only while inside', (select zone_time_s = 12.5 and zone_id is null from public.hot_zone_players where game_id = pg_temp.id('t') and user_id = pg_temp.u(2)));
select pg_temp.stand(pg_temp.id('t'), 2, 1);
select pg_temp.fast(pg_temp.id('t'), 50);
select pg_temp.fast(pg_temp.id('t'), 200);
select pg_temp.ok('a long gap between ticks proves nothing: no zone time, and the timer starts over',
  (select zone_time_s = 12.5 from public.hot_zone_players where game_id = pg_temp.id('t') and user_id = pg_temp.u(2))
  and (select owner is null and taking = 'blue' and taking_since = 200 from pg_temp.zone(pg_temp.id('t'), 1)));

-- ---------- late ticks change nothing ----------
-- Blue holds all three zones, so whichever is hot, the whole game's score is fixed:
-- taken at 20 s, 236 slots of 3 points, plus 2 more in each of the 36 + 36 + 32 hot slots.
do $$ declare k text; step double precision; el double precision; gid uuid;
begin
  foreach step in array array[1, 7.3, 50] loop
    k := 'step' || step;
    gid := pg_temp.live(k);
    perform pg_temp.stand(gid, 2, 1); perform pg_temp.stand(gid, 4, 2); perform pg_temp.stand(gid, 6, 3);
    update public.hot_zone_games set last_el = null where game_id = gid;
    el := 0;
    while el < 1200 loop perform pg_temp.fast(gid, el); el := el + step; end loop;
    perform pg_temp.fast(gid, 1215);
    perform pg_temp.ok('a tick every ' || step || ' s: the same score', pg_temp.score(gid) = '916-0');
    perform pg_temp.ok('a tick every ' || step || ' s: the same votes and hot zones',
      (select string_agg(concat_ws(' ', team, opened_s, closes_s, until_s), ', ' order by round)
              = 'gold 600 620 800, gold 840 860 1040, gold 1020 1040 1200' from public.hot_zone_rounds where game_id = gid));
    perform pg_temp.ok('a tick every ' || step || ' s: finished', (select status = 'FINISHED' and end_reason = 'Blue wins 916 to 0' from public.games where id = gid));
  end loop;
end $$;
-- One tick that skips every vote.
select pg_temp.live('skip');
select pg_temp.stand(pg_temp.id('skip'), 2, 1); select pg_temp.stand(pg_temp.id('skip'), 4, 2); select pg_temp.stand(pg_temp.id('skip'), 6, 3);
select pg_temp.fast(pg_temp.id('skip'), 100); select pg_temp.fast(pg_temp.id('skip'), 120);
select pg_temp.fast(pg_temp.id('skip'), 1200);
select pg_temp.ok('one tick from 120 s to the end: nothing lost', pg_temp.score(pg_temp.id('skip')) = '856-0'
  and (select count(*) = 3 and count(zone_id) = 3 from public.hot_zone_rounds where game_id = pg_temp.id('skip')));
select pg_temp.ok('votes nobody could answer aren''t announced', not exists(select 1 from public.push_outbox where game_id = pg_temp.id('skip') and kind in ('zone_vote','moment')));
-- Never ticked until it was over.
select pg_temp.new_game('cold'); select public.start_game(pg_temp.id('cold'));
select pg_temp.fast(pg_temp.id('cold'), 1300);
select pg_temp.ok('never ticked until the end: a clean tie', (select status = 'FINISHED' and end_reason = 'Tied at 0' from public.games where id = pg_temp.id('cold')));
select pg_temp.ok('results: a tie', (select r->>'winner' = 'tie' and jsonb_array_length(r->'hot_zones') = 3 from (select pg_temp.res(pg_temp.id('cold'), 2) r) x));
-- A 1-minute game: votes are shortened so they never overlap.
select pg_temp.live('short', '{"durationMin":1}');
select pg_temp.fast(pg_temp.id('short'), 60);
select pg_temp.ok('a very short game keeps its votes in order',
  (select string_agg(concat_ws(' ', opened_s, closes_s, until_s), ', ' order by round) = '30 39 48, 42 51 60, 51 60 60' from public.hot_zone_rounds where game_id = pg_temp.id('short')));

-- ---------- votes ----------
select pg_temp.live('v', '{}', 5);
create function pg_temp.vt(z int) returns text language sql as $$ select format('select public.hot_zone_vote(%L, %s)', pg_temp.id('v'), z) $$;
-- Blue takes Bridge, so Gold is behind.
select pg_temp.stand(pg_temp.id('v'), 2, 1);
select pg_temp.fast(pg_temp.id('v'), 100); select pg_temp.fast(pg_temp.id('v'), 120);
select pg_temp.stand(pg_temp.id('v'), i, 0) from generate_series(2, 7) i;
select pg_temp.fast(pg_temp.id('v'), 599);
select pg_temp.as_user(3);
select pg_temp.fails('vote: none before halfway', pg_temp.vt(2), 'There''s no vote right now');
select pg_temp.ok('vote: when the next one opens', (select (s->>'next_vote_s')::numeric = 600 and s->'vote' = 'null' from (select pg_temp.st(pg_temp.id('v'), 3) s) x));
select pg_temp.fast(pg_temp.id('v'), 602);
select pg_temp.ok('vote: the team behind votes, for 20 s', (select team = 'gold' and opened_s = 600 and closes_s = 620 and zone_id is null from public.hot_zone_rounds where game_id = pg_temp.id('v')));
select pg_temp.ok('vote push: only to the team that votes, saying how long is left',
  (select user_ids @> array[pg_temp.u(3), pg_temp.u(5), pg_temp.u(7)] and cardinality(user_ids) = 3 and body = 'Gold picks the next hot zone. You have 18 seconds to vote.' from pg_temp.last('zone_vote')));
set local role authenticated;
select pg_temp.as_user(3); select public.hot_zone_vote(pg_temp.id('v'), 2);
select pg_temp.as_user(5); select public.hot_zone_vote(pg_temp.id('v'), 1);
select public.hot_zone_vote(gid => pg_temp.id('v'), zone_id => 4);
select pg_temp.as_user(7); select public.hot_zone_vote(pg_temp.id('v'), 4);
select pg_temp.fails('vote: a zone that isn''t there', pg_temp.vt(6), 'Pick one of the zones%');
select pg_temp.fails('vote: no zone', format('select public.hot_zone_vote(%L, null)', pg_temp.id('v')), 'Pick one of the zones%');
select pg_temp.as_user(2); select pg_temp.fails('vote: not the team that''s ahead', pg_temp.vt(1), 'Only Gold votes this time');
select pg_temp.as_user(1); select pg_temp.fails('vote: not a watching organizer', pg_temp.vt(1), 'You''re not in this game');
select pg_temp.as_user(8); select pg_temp.fails('vote: not an outsider', pg_temp.vt(1), 'You''re not in this game');
reset role;
select pg_temp.ok('vote: the voting team sees the count, and a changed vote counts once',
  (select v->'tally' = '[{"zone_id":1,"votes":0},{"zone_id":2,"votes":1},{"zone_id":3,"votes":0},{"zone_id":4,"votes":2},{"zone_id":5,"votes":0}]'
     and (v->>'my_vote')::int = 4 and v->>'team' = 'gold' and (v->>'closes_at_s')::numeric = 620 and (v->>'round')::int = 1 from (select pg_temp.st(pg_temp.id('v'), 5)->'vote' v) x));
select pg_temp.ok('vote: the other team and the organizer only learn that it''s happening',
  pg_temp.st(pg_temp.id('v'), 2)->'vote' = '{"round":1,"team":"gold","closes_at_s":620}' and pg_temp.st(pg_temp.id('v'), 1)->'vote' = '{"round":1,"team":"gold","closes_at_s":620}');

-- A pause in the middle of the vote.
select pg_temp.fast(pg_temp.id('v'), 610);
select pg_temp.as_user(1); select public.pause_game(pg_temp.id('v'), 'Break');
select pg_temp.as_user(3); select pg_temp.fails('vote: not while paused', pg_temp.vt(1), 'The game is paused');
select pg_temp.ok('paused: no vote, zones or people are sent', (select s->>'phase' = 'paused' and not s ?| array['vote','zones','people','me','score','hot'] from (select pg_temp.st(pg_temp.id('v'), 3) s) x));
select pg_temp.as_user(1); select public.resume_game(pg_temp.id('v'));
select pg_temp.paused_for(pg_temp.id('v'), 7);
select pg_temp.ok('vote: still open after a 7-minute pause, with the same time left',
  (select (s->>'elapsed_s')::numeric = 610 and (s->'vote'->>'closes_at_s')::numeric = 620 and (s->'vote'->>'my_vote')::int = 2 from (select pg_temp.st(pg_temp.id('v'), 3) s) x));
-- The clock runs out between two ticks.
select pg_temp.play_to(pg_temp.id('v'), 620);
insert into public.mode_ticks values (pg_temp.id('v'), now());
select pg_temp.as_user(3);
select pg_temp.fails('vote: too late, even if the server hasn''t counted yet', pg_temp.vt(1), 'There''s no vote right now');
select pg_temp.ok('vote: gone from the screen on time', pg_temp.st(pg_temp.id('v'), 3)->'vote' = 'null');
select pg_temp.fast(pg_temp.id('v'), 621);
select pg_temp.ok('hot: most votes wins, for 15% of play', (select s->'hot' = '{"zone_id":4,"called_by":"gold","until_s":800}' and (s->'zones'->3->>'hot')::boolean
  and not (s->'zones'->0->>'hot')::boolean and (s->>'next_vote_s')::numeric = 840 from (select pg_temp.st(pg_temp.id('v'), 2) s) x));
select pg_temp.ok('hot push: everyone, once', (select title = '🔥 Pond is the hot zone' and body = 'Gold called it. It scores triple for the next 3 minutes.'
  and cardinality(user_ids) = 6 from pg_temp.last('moment')));

-- Scoring while hot, with a pause inside it.
select pg_temp.stand(pg_temp.id('v'), 3, 4);
select pg_temp.fast(pg_temp.id('v'), 700); select pg_temp.fast(pg_temp.id('v'), 720);
select pg_temp.ok('hot: not paid until it''s taken', pg_temp.score(pg_temp.id('v')) = '120-0');
select pg_temp.fast(pg_temp.id('v'), 750);
select pg_temp.ok('hot: triple while held', pg_temp.score(pg_temp.id('v')) = '126-18');
select pg_temp.paused_for(pg_temp.id('v'), 10);
select pg_temp.fast(pg_temp.id('v'), 799);
select pg_temp.ok('hot: a pause doesn''t use it up', (select (s->'hot'->>'zone_id')::int = 4 and s->'score' = '{"blue":135,"gold":45}' from (select pg_temp.st(pg_temp.id('v'), 2) s) x));
select pg_temp.fast(pg_temp.id('v'), 800.5);
select pg_temp.ok('hot: over at 800 s, with the last slot still triple', (select s->'hot' = 'null' and s->'score' = '{"blue":136,"gold":48}' from (select pg_temp.st(pg_temp.id('v'), 2) s) x));
select pg_temp.fast(pg_temp.id('v'), 810);
select pg_temp.ok('hot: back to 1 point after', pg_temp.score(pg_temp.id('v')) = '138-50');

-- A tied vote goes to one of the tied zones, at random. No votes: any zone.
create function pg_temp.draw(ballots int[]) returns int[] language plpgsql as $$
declare got int[] := '{}'; r int; j int;
begin
  for j in 1..60 loop
    delete from public.hot_zone_rounds where game_id = pg_temp.id('v') and round > 1;
    insert into public.hot_zone_rounds(game_id, round, team, opened_s, closes_s) values (pg_temp.id('v'), 2, 'gold', 840, 860);
    insert into public.hot_zone_ballots select pg_temp.id('v'), 2, pg_temp.u(1 + 2 * i::int), z from unnest(ballots) with ordinality b(z, i);
    update public.hot_zone_games set last_el = 859 where game_id = pg_temp.id('v');
    perform pg_temp.fast(pg_temp.id('v'), 861);
    select zone_id into r from public.hot_zone_rounds where game_id = pg_temp.id('v') and round = 2;
    got := got || r;
  end loop;
  return (select array_agg(distinct x order by x) from unnest(got) x);
end $$;
select pg_temp.ok('vote: a tie is broken at random between the tied zones', pg_temp.draw(array[2, 5]) = array[2, 5]);
select pg_temp.ok('vote: nobody voted, so any zone', pg_temp.draw('{}') = array[1, 2, 3, 4, 5]);
update public.game_players set status = 'removed' where game_id = pg_temp.id('v') and user_id in (pg_temp.u(3), pg_temp.u(5));
select pg_temp.ok('vote: a removed player''s vote doesn''t count', pg_temp.draw(array[2, 2, 5]) = array[5]);
update public.game_players set status = 'joined' where game_id = pg_temp.id('v');
select pg_temp.ok('hot push: once per vote', (select count(*) = 2 from public.push_outbox where game_id = pg_temp.id('v') and kind = 'moment'));

-- Level scores: either team can be asked.
do $$ declare got text[] := '{}'; i int; gid uuid := pg_temp.live('even'); begin
  for i in 1..40 loop
    delete from public.hot_zone_rounds where game_id = gid;
    update public.hot_zone_games set last_el = 599 where game_id = gid;
    perform pg_temp.fast(gid, 600);
    got := got || (select team::text from public.hot_zone_rounds where game_id = gid);
  end loop;
  perform pg_temp.ok('vote: level scores pick a team at random', 'blue' = any(got) and 'gold' = any(got));
end $$;
-- The next vote opens while the zone before is still hot (85% against 70% + 20 s + 15%).
select pg_temp.live('both');
select pg_temp.fast(pg_temp.id('both'), 1025);
select pg_temp.ok('a vote can be open while a zone is hot', (select s->'hot'->>'until_s' = '1040' and s->'vote'->>'round' = '3' and s->'next_vote_s' = 'null'
  from (select pg_temp.st(pg_temp.id('both'), 2) s) x));

-- ---------- pauses in the middle of a takeover ----------
select pg_temp.live('p');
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
select pg_temp.live('x');
select pg_temp.stand(pg_temp.id('x'), 2, 1); select pg_temp.stand(pg_temp.id('x'), 4, 2); select pg_temp.stand(pg_temp.id('x'), 6, 0);
select pg_temp.stand(pg_temp.id('x'), 3, 1); select pg_temp.stand(pg_temp.id('x'), 5, 1); select pg_temp.stand(pg_temp.id('x'), 7, 3);
select pg_temp.fast(pg_temp.id('x'), 10);
do $$ declare i int; s jsonb; ok boolean := true; counts boolean := true; begin
  for i in 2..7 loop
    s := pg_temp.st(pg_temp.id('x'), i);
    ok := ok and (select count(*) = 3 and bool_and(right(p->>'user_id', 1)::int % 2 = i % 2)
                    and count(*) filter (where p->>'group' = 'me' and p->>'user_id' = pg_temp.u(i)::text) = 1
                    and count(*) filter (where p->>'group' = case when i % 2 = 0 then 'blue' else 'gold' end) = 2
                    from jsonb_array_elements(s->'people') p)
      -- Nowhere else in the reply either.
      and not exists(select 1 from generate_series(2, 7) o where o % 2 <> i % 2 and s::text like '%' || pg_temp.u(o) || '%');
    counts := counts and (select bool_and(case when z->'id' = s->'me'->'zone_id' then z->>'blue' is not null and z->>'gold' is not null
                                               else z->>'blue' is null and z->>'gold' is null end) from jsonb_array_elements(s->'zones') z);
  end loop;
  perform pg_temp.ok('privacy: every player gets their own team and nobody else', ok);
  perform pg_temp.ok('privacy: head counts only for the zone you''re standing in', counts);
end $$;
select pg_temp.ok('me: team, zone and totals', pg_temp.st(pg_temp.id('x'), 2)->'me' = '{"team":"blue","zone_id":1,"zones_taken":0,"zone_time_s":0}');
select pg_temp.ok('in a zone: the counts', (select (z->>'blue')::int = 1 and (z->>'gold')::int = 2 and z->>'taking' = 'gold' and (z->>'contested')::boolean from (select pg_temp.st(pg_temp.id('x'), 2)->'zones'->0 z) x));
select pg_temp.ok('watching organizer: everyone and every count, no team', (select s->'me' = 'null' and (s->>'organizer_view')::boolean and jsonb_array_length(s->'people') = 6
  and (s->'zones'->1->>'blue')::int = 1 and (s->'zones'->2->>'gold')::int = 1 from (select pg_temp.st(pg_temp.id('x'), 1) s) x));
select pg_temp.fails('state: not for outsiders', format('select pg_temp.st(%L, 8)', pg_temp.id('x')), 'You''re not in this game');
select pg_temp.fails('zones: not for outsiders', format('select pg_temp.as_user(8), public.game_zones(%L)', pg_temp.id('x')), 'You''re not in this game');
-- An organizer who plays is only a player.
insert into public.game_players(game_id, user_id) values (pg_temp.id('x'), pg_temp.u(1));
insert into public.game_roles(game_id, user_id, role) values (pg_temp.id('x'), pg_temp.u(1), 'gold');
insert into public.hot_zone_players(game_id, user_id) values (pg_temp.id('x'), pg_temp.u(1));
select pg_temp.ok('playing organizer: only their own team', (select not (s->>'organizer_view')::boolean and jsonb_array_length(s->'people') = 3 and s->'zones'->1->>'blue' is null
  and s->'me'->>'team' = 'gold' from (select pg_temp.st(pg_temp.id('x'), 1) s) x));
set local role authenticated;
select pg_temp.as_user(2);
select pg_temp.ok('the old map and positions table give nothing', not exists(select 1 from public.visible_positions(pg_temp.id('x'))));
select pg_temp.ok('players can''t read the other team''s roster', (select count(*) = 1 from public.game_roles where game_id = pg_temp.id('x')));
reset role;

-- ---------- the end ----------
select pg_temp.live('e');
select pg_temp.stand(pg_temp.id('e'), 3, 1); select pg_temp.stand(pg_temp.id('e'), 5, 1);
select pg_temp.fast(pg_temp.id('e'), 10); select pg_temp.fast(pg_temp.id('e'), 30); select pg_temp.fast(pg_temp.id('e'), 40);
select pg_temp.stand(pg_temp.id('e'), 5, 0); select pg_temp.stand(pg_temp.id('e'), 4, 2);
select pg_temp.fast(pg_temp.id('e'), 50); select pg_temp.fast(pg_temp.id('e'), 70);
select pg_temp.stand(pg_temp.id('e'), 3, 0); select pg_temp.stand(pg_temp.id('e'), 4, 0);
select pg_temp.fast(pg_temp.id('e'), 71);
select pg_temp.ok('results: nothing until it''s over', pg_temp.res(pg_temp.id('e'), 3) is null);
update public.hot_zone_games set blue = 655, gold = 702 where game_id = pg_temp.id('e');
insert into public.hot_zone_rounds values (pg_temp.id('e'), 1, 'blue', 600, 620, 2, 800), (pg_temp.id('e'), 2, 'gold', 840, 860, 3, 1040), (pg_temp.id('e'), 3, 'blue', 1020, 1040, 1, 1200);
update public.hot_zone_games set last_el = 1200 where game_id = pg_temp.id('e');
select pg_temp.fast(pg_temp.id('e'), 1200);
select pg_temp.ok('end: the winner first', (select status = 'FINISHED' and end_reason = 'Gold wins 702 to 655' from public.games where id = pg_temp.id('e')));
select pg_temp.ok('end: push', (select body = 'Gold wins 702 to 655. Tap to see the results.' from pg_temp.last('game_over')));
select pg_temp.ok('results: headline and your own numbers', (select r->>'winner' = 'gold' and r->'score' = '{"blue":655,"gold":702}' and r->>'mode' = 'hot_zone'
  and r->'me' = '{"team":"gold","zones_taken":1,"zone_time_s":60}' from (select pg_temp.res(pg_temp.id('e'), 3) r) x));
select pg_temp.ok('results: ranked by zones taken, then time in zones, equal shares the place',
  (select string_agg(concat_ws(' ', right(p->>'user_id', 1), p->>'team', p->>'zones_taken', p->>'zone_time_s', p->>'place'), ', ' order by n)
     = '3 gold 1 60 1, 5 gold 1 30 2, 4 blue 1 20 3, 2 blue 0 0 4, 6 blue 0 0 4, 7 gold 0 0 4' from jsonb_array_elements(pg_temp.res(pg_temp.id('e'), 3)->'players') with ordinality x(p, n)));
select pg_temp.ok('results: the hot zones in order', pg_temp.res(pg_temp.id('e'), 2)->'hot_zones'
  = '[{"zone":"Oak","called_by":"blue","at_s":620},{"zone":"Slide","called_by":"gold","at_s":860},{"zone":"Bridge","called_by":"blue","at_s":1040}]');
select pg_temp.ok('results: the organizer has no numbers of their own, and nobody''s location is in there',
  (select r->'me' = 'null' and r::text not like '%"lat"%' from (select pg_temp.res(pg_temp.id('e'), 1) r) x));
select pg_temp.fails('results: not for outsiders', format('select pg_temp.res(%L, 8)', pg_temp.id('e')), 'You''re not in this game');
select pg_temp.as_user(3);
select pg_temp.fails('vote: not after it''s over', format('select public.hot_zone_vote(%L, 1)', pg_temp.id('e')), 'This game is over');
-- Stopped early by the organizer.
select pg_temp.as_user(1);
select public.terminate_game(pg_temp.id('p'), 'Rain');
select pg_temp.ok('stopped early: results with the score so far', (select r->>'winner' = 'blue' and r->>'end_reason' = 'Rain' from (select pg_temp.res(pg_temp.id('p'), 2) r) x));

-- ---------- a real phone's path: report, then state ----------
select pg_temp.live('phone');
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
select pg_temp.ok('reporting a location every 5 s is enough to take a zone', (select s->'zones'->0->>'owner' = 'blue' and (s->'me'->>'zones_taken')::int = 1 from (select pg_temp.st(pg_temp.id('phone'), 2) s) x));
reset role;

-- ---------- deleting ----------
select pg_temp.fast(pg_temp.id('v'), 1025);
insert into public.hot_zone_ballots values (pg_temp.id('v'), 3, pg_temp.u(5), 1) on conflict do nothing;
select pg_temp.as_user(5);
select public.delete_account();
select pg_temp.ok('deleting an account takes its votes and numbers with it', not exists(select 1 from public.hot_zone_ballots where user_id = pg_temp.u(5))
  and not exists(select 1 from public.hot_zone_players where user_id = pg_temp.u(5)) and exists(select 1 from public.hot_zone_rounds where game_id = pg_temp.id('v')));
select pg_temp.fast(pg_temp.id('v'), 1050);
select pg_temp.ok('and the game goes on', (select last_el = 1050 from public.hot_zone_games where game_id = pg_temp.id('v')));
select pg_temp.as_user(1);
select public.delete_game(pg_temp.id('e'));
select pg_temp.ok('deleting a game takes everything with it', not exists(select 1 from public.hot_zone_zones where game_id = pg_temp.id('e'))
  and not exists(select 1 from public.hot_zone_games where game_id = pg_temp.id('e')) and not exists(select 1 from public.hot_zone_players where game_id = pg_temp.id('e'))
  and not exists(select 1 from public.hot_zone_rounds where game_id = pg_temp.id('e')));

-- ---------- who may call what ----------
select pg_temp.ok('private: ' || f, not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'))
  from unnest(array['public.hot_zone_problem(uuid)', 'public.hot_zone_inside(uuid)', 'public.hot_zone_vote_at(int, int)', 'public.hot_zone_start(uuid, int)',
    'public.hot_zone_tick(uuid, double precision)', 'public.hot_zone_end_reason(uuid)', 'public.hot_zone_state(uuid, uuid, boolean)', 'public.hot_zone_results(uuid, uuid)']) f;
select pg_temp.ok('signed-in only: ' || f, has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'))
  from unnest(array['public.set_zones(uuid, jsonb)', 'public.game_zones(uuid)', 'public.shuffle_teams(uuid)', 'public.hot_zone_vote(uuid, int)']) f;
select pg_temp.ok('private table: ' || relname, relrowsecurity and not has_table_privilege('authenticated', oid, 'select, insert, update, delete')
    and not has_table_privilege('anon', oid, 'select, insert, update, delete') and not exists(select 1 from pg_policies where tablename = relname)
    and not exists(select 1 from pg_publication_tables where tablename = relname))
  from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and relname like 'hot\_zone\_%';

do $$ begin
  raise exception 'TEST RESULTS %', (select json_agg(json_build_object('check', check_name, 'result', result) order by at) from out);
end $$;
rollback;
