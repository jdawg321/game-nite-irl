-- Curfew's server rules, in a rolled-back transaction (nothing is sent).
-- Player 1 organizes and doesn't play unless a section says so. 10 is a stranger, 11 another organizer.
begin;
create temp table out(at timestamptz default clock_timestamp(), check_name text, result text) on commit drop;
grant all on out to authenticated;
create temp table ids(k text primary key, v uuid) on commit drop;
grant all on ids to authenticated;
create function pg_temp.ok(name text, cond boolean) returns void language sql as $$
  insert into out(check_name, result) values (name, case when coalesce(cond, false) then 'PASS' else 'FAIL' end) $$;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('00000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.as_user(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', pg_temp.u(n)), true); $$;
create function pg_temp.id(name text) returns uuid language sql as $$ select v from ids where k = name $$;
create function pg_temp.fails(name text, q text, want text) returns void language plpgsql as $$
begin
  execute q;
  insert into out(check_name, result) values (name, 'FAIL: it was allowed');
exception when others then
  insert into out(check_name, result) values (name, case when sqlerrm like want then 'PASS' else 'FAIL: ' || sqlerrm end);
end $$;
-- Moves the clock to `el` seconds of play, ready to tick (see modes_test.sql).
create function pg_temp.play_to(gid uuid, el double precision) returns void language plpgsql as $$
declare d int;
begin
  select (config->>'durationMin')::int * 60 into d from public.games where id = gid;
  update public.games set started_at = now() - interval '1 hour', status = 'ACTIVE', paused_at = null,
         seek_starts_at = now() - make_interval(secs => el), ends_at = now() + make_interval(secs => d - el)
   where id = gid;
  delete from public.mode_ticks where game_id = gid;
end $$;
create function pg_temp.tick(gid uuid, el double precision) returns void language plpgsql as $$
begin perform pg_temp.play_to(gid, el); perform public.tick_game(gid); end $$;
-- Puts a player some meters north and east of the start point. Each call is a newer location.
create sequence pg_temp.fixes;
create function pg_temp.pos(gid uuid, n int, north double precision, east double precision,
                            acc double precision default 5, age_s double precision default 0) returns void language sql as $$
  insert into public.player_positions(game_id, user_id, lat, lng, accuracy_m, recorded_at)
  values (gid, pg_temp.u(n), 40.2338 + degrees(north / 6371000), -111.6585 + degrees(east / (6371000 * cos(radians(40.2338)))), acc,
          now() - make_interval(secs => age_s) + nextval('pg_temp.fixes') * interval '1 microsecond')
  on conflict (game_id, user_id) do update set lat = excluded.lat, lng = excluded.lng, accuracy_m = excluded.accuracy_m, recorded_at = excluded.recorded_at $$;
-- Puts a player some meters north of the lantern.
create function pg_temp.at_lantern(gid uuid, n int, off_m double precision default 0) returns void language sql as $$
  insert into public.player_positions(game_id, user_id, lat, lng, accuracy_m, recorded_at)
  select gid, pg_temp.u(n), lantern_lat + degrees(off_m / 6371000), lantern_lng, 5, now() + nextval('pg_temp.fixes') * interval '1 microsecond'
    from public.curfew_games where game_id = gid
  on conflict (game_id, user_id) do update set lat = excluded.lat, lng = excluded.lng, accuracy_m = excluded.accuracy_m, recorded_at = excluded.recorded_at $$;
-- What a player's phone gets. Reads as them, through the same function the app calls.
create function pg_temp.sees(gid uuid, n int) returns jsonb language plpgsql as $$
declare s jsonb;
begin
  perform pg_temp.as_user(n);
  set local role authenticated;
  s := public.mode_state(gid);
  reset role;
  return s;
end $$;
create function pg_temp.person(s jsonb, n int) returns jsonb language sql as $$
  select p from jsonb_array_elements(s->'people') p where p->>'user_id' = pg_temp.u(n)::text $$;
create function pg_temp.pushes(gid uuid, title_ text) returns bigint language sql as $$
  select count(*) from public.push_outbox where game_id = gid and title like title_ $$;
create function pg_temp.pl(gid uuid, n int) returns public.curfew_players language sql as $$
  select * from public.curfew_players where game_id = gid and user_id = pg_temp.u(n) $$;
-- A lobby. Everyone in `players` joins; `hunters` are picked by hand when given. Hints and lanterns are
-- on unless cfg says otherwise, because most of this file is about them.
create function pg_temp.make(k_ text, players int[], hunters int[], cfg jsonb default '{}', radius int default 220) returns uuid language plpgsql as $$
declare gid uuid; i int; code text;
begin
  perform pg_temp.as_user(1);
  gid := public.create_game('Curfew ' || k_, 'instant', null, 'Provo',
    '{"rules":2,"minPlayers":2,"hints":true,"lanterns":true}'::jsonb || case when hunters is null then '{}'::jsonb else jsonb_build_object('method','manual','hunters',greatest(1,cardinality(hunters))) end || cfg, 'curfew');
  insert into ids values (k_, gid);
  select join_code into code from public.games where id = gid;
  foreach i in array players loop
    perform pg_temp.as_user(i); perform public.join_game(code, array['curfew2']);
  end loop;
  perform pg_temp.as_user(1);
  perform public.set_start_point(gid, 40.2338, -111.6585, radius);
  perform public.open_lobby(gid);
  foreach i in array coalesce(hunters, '{}') loop
    perform public.set_player_role(gid, pg_temp.u(i), 'hunter');
  end loop;
  return gid;
end $$;
create function pg_temp.start(gid uuid) returns void language plpgsql as $$
begin perform pg_temp.as_user(1); perform public.start_game(gid); end $$;
create function pg_temp.roles(gid uuid, r_ text) returns int[] language sql as $$
  select coalesce(array_agg(right(user_id::text, 12)::int order by user_id), '{}') from public.game_roles where game_id = gid and role::text = r_ $$;

insert into auth.users(id, instance_id, aud, role, email)
select pg_temp.u(i), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 't' || i || '@test.local'
  from generate_series(1, 11) i;
update public.profiles set display_name = 'Player ' || lpad((right(id::text, 12)::int)::text, 2, '0'), age_ok = true, rules_ack_at = now()
 where id::text like '00000000-0000-0000-0000-0000000000__';
update public.profiles set is_organizer = true where id in (pg_temp.u(1), pg_temp.u(11));
insert into public.push_devices(token, user_id, env)
select repeat(lpad(i::text, 2, '0'), 32), pg_temp.u(i), 'production' from generate_series(1, 11) i;

-- ---------- roles at the start ----------
select pg_temp.make('manual', '{2,3,4,5,6}', '{2,3}');
select pg_temp.start(pg_temp.id('manual'));
select pg_temp.ok('manual: the picked hunters hunt, everyone else runs',
  pg_temp.roles(pg_temp.id('manual'), 'hunter') = '{2,3}' and pg_temp.roles(pg_temp.id('manual'), 'runner') = '{4,5,6}');
select pg_temp.make('short', '{2,3,4,5}', '{2}', '{"hunters":2}');
select public.set_player_role(pg_temp.id('short'), pg_temp.u(3), 'runner'), public.set_player_role(pg_temp.id('short'), pg_temp.u(4), 'runner');
select pg_temp.start(pg_temp.id('short'));
select pg_temp.ok('manual: a missing hunter comes from people without a pick first', pg_temp.roles(pg_temp.id('short'), 'hunter') = '{2,5}');
select pg_temp.make('all', '{2,3,4}', '{2,3,4}');
select pg_temp.fails('manual: all hunters is refused', format('select pg_temp.start(%L)', pg_temp.id('all')), 'Everyone is a hunter%');
select pg_temp.ok('a refused start leaves nothing behind', not exists(select 1 from public.curfew_games where game_id = pg_temp.id('all'))
  and (select status = 'LOBBY' from public.games where id = pg_temp.id('all')));
select pg_temp.make('vol', '{2,3,4,5,6}', null, '{"hunters":2,"method":"volunteer"}');
select pg_temp.as_user(5);
update public.game_players set volunteer = true where game_id = pg_temp.id('vol') and user_id = pg_temp.u(5);
select pg_temp.start(pg_temp.id('vol'));
select pg_temp.ok('volunteer: the volunteer hunts and the rest is drawn', 5 = any(pg_temp.roles(pg_temp.id('vol'), 'hunter'))
  and cardinality(pg_temp.roles(pg_temp.id('vol'), 'hunter')) = 2 and cardinality(pg_temp.roles(pg_temp.id('vol'), 'runner')) = 3);
select pg_temp.make('rand', '{2,3,4,5}', null, '{"hunters":8}');
select public.set_player_role(pg_temp.id('rand'), pg_temp.u(2), 'hunter');
update public.game_players set status = 'left' where game_id = pg_temp.id('rand') and user_id = pg_temp.u(5);
select pg_temp.start(pg_temp.id('rand'));
select pg_temp.ok('random: always at least one runner, and people who left get no role',
  cardinality(pg_temp.roles(pg_temp.id('rand'), 'runner')) = 1 and cardinality(pg_temp.roles(pg_temp.id('rand'), 'hunter')) = 2
  and pg_temp.roles(pg_temp.id('rand'), 'pending') = '{5}' and not exists(select 1 from public.curfew_players where game_id = pg_temp.id('rand') and user_id = pg_temp.u(5)));

-- ---------- the light ----------
select pg_temp.ok('light: the end circle is 59% and drifts 49 m',
  (select round(end_radius_m::numeric, 1) = 129.8 and abs(public.dist_m(40.2338, -111.6585, end_lat, end_lng) - 49) < 0.01
     from public.curfew_games where game_id = pg_temp.id('manual')));
create temp table lights on commit drop as
  select size, pct, el, l.* from (values (100, 10), (100, 95), (160, 60), (220, 59), (380, 47), (300, 100)) v(size, pct)
   cross join generate_series(1, 20) try
   cross join lateral (select public.curfew_offset(40.2338, -111.6585,
       least(49, size - least(size, greatest(40, size * pct / 100.0))), random() * 2 * pi()) o offset 0) o
   cross join generate_series(0, 1200, 60) el
   cross join lateral public.curfew_light(
     (select jsonb_populate_record(g, jsonb_build_object('boundary_m', size)) from public.games g where id = pg_temp.id('manual')),
     (select jsonb_populate_record(c, jsonb_build_object('end_lat', (o.o).o_lat, 'end_lng', (o.o).o_lng,
        'end_radius_m', least(size, greatest(40, size * pct / 100.0)))) from public.curfew_games c where game_id = pg_temp.id('manual')), el) l;
select pg_temp.ok('light: never leaves the circle the organizer walked, whatever the settings',
  (select max(public.dist_m(40.2338, -111.6585, lat, lng) + radius_m - size) < 0.05 from lights));
select pg_temp.ok('light: full until 25%, halfway at 55%, still from 85%',
  (select bool_and(radius_m = 220) filter (where el <= 300) and bool_and(abs(radius_m - 174.9) < 0.01) filter (where el = 660)
      and bool_and(abs(radius_m - 129.8) < 0.01) filter (where el >= 1020) from lights where size = 220));

select pg_temp.make('tight', '{2,3}', '{2}', '{"lightEndPct":95}', 100), pg_temp.make('tiny', '{2,3}', '{2}', '{"lightEndPct":10}', 100), pg_temp.make('full', '{2,3}', '{2}', '{"lightEndPct":100}', 100);
select pg_temp.start(pg_temp.id(x)) from unnest('{tight,tiny,full}'::text[]) x;
select pg_temp.ok('light: drifts only as far as it shrinks, and never ends under 40 m',
  (select array_agg(round(end_radius_m::numeric) || ' ' || round(public.dist_m(40.2338, -111.6585, end_lat, end_lng)::numeric) order by end_radius_m)
     from public.curfew_games where game_id in (pg_temp.id('tight'), pg_temp.id('tiny'), pg_temp.id('full'))) = '{40 49,95 5,100 0}');

-- ---------- before play begins ----------
-- g: 2 and 3 hunt; 4 to 7 run. 20 minutes, hints every 2 minutes, lanterns at 240, 480 and 720.
select pg_temp.make('g', '{2,3,4,5,6,7}', '{2,3}');
select pg_temp.start(pg_temp.id('g'));
select pg_temp.pos(pg_temp.id('g'), 2, 0, 0), pg_temp.pos(pg_temp.id('g'), 3, 5, 5), pg_temp.pos(pg_temp.id('g'), 4, 100, 0, 5, 200),
       pg_temp.pos(pg_temp.id('g'), 5, 400, 0), pg_temp.pos(pg_temp.id('g'), 6, 0, 100), pg_temp.pos(pg_temp.id('g'), 7, 0, -100);
create temp table s(k text primary key, v jsonb) on commit drop;
grant all on s to authenticated;
insert into s values ('countdown', pg_temp.sees(pg_temp.id('g'), 2));
select pg_temp.play_to(pg_temp.id('g'), -20);
insert into s values ('head2', pg_temp.sees(pg_temp.id('g'), 2)), ('head4', pg_temp.sees(pg_temp.id('g'), 4)), ('head1', pg_temp.sees(pg_temp.id('g'), 1));
select pg_temp.ok('before play: hunters see only hunters, even with a runner far outside or long quiet',
  (select bool_and((select array_agg(p->>'group' order by p->>'group') from jsonb_array_elements(v->'people') p) = '{hunter,me}'
     and v->'hint' = 'null' and v->'lantern' = 'null') from s where k in ('countdown','head2')));
select pg_temp.ok('before play: runners see only themselves', (select jsonb_array_length(v->'people') = 1 and v->'people'->0->>'group' = 'me' from s where k = 'head4'));
select pg_temp.ok('before play: the watching organizer sees everyone and has no role', (select jsonb_array_length(v->'people') = 6 and v->'me' = 'null' and v->'taggers' = '[]' from s where k = 'head1'));

-- ---------- state shape ----------
select pg_temp.tick(pg_temp.id('g'), 1);
insert into s values ('r4', pg_temp.sees(pg_temp.id('g'), 4)), ('h2', pg_temp.sees(pg_temp.id('g'), 2));
select pg_temp.ok('state: every contract field is there',
  (select bool_and(v ?& array['me','light','lantern','next_lantern_s','counts','hint','next_hint_s','taggers','people','phase','elapsed_s','rules','jail','no_location']
     and v->'me' ?& array['role','started_as','tags','tagged_at_s','unseen_until_s','outside','outside_s','exposed','lantern_progress_s','jailed_at_s','at_jail','safe_until_s','too_close','rescues','rescue']
     and v->'light' = v->'light' || '{"hold_s":300,"shrink_s":720}' and v->'light'->'start' ?& array['lat','lng','radius_m'] and v->'light'->'end' ?& array['lat','lng','radius_m']
     and v->'people'->0 ?& array['user_id','name','lat','lng','group','stale','outside','recorded_at']
     and v->'counts' = '{"runners":4,"hunters":2,"jailed":0}' and v->>'next_hint_s' = '120' and v->>'next_lantern_s' = '240') from s where k in ('r4','h2')));
select pg_temp.ok('state: runners get the hunters'' names for "Who tagged you?"; hunters don''t need them',
  (select (select v->'taggers' from s where k = 'r4') = jsonb_build_array(jsonb_build_object('user_id', pg_temp.u(2), 'name', 'Player 02'), jsonb_build_object('user_id', pg_temp.u(3), 'name', 'Player 03'))
     and (select v->'taggers' from s where k = 'h2') = '[]'));
select pg_temp.ok('a phone quiet since before play isn''t given away the moment play begins', pg_temp.person((select v from s where k = 'h2'), 4) is null);

-- ---------- outside the light ----------
select pg_temp.ok('outside: the runner is told at once', (select v->'me'->>'outside' = 'true' and v->'me'->>'exposed' = 'false' from (select pg_temp.sees(pg_temp.id('g'), 5) v) x)
  and pg_temp.pushes(pg_temp.id('g'), '⚠️%') = 1
  and (select user_ids = array[pg_temp.u(5)] and kind = 'light_warning' from public.push_outbox where game_id = pg_temp.id('g') and title like '⚠️%'));
select pg_temp.pos(pg_temp.id('g'), 5, 400, 0), pg_temp.tick(pg_temp.id('g'), 60);
select pg_temp.ok('outside: 59 seconds is not enough', pg_temp.person(pg_temp.sees(pg_temp.id('g'), 2), 5) is null
  and pg_temp.sees(pg_temp.id('g'), 5)->'me'->>'outside_s' = '59');
-- A five-minute pause in the middle.
select pg_temp.as_user(1);
select public.pause_game(pg_temp.id('g'), 'Water');
select pg_temp.ok('paused: nobody''s location, for anyone', (select bool_and(not pg_temp.sees(pg_temp.id('g'), n) ? 'people' and not pg_temp.sees(pg_temp.id('g'), n) ? 'hint') from unnest('{1,2,4}'::int[]) n));
select pg_temp.fails('paused: no tags', format('select pg_temp.as_user(4), public.curfew_tagged(%L)', pg_temp.id('g')), 'The game is paused');
select pg_temp.fails('paused: no undo', format('select pg_temp.as_user(1), public.curfew_undo_tag(%L, %L)', pg_temp.id('g'), pg_temp.u(4)), 'The game is paused');
update public.games set paused_at = paused_at - interval '5 minutes', ends_at = ends_at - interval '5 minutes', seek_starts_at = seek_starts_at - interval '5 minutes' where id = pg_temp.id('g');
update public.curfew_games set tick_at = tick_at - interval '5 minutes' where game_id = pg_temp.id('g');
update public.curfew_players set fix_at = fix_at - interval '5 minutes' where game_id = pg_temp.id('g');
update public.player_positions set recorded_at = recorded_at - interval '5 minutes' where game_id = pg_temp.id('g');
-- 6 sent one location halfway through the pause.
select pg_temp.pos(pg_temp.id('g'), 6, 0, 100, 5, 150);
select pg_temp.as_user(1);
select public.resume_game(pg_temp.id('g'));
delete from public.mode_ticks where game_id = pg_temp.id('g');
insert into s values ('resumed', pg_temp.sees(pg_temp.id('g'), 2));
select pg_temp.ok('resumed: five minutes of pause make nobody look quiet or too long outside',
  (select v->>'phase' = 'live' and (v->>'elapsed_s')::numeric = 60 and jsonb_array_length(v->'people') = 2 from s where k = 'resumed'));
select pg_temp.ok('resumed: a location sent during the pause counts as sent at that second of play', (pg_temp.pl(pg_temp.id('g'), 6)).fix_s = 60);
select pg_temp.pos(pg_temp.id('g'), 5, 400, 0), pg_temp.tick(pg_temp.id('g'), 61);
insert into s values ('out2', pg_temp.sees(pg_temp.id('g'), 2)), ('out4', pg_temp.sees(pg_temp.id('g'), 4)), ('out5', pg_temp.sees(pg_temp.id('g'), 5));
select pg_temp.ok('outside: after 60 seconds of play hunters see them live',
  (select p->>'group' = 'runner' and p->>'outside' = 'true' and p->>'stale' = 'false' and p->>'name' = 'Player 05' from (select pg_temp.person(v, 5) p from s where k = 'out2') x)
  and (select v->'me'->>'exposed' = 'true' from s where k = 'out5'));
select pg_temp.ok('outside: only that runner, and other runners still see nobody',
  (select jsonb_array_length(v->'people') = 3 from s where k = 'out2') and (select jsonb_array_length(v->'people') = 1 from s where k = 'out4'));
select pg_temp.pos(pg_temp.id('g'), 5, 500, 0, 60), pg_temp.tick(pg_temp.id('g'), 65);
select pg_temp.ok('outside: a vague location doesn''t change anything', (pg_temp.pl(pg_temp.id('g'), 5)).exposed);
select pg_temp.pos(pg_temp.id('g'), 5, 230, 0, 12), pg_temp.tick(pg_temp.id('g'), 70);
select pg_temp.ok('back in, allowing for GPS: hidden again', pg_temp.person(pg_temp.sees(pg_temp.id('g'), 2), 5) is null
  and (select v->'me' = v->'me' || '{"outside":false,"outside_s":0,"exposed":false}' from (select pg_temp.sees(pg_temp.id('g'), 5) v) x));
select pg_temp.pos(pg_temp.id('g'), 5, 236, 0, 35), pg_temp.tick(pg_temp.id('g'), 75);
select pg_temp.ok('the GPS allowance stops at 15 m, and the minute starts over', (pg_temp.pl(pg_temp.id('g'), 5)).out_since_s = 75 and not (pg_temp.pl(pg_temp.id('g'), 5)).exposed);
select pg_temp.ok('light warning: not twice within 2 minutes', pg_temp.pushes(pg_temp.id('g'), '⚠️%') = 1);
select pg_temp.pos(pg_temp.id('g'), 5, 0, 0), pg_temp.tick(pg_temp.id('g'), 80);
-- 121 is also when the first hint is due.
select pg_temp.pos(pg_temp.id('g'), 5, 400, 0), pg_temp.pos(pg_temp.id('g'), 4, 100, 0), pg_temp.pos(pg_temp.id('g'), 6, 0, 100), pg_temp.pos(pg_temp.id('g'), 7, 0, -100);
select pg_temp.tick(pg_temp.id('g'), 121);
select pg_temp.ok('light warning: again after 2 minutes', pg_temp.pushes(pg_temp.id('g'), '⚠️%') = 2);

-- ---------- hints ----------
insert into s values ('hint2', pg_temp.sees(pg_temp.id('g'), 2)), ('hint4', pg_temp.sees(pg_temp.id('g'), 4)), ('hint1', pg_temp.sees(pg_temp.id('g'), 1));
select pg_temp.ok('hint: hunters and the watching organizer get the same circle, runners get none',
  (select (select v->'hint' from s where k = 'hint2') = (select v->'hint' from s where k = 'hint1') and (select v->'hint' from s where k = 'hint4') = 'null'));
select pg_temp.ok('hint: only a circle and a time, never who', (select (select array_agg(x order by x) from jsonb_object_keys(v->'hint') x) = '{at_s,lat,lng,radius_m}'
  and v->'hint'->>'radius_m' = '45' and v->'hint'->>'at_s' = '121' and v->>'next_hint_s' = '240' from s where k = 'hint2'));
select pg_temp.ok('hint: the circle holds a runner and isn''t centered on them', (select min(d) between 11.9 and 38.1 from (
  select public.dist_m(pp.lat, pp.lng, c.hint_lat, c.hint_lng) d from public.curfew_games c join public.player_positions pp using (game_id)
   where c.game_id = pg_temp.id('g') and pp.user_id in (pg_temp.u(4), pg_temp.u(5), pg_temp.u(6), pg_temp.u(7))) x));
select pg_temp.ok('hint push: hunters only, no names', (select count(*) = 1 and bool_and(user_ids = array[pg_temp.u(2), pg_temp.u(3)] and body not like '%Player%' and kind = 'moment')
  from public.push_outbox where game_id = pg_temp.id('g') and title = '👀 New hint'));
select pg_temp.tick(pg_temp.id('g'), 180.5);
select pg_temp.ok('hint: shown for 60 seconds', pg_temp.sees(pg_temp.id('g'), 2)->'hint' <> 'null');
select pg_temp.tick(pg_temp.id('g'), 181);
select pg_temp.ok('hint: then gone', pg_temp.sees(pg_temp.id('g'), 2)->'hint' = 'null');

-- Many hints: any free runner can come up, someone unseen or without a fresh location never does.
select pg_temp.make('h', '{2,4,5,6,7}', '{2}', '{"hintEveryMin":1,"durationMin":180}', 5000);
select pg_temp.start(pg_temp.id('h'));
do $$
declare gid uuid := pg_temp.id('h'); i int; c public.curfew_games; near int[] := '{}'; far double precision[] := '{}'; bad int := 0;
begin
  for i in 1..80 loop
    perform pg_temp.pos(gid, 4, 300, 0), pg_temp.pos(gid, 5, -300, 0), pg_temp.pos(gid, 6, 0, 600), pg_temp.pos(gid, 7, 0, -600, 5, 61);
    update public.curfew_players set unseen_until_s = 99999 where game_id = gid and user_id = pg_temp.u(6);
    perform pg_temp.tick(gid, i * 60);
    select * into c from public.curfew_games where game_id = gid;
    near := near || (select right(user_id::text, 12)::int from public.player_positions where game_id = gid and user_id <> pg_temp.u(2) order by public.dist_m(lat, lng, c.hint_lat, c.hint_lng) limit 1);
    far := far || (select min(public.dist_m(lat, lng, c.hint_lat, c.hint_lng)) from public.player_positions where game_id = gid and user_id <> pg_temp.u(2));
    if c.hint_at_s <> i * 60 then bad := bad + 1; end if;
  end loop;
  perform pg_temp.ok('hints: every minute, on time', bad = 0);
  perform pg_temp.ok('hints: never about an unseen runner or an old location', near <@ '{4,5}' and near @> '{4,5}');
  perform pg_temp.ok('hints: 80 of 80 circles hold the spot, off center', (select min(x) >= 11.9 and max(x) <= 38.1 from unnest(far) x));
end $$;
select pg_temp.tick(pg_temp.id('h'), 80 * 60 + 200);
select pg_temp.ok('hints: after a long gap there is one hint, for now, not three',
  (select hint_n = 83 and hint_at_s = 5000 from public.curfew_games where game_id = pg_temp.id('h')) and pg_temp.pushes(pg_temp.id('h'), '👀%') = 81);
update public.curfew_players set unseen_until_s = 99999 where game_id = pg_temp.id('h');
select pg_temp.tick(pg_temp.id('h'), 85 * 60);
select pg_temp.ok('hints: with every runner unseen there is none', (select hint_n = 85 and hint_at_s = 5000 from public.curfew_games where game_id = pg_temp.id('h')));

-- ---------- silent phones ----------
-- Player 7's last location came at 121; everyone else keeps reporting.
select pg_temp.pos(pg_temp.id('g'), 4, 100, 0), pg_temp.pos(pg_temp.id('g'), 5, 0, 0), pg_temp.pos(pg_temp.id('g'), 6, 0, 100), pg_temp.pos(pg_temp.id('g'), 2, 0, 0), pg_temp.tick(pg_temp.id('g'), 210);
select pg_temp.ok('silent: 89 seconds is not enough', pg_temp.person(pg_temp.sees(pg_temp.id('g'), 2), 7) is null);
select pg_temp.tick(pg_temp.id('g'), 211);
insert into s values ('quiet2', pg_temp.sees(pg_temp.id('g'), 2)), ('quiet4', pg_temp.sees(pg_temp.id('g'), 4));
select pg_temp.ok('silent: at 90 seconds hunters see the last known spot, marked old',
  (select p->>'stale' = 'true' and p->>'outside' = 'false' and p->>'group' = 'runner' and p ? 'recorded_at' from (select pg_temp.person(v, 7) p from s where k = 'quiet2') x)
  and (select jsonb_array_length(v->'people') = 3 from s where k = 'quiet2'));
select pg_temp.ok('silent: other runners aren''t told', (select jsonb_array_length(v->'people') = 1 from s where k = 'quiet4'));
select pg_temp.ok('silent: a quiet hunter''s dot is marked old too', (select p->>'stale' = 'true' from (select pg_temp.person(v, 3) p from s where k = 'quiet2') x));
select pg_temp.pos(pg_temp.id('g'), 7, 0, -100);
select pg_temp.ok('silent: hidden again the moment they report, before the next tick', pg_temp.person(pg_temp.sees(pg_temp.id('g'), 2), 7) is null);

-- ---------- phones that never send anything ----------
select pg_temp.make('noloc', '{2,3,4,5}', '{2}');
select pg_temp.start(pg_temp.id('noloc'));
select pg_temp.pos(pg_temp.id('noloc'), n, 10 * n, 0) from unnest('{2,4,5}'::int[]) n;
select pg_temp.tick(pg_temp.id('noloc'), 89);
select pg_temp.ok('no location: nothing is said before 90 seconds of play',
  pg_temp.sees(pg_temp.id('noloc'), 2)->'no_location' = '[]' and pg_temp.sees(pg_temp.id('noloc'), 1)->'no_location' = '[]');
select pg_temp.tick(pg_temp.id('noloc'), 90);
select pg_temp.ok('no location: then hunters and the watching organizer get the name',
  (select bool_and(pg_temp.sees(pg_temp.id('noloc'), n)->'no_location' = jsonb_build_array(jsonb_build_object('user_id', pg_temp.u(3), 'name', 'Player 03'))) from unnest('{1,2}'::int[]) n));
select pg_temp.ok('no location: runners aren''t told, not even about themselves',
  (select bool_and(pg_temp.sees(pg_temp.id('noloc'), n)->'no_location' = '[]') from unnest('{3,4}'::int[]) n));
select pg_temp.pos(pg_temp.id('noloc'), 3, 0, 20);
select pg_temp.ok('no location: over with their first location', pg_temp.sees(pg_temp.id('noloc'), 2)->'no_location' = '[]');
delete from public.player_positions where game_id = pg_temp.id('noloc') and user_id = pg_temp.u(2);
select pg_temp.ok('no location: a missing hunter is only the organizer''s business',
  pg_temp.sees(pg_temp.id('noloc'), 2)->'no_location' = '[]' and jsonb_array_length(pg_temp.sees(pg_temp.id('noloc'), 1)->'no_location') = 1);

-- ---------- lanterns ----------
select pg_temp.tick(pg_temp.id('g'), 239);
select pg_temp.ok('lantern: none before 20%', pg_temp.sees(pg_temp.id('g'), 4)->'lantern' = 'null');
select pg_temp.tick(pg_temp.id('g'), 240);
insert into s values ('lan4', pg_temp.sees(pg_temp.id('g'), 4)), ('lan2', pg_temp.sees(pg_temp.id('g'), 2));
select pg_temp.ok('lantern: lit at 20% for 15% of play, shown to runners and hunters',
  (select v->'lantern' = v->'lantern' || '{"n":1,"radius_m":15,"dwell_s":10,"spots_left":2,"lit_at_s":240,"ends_at_s":420}' and v->'lantern' ?& array['lat','lng'] and v->>'next_lantern_s' = '480' from s where k = 'lan4')
  and (select v->'lantern' from s where k = 'lan4') = (select v->'lantern' from s where k = 'lan2'));
select pg_temp.ok('lantern push: different words for each side', (select count(*) = 2 and bool_or(user_ids = array[pg_temp.u(4), pg_temp.u(5), pg_temp.u(6), pg_temp.u(7)] and body like '%for 4 minutes. 2 spots.')
  and bool_or(user_ids = array[pg_temp.u(2), pg_temp.u(3)]) from public.push_outbox where game_id = pg_temp.id('g') and title = '🏮 A lantern is lit'));
-- 4 arrives at 250, 5 at 251, 6 at 252. 7 stops 16 m short. Hunter 2 stands on it.
select pg_temp.at_lantern(pg_temp.id('g'), 4), pg_temp.at_lantern(pg_temp.id('g'), 7, 16), pg_temp.at_lantern(pg_temp.id('g'), 2), pg_temp.tick(pg_temp.id('g'), 250);
select pg_temp.at_lantern(pg_temp.id('g'), 5, 14), pg_temp.tick(pg_temp.id('g'), 251);
select pg_temp.at_lantern(pg_temp.id('g'), 6), pg_temp.tick(pg_temp.id('g'), 252);
select pg_temp.at_lantern(pg_temp.id('g'), 4), pg_temp.at_lantern(pg_temp.id('g'), 5), pg_temp.at_lantern(pg_temp.id('g'), 6), pg_temp.at_lantern(pg_temp.id('g'), 7, 16), pg_temp.at_lantern(pg_temp.id('g'), 2), pg_temp.tick(pg_temp.id('g'), 257);
select pg_temp.ok('lantern: progress counts up for the one standing there', pg_temp.sees(pg_temp.id('g'), 4)->'me'->>'lantern_progress_s' = '7' and pg_temp.sees(pg_temp.id('g'), 7)->'me'->>'lantern_progress_s' = '0');
-- A pause in the middle of the ten seconds: three minutes on the wall clock, none of play.
update public.games set status = 'PAUSED', paused_at = now() - interval '3 minutes', ends_at = ends_at - interval '3 minutes', seek_starts_at = seek_starts_at - interval '3 minutes' where id = pg_temp.id('g');
update public.curfew_games set tick_at = tick_at - interval '3 minutes' where game_id = pg_temp.id('g');
update public.curfew_players set fix_at = fix_at - interval '3 minutes' where game_id = pg_temp.id('g');
update public.player_positions set recorded_at = recorded_at - interval '3 minutes' where game_id = pg_temp.id('g');
select pg_temp.as_user(1);
select public.resume_game(pg_temp.id('g'));
select pg_temp.at_lantern(pg_temp.id('g'), 4), pg_temp.at_lantern(pg_temp.id('g'), 5), pg_temp.at_lantern(pg_temp.id('g'), 6);
delete from public.mode_ticks where game_id = pg_temp.id('g');
select public.tick_game(pg_temp.id('g'));
select pg_temp.ok('lantern: a pause doesn''t count toward the ten seconds', (pg_temp.pl(pg_temp.id('g'), 4)).unseen_until_s is null and (pg_temp.pl(pg_temp.id('g'), 4)).near_s = 257);
select pg_temp.at_lantern(pg_temp.id('g'), 4), pg_temp.at_lantern(pg_temp.id('g'), 5), pg_temp.at_lantern(pg_temp.id('g'), 6), pg_temp.at_lantern(pg_temp.id('g'), 7, 16), pg_temp.at_lantern(pg_temp.id('g'), 2), pg_temp.tick(pg_temp.id('g'), 260);
insert into s values ('took4', pg_temp.sees(pg_temp.id('g'), 4)), ('left5', pg_temp.sees(pg_temp.id('g'), 5));
select pg_temp.ok('lantern: ten seconds takes a spot, for 20% of play', (select v->'me'->>'unseen_until_s' = '500' from s where k = 'took4')
  and (select v->'lantern'->>'spots_left' = '1' and v->'me'->'unseen_until_s' = 'null' from s where k = 'left5')
  and (select user_ids = array[pg_temp.u(4)] and body like '%for 4 minutes.' from public.push_outbox where game_id = pg_temp.id('g') and title = '🏮 You''re unseen'));
select pg_temp.at_lantern(pg_temp.id('g'), 4), pg_temp.at_lantern(pg_temp.id('g'), 5), pg_temp.at_lantern(pg_temp.id('g'), 6), pg_temp.at_lantern(pg_temp.id('g'), 7, 16), pg_temp.tick(pg_temp.id('g'), 275);
select pg_temp.ok('lantern: the last spot goes to whoever got there first; it goes out; nobody takes two',
  (pg_temp.pl(pg_temp.id('g'), 5)).unseen_until_s = 515 and (pg_temp.pl(pg_temp.id('g'), 6)).unseen_until_s is null and (pg_temp.pl(pg_temp.id('g'), 4)).unseen_until_s = 500
  and (pg_temp.pl(pg_temp.id('g'), 7)).unseen_until_s is null and (pg_temp.pl(pg_temp.id('g'), 2)).unseen_until_s is null
  and pg_temp.sees(pg_temp.id('g'), 6)->'lantern' = 'null' and pg_temp.sees(pg_temp.id('g'), 6)->>'next_lantern_s' = '480');
select pg_temp.tick(pg_temp.id('g'), 481);
select pg_temp.at_lantern(pg_temp.id('g'), 6), pg_temp.tick(pg_temp.id('g'), 490);
select pg_temp.at_lantern(pg_temp.id('g'), 6, 20), pg_temp.tick(pg_temp.id('g'), 495);
select pg_temp.at_lantern(pg_temp.id('g'), 6), pg_temp.tick(pg_temp.id('g'), 501);
select pg_temp.ok('lantern: stepping away starts the ten seconds over', (pg_temp.pl(pg_temp.id('g'), 6)).unseen_until_s is null and (pg_temp.pl(pg_temp.id('g'), 6)).near_since_s = 501);
select pg_temp.tick(pg_temp.id('g'), 520);
select pg_temp.ok('lantern: walking by and going quiet earns nothing', (pg_temp.pl(pg_temp.id('g'), 6)).unseen_until_s is null);
select pg_temp.ok('unseen runs out by itself', pg_temp.sees(pg_temp.id('g'), 4)->'me'->'unseen_until_s' = 'null');
select pg_temp.tick(pg_temp.id('g'), 659);
select pg_temp.ok('lantern: still lit just before 15% of play is up', pg_temp.sees(pg_temp.id('g'), 6)->'lantern'->>'n' = '2');
select pg_temp.tick(pg_temp.id('g'), 660);
select pg_temp.ok('lantern: then out', pg_temp.sees(pg_temp.id('g'), 6)->'lantern' = 'null');
select pg_temp.ok('the light starting to move is announced once at most', pg_temp.pushes(pg_temp.id('g'), '🔦 The light is shrinking') <= 1);

-- Placement and late ticks, over many games' worth of lanterns.
do $$
declare gid uuid := pg_temp.id('manual'); g public.games; i int; c public.curfew_games; l record; e record; bad int := 0; out_ int := 0;
begin
  perform pg_temp.tick(gid, 5);
  select * into g from public.games where id = gid;
  for i in 1..60 loop
    update public.curfew_games set lantern_n = i % 3, lantern_lit = false where game_id = gid;
    perform pg_temp.tick(gid, 240 * (i % 3 + 1) + 30);
    select * into c from public.curfew_games where game_id = gid;
    select * into l from public.curfew_light(g, c, 240 * (i % 3 + 1) + 30);
    select * into e from public.curfew_light(g, c, c.lantern_ends_s);
    if public.dist_m(c.lantern_lat, c.lantern_lng, l.lat, l.lng) > l.radius_m * 0.7 + 0.1 then bad := bad + 1; end if;
    if public.dist_m(c.lantern_lat, c.lantern_lng, e.lat, e.lng) > e.radius_m then out_ := out_ + 1; end if;
  end loop;
  perform pg_temp.ok('lantern: always within 70% of the light', bad = 0);
  perform pg_temp.ok('lantern: the light still covers it when it goes out', out_ = 0);
  update public.curfew_games set lantern_n = 0, lantern_lit = false where game_id = gid;
  perform pg_temp.tick(gid, 500);
  select * into c from public.curfew_games where game_id = gid;
  perform pg_temp.ok('late: a lantern whose time passed is skipped, the current one is lit with its normal end',
    c.lantern_n = 2 and c.lantern_lit and c.lantern_ends_s = 660 and c.lantern_at_s = 500);
  update public.curfew_games set lantern_n = 0, lantern_lit = false where game_id = gid;
  perform pg_temp.tick(gid, 1000);
  perform pg_temp.ok('late: all three missed means none', (select lantern_n = 3 and not lantern_lit from public.curfew_games where game_id = gid)
    and pg_temp.sees(gid, 4)->'next_lantern_s' = 'null');
end $$;

-- ---------- tags ----------
select pg_temp.pos(pg_temp.id('g'), 5, 400, 0), pg_temp.tick(pg_temp.id('g'), 700);
select pg_temp.fails('tagged: strangers can''t', format('select pg_temp.as_user(10), public.curfew_tagged(%L)', pg_temp.id('g')), 'You''re not in this game');
select pg_temp.fails('tagged: an organizer who isn''t playing can''t', format('select pg_temp.as_user(1), public.curfew_tagged(%L)', pg_temp.id('g')), 'You''re not in this game');
select pg_temp.fails('tagged: hunters can''t', format('select pg_temp.as_user(2), public.curfew_tagged(%L)', pg_temp.id('g')), 'Only runners can be tagged');
select pg_temp.fails('tagged: by a runner isn''t possible', format('select pg_temp.as_user(4), public.curfew_tagged(%L, %L)', pg_temp.id('g'), pg_temp.u(5)), 'Pick someone who''s a hunter%');
select pg_temp.fails('tagged: by yourself isn''t possible', format('select pg_temp.as_user(4), public.curfew_tagged(%L, %L)', pg_temp.id('g'), pg_temp.u(4)), 'Pick someone who''s a hunter%');
select pg_temp.fails('tagged: by a stranger isn''t possible', format('select pg_temp.as_user(4), public.curfew_tagged(%L, %L)', pg_temp.id('g'), pg_temp.u(10)), 'Pick someone who''s a hunter%');
select pg_temp.ok('refused tags change nothing', pg_temp.roles(pg_temp.id('g'), 'hunter') = '{2,3}');
select pg_temp.as_user(5);
set local role authenticated;
select public.curfew_tagged(pg_temp.id('g'), pg_temp.u(2));
select public.curfew_tagged(pg_temp.id('g'), pg_temp.u(2));
reset role;
insert into s values ('tag5', pg_temp.sees(pg_temp.id('g'), 5)), ('tag2', pg_temp.sees(pg_temp.id('g'), 2));
select pg_temp.ok('tagged: a hunter at once, +1 for the tagger, and a second tap changes nothing',
  (select v->'me' = v->'me' || '{"role":"hunter","started_as":"runner","tagged_at_s":700,"tags":0,"outside":false,"exposed":false}' and v->'counts' = '{"runners":3,"hunters":3,"jailed":0}' and v->'taggers' = '[]' from s where k = 'tag5')
  and (select v->'me'->>'tags' = '1' from s where k = 'tag2'));
select pg_temp.ok('tagged: they now see fellow hunters, who see them', (select pg_temp.person(v, 2)->>'group' = 'hunter' from s where k = 'tag5') and (select pg_temp.person(v, 5)->>'group' = 'hunter' from s where k = 'tag2'));
select pg_temp.as_user(6);
select public.curfew_tagged(pg_temp.id('g'), pg_temp.u(5));
select pg_temp.ok('a caught runner''s own tags count', (pg_temp.pl(pg_temp.id('g'), 5)).tags = 1);

-- ---------- undo ----------
select pg_temp.fails('undo: players can''t', format('select pg_temp.as_user(6), public.curfew_undo_tag(%L, %L)', pg_temp.id('g'), pg_temp.u(6)), 'Only this game''s organizer%');
select pg_temp.fails('undo: another organizer can''t', format('select pg_temp.as_user(11), public.curfew_undo_tag(%L, %L)', pg_temp.id('g'), pg_temp.u(6)), 'Only this game''s organizer%');
select pg_temp.fails('undo: a free runner has nothing to undo', format('select pg_temp.as_user(1), public.curfew_undo_tag(%L, %L)', pg_temp.id('g'), pg_temp.u(4)), 'They haven''t been tagged');
select pg_temp.fails('undo: nor does a starting hunter', format('select pg_temp.as_user(1), public.curfew_undo_tag(%L, %L)', pg_temp.id('g'), pg_temp.u(2)), 'They haven''t been tagged');
select pg_temp.fails('undo: nor a stranger', format('select pg_temp.as_user(1), public.curfew_undo_tag(%L, %L)', pg_temp.id('g'), pg_temp.u(10)), 'They''re not in this game');
select pg_temp.as_user(1);
set local role authenticated;
select public.curfew_undo_tag(pg_temp.id('g'), pg_temp.u(6));
reset role;
insert into s values ('undo6', pg_temp.sees(pg_temp.id('g'), 6));
select pg_temp.ok('undo: a runner again, the tag taken back, and hunters'' spots hidden from them',
  (select v->'me' = v->'me' || '{"role":"runner","tagged_at_s":null}' and jsonb_array_length(v->'people') = 1 from s where k = 'undo6')
  and (pg_temp.pl(pg_temp.id('g'), 5)).tags = 0 and (pg_temp.pl(pg_temp.id('g'), 5)).caught_s = 700);
select pg_temp.ok('undo: the player is told and it''s in the log', (select user_ids = array[pg_temp.u(6)] from public.push_outbox where game_id = pg_temp.id('g') and title = '🏃 You''re a runner again')
  and exists(select 1 from public.audit_log where game_id = pg_temp.id('g') and action = 'undo_tag'));

-- ---------- privacy, all at once ----------
-- Only 7 is exposed. Nothing anyone gets may hold a place or a name they aren't allowed.
select pg_temp.pos(pg_temp.id('g'), n, 10 * n, 7 * n) from unnest('{2,3,4,5,6}'::int[]) n;
select pg_temp.pos(pg_temp.id('g'), 7, 400, 7), pg_temp.tick(pg_temp.id('g'), 741);
select pg_temp.pos(pg_temp.id('g'), n, 10 * n, 7 * n) from unnest('{2,3,4,5,6}'::int[]) n;
select pg_temp.pos(pg_temp.id('g'), 7, 400, 7), pg_temp.tick(pg_temp.id('g'), 801);
create temp table views on commit drop as select n, pg_temp.sees(pg_temp.id('g'), n) v from unnest('{1,2,3,4,5,6,7}'::int[]) n;
create temp table leaks on commit drop as
  select w.n viewer, o.n other, w.v::text like '%' || pp.lat::text || '%' or pg_temp.person(w.v, o.n) is not null as place_seen
    from views w cross join unnest('{2,3,4,5,6,7}'::int[]) o(n)
    join public.player_positions pp on pp.game_id = pg_temp.id('g') and pp.user_id = pg_temp.u(o.n);
select pg_temp.ok('privacy: runners see no one else''s place, wherever it might hide in the reply', (select count(*) = 3 and bool_and(viewer = other) from leaks where viewer in (4,6,7) and place_seen));
select pg_temp.ok('privacy: hunters see hunters and the exposed runner, nobody else', (select bool_and(array_agg = '{2,3,5,7}') from (select array_agg(other order by other) from leaks where viewer in (2,3,5) and place_seen group by viewer) x));
select pg_temp.ok('privacy: the watching organizer sees all six', (select count(*) = 6 from leaks where viewer = 1 and place_seen));
select pg_temp.ok('privacy: hunters aren''t given free runners'' names or ids', (select bool_and(v::text not like '%' || pg_temp.u(4) || '%' and v::text not like '%Player 06%') from views where n in (2,3,5)));
select pg_temp.fails('privacy: strangers get nothing', format('select pg_temp.sees(%L, 10)', pg_temp.id('g')), 'You''re not in this game');
select pg_temp.fails('privacy: another organizer gets nothing', format('select pg_temp.sees(%L, 11)', pg_temp.id('g')), 'You''re not in this game');
select pg_temp.as_user(4);
set local role authenticated;
select pg_temp.fails('privacy: the tables can''t be read directly', 'select * from public.curfew_players', 'permission denied%');
select pg_temp.fails('privacy: nor the light and hints', 'select * from public.curfew_games', 'permission denied%');
select pg_temp.fails('privacy: nor another player''s view', format('select public.curfew_state(%L, %L, true)', pg_temp.id('g'), pg_temp.u(2)), 'permission denied%');
select pg_temp.ok('privacy: you can read only your own role', (select count(*) = 1 from public.game_roles where game_id = pg_temp.id('g')));
reset role;

-- ---------- results, time out ----------
select pg_temp.as_user(5), public.set_volunteer(pg_temp.id('g'), false);
select pg_temp.tick(pg_temp.id('g'), 1100);
select pg_temp.ok('no lantern and no next one after the third', (select v->'next_lantern_s' = 'null' and v->'lantern' = 'null' and v->>'next_hint_s' is null from (select pg_temp.sees(pg_temp.id('g'), 4) v) x));
select pg_temp.as_user(6);
select public.curfew_tagged(pg_temp.id('g'), pg_temp.u(5));
select pg_temp.tick(pg_temp.id('g'), 1100);
select pg_temp.as_user(4);
select pg_temp.ok('no results while it''s live', public.mode_results(pg_temp.id('g')) is null);
select pg_temp.tick(pg_temp.id('g'), 1230);
select pg_temp.ok('time out: the result counts who made it', (select status = 'FINISHED' and end_reason = '2 runners made it' from public.games where id = pg_temp.id('g')));
select pg_temp.ok('game over push carries it', (select body = '2 runners made it. Tap to see the results.' from public.push_outbox where game_id = pg_temp.id('g') and kind = 'game_over'));
select pg_temp.as_user(6);
set local role authenticated;
insert into s values ('res6', public.mode_results(pg_temp.id('g')));
reset role;
select pg_temp.as_user(1);
insert into s values ('res1', public.mode_results(pg_temp.id('g')));
select pg_temp.ok('results: everyone still free shares 1st, then by how long they lasted',
  (select jsonb_agg(jsonb_build_array(r->>'name', r->'place', r->'lasted_s', r->'survived', r->'shared')) from s, jsonb_array_elements(v->'runners') r where k = 'res6')
  = '[["Player 04",1,1200,true,true],["Player 07",1,1200,true,true],["Player 06",3,1100,false,false],["Player 05",4,700,false,false]]');
select pg_temp.ok('results: mine', (select v->'me' = v->'me' || '{"name":"Player 06","role":"hunter","started_as":"runner","tags":0,"tagged_at_s":1100,"place":3,"lasted_s":1100,"survived":false,"shared":false}'
  and v->>'end_reason' = '2 runners made it' and (select count(*) = 2 from jsonb_array_elements(v->'survivors')) from s where k = 'res6'));
select pg_temp.ok('results: hunters by tags, and who joined them', (select jsonb_agg(jsonb_build_array(h->>'name', h->'tags', h->'started')) from s, jsonb_array_elements(v->'hunters') h where k = 'res6')
  = '[["Player 02",1,true],["Player 03",0,true],["Player 05",1,false]]');
select pg_temp.ok('results: a tie for most tags names both', (select v->'most_tags' = '{"name":"Player 02 and Player 05","tags":1}' from s where k = 'res6'));
select pg_temp.ok('results: no places on the map, and no "me" for an organizer who only watched', (select v->'me' = 'null' and v::text not like '%lat%' from s where k = 'res1'));
select pg_temp.fails('over: no more tags', format('select pg_temp.as_user(4), public.curfew_tagged(%L)', pg_temp.id('g')), 'This game is over');
select pg_temp.fails('over: no more undo', format('select pg_temp.as_user(1), public.curfew_undo_tag(%L, %L)', pg_temp.id('g'), pg_temp.u(6)), 'This game is over');

-- ---------- other endings ----------
select pg_temp.make('sweep', '{2,3,4}', '{2}', '{"headStart":false}');
select pg_temp.fails('tagged: not before the start', format('select pg_temp.as_user(3), public.curfew_tagged(%L)', pg_temp.id('sweep')), 'The game hasn''t started yet');
select pg_temp.start(pg_temp.id('sweep'));
select pg_temp.ok('no head start: hunters go right after the countdown', (select seek_starts_at = now() + interval '10 seconds' from public.games where id = pg_temp.id('sweep')));
select pg_temp.fails('tagged: not during the countdown', format('select pg_temp.as_user(3), public.curfew_tagged(%L)', pg_temp.id('sweep')), 'The game hasn''t started yet');
select pg_temp.play_to(pg_temp.id('sweep'), 100);
select pg_temp.as_user(3), public.curfew_tagged(pg_temp.id('sweep'));
select pg_temp.play_to(pg_temp.id('sweep'), 200);
select pg_temp.as_user(4), public.curfew_tagged(pg_temp.id('sweep'), pg_temp.u(3));
select pg_temp.ok('the last tag ends the game right away', (select status = 'FINISHED' and end_reason = 'Every runner was caught' from public.games where id = pg_temp.id('sweep')));
select pg_temp.as_user(4);
select pg_temp.ok('results: the last one caught is first, alone; a tag without a name counts for nobody',
  (select v->'me' = v->'me' || '{"place":1,"shared":false,"survived":false,"lasted_s":200}' and v->'survivors' = '[]' and v->'most_tags' = '{"name":"Player 03","tags":1}' from (select public.mode_results(pg_temp.id('sweep')) v) x));

select pg_temp.make('one', '{2,3,4}', '{2}');
select pg_temp.start(pg_temp.id('one'));
select pg_temp.tick(pg_temp.id('one'), 50);
select pg_temp.as_user(1), public.remove_player(pg_temp.id('one'), pg_temp.u(3), 'Went home');
select pg_temp.fails('someone who was removed can''t act', format('select pg_temp.as_user(3), public.curfew_tagged(%L)', pg_temp.id('one')), 'You''re not in this game');
select pg_temp.ok('someone who was removed isn''t counted', pg_temp.sees(pg_temp.id('one'), 4)->'counts' = '{"runners":1,"hunters":1,"jailed":0}');
select pg_temp.tick(pg_temp.id('one'), 1200);
select pg_temp.as_user(4);
select pg_temp.ok('time out: one runner, not shared, no tags at all', (select v->>'end_reason' = '1 runner made it' and v->'me' = v->'me' || '{"place":1,"shared":false}' and v->'most_tags' = 'null'
  and jsonb_array_length(v->'runners') = 1 from (select public.mode_results(pg_temp.id('one')) v) x));

select pg_temp.make('gone', '{2,3}', '{2}');
select pg_temp.start(pg_temp.id('gone'));
select pg_temp.tick(pg_temp.id('gone'), 50);
select pg_temp.as_user(1), public.remove_player(pg_temp.id('gone'), pg_temp.u(3), 'Went home');
select pg_temp.tick(pg_temp.id('gone'), 60);
select pg_temp.ok('every runner removed: the game ends and doesn''t claim they were caught', (select status = 'FINISHED' and end_reason = 'No runners are left' from public.games where id = pg_temp.id('gone')));

select pg_temp.make('rain', '{2,3,4}', '{2}');
select pg_temp.start(pg_temp.id('rain'));
select pg_temp.play_to(pg_temp.id('rain'), 90);
select pg_temp.as_user(3), public.curfew_tagged(pg_temp.id('rain'), pg_temp.u(2));
select pg_temp.play_to(pg_temp.id('rain'), 150);
select pg_temp.as_user(1), public.terminate_game(pg_temp.id('rain'), 'Rain');
select pg_temp.as_user(4);
select pg_temp.ok('stopped early: results still work', (select v->>'end_reason' = 'Rain' and v->'me' = v->'me' || '{"place":1,"lasted_s":150,"survived":true}' from (select public.mode_results(pg_temp.id('rain')) v) x));

-- ---------- an organizer who plays ----------
select pg_temp.make('orgplay', '{1,2,3,4}', '{2}');
select pg_temp.start(pg_temp.id('orgplay'));
select pg_temp.pos(pg_temp.id('orgplay'), n, 10 * n, 0) from unnest('{1,2,3,4}'::int[]) n;
select pg_temp.tick(pg_temp.id('orgplay'), 130);
select pg_temp.ok('an organizer who plays sees what any runner sees',
  (select v->>'organizer_view' = 'false' and v->'hint' = 'null' and jsonb_array_length(v->'people') = 1 and v->'me'->>'role' = 'runner' from (select pg_temp.sees(pg_temp.id('orgplay'), 1) v) x));
select pg_temp.as_user(1);
set local role authenticated;
select pg_temp.ok('and can''t look up the other roles', (select count(*) = 1 from public.game_roles where game_id = pg_temp.id('orgplay')));
reset role;

-- ========== rules version 2: the switches ==========
-- Straight from the app's defaults: no hints, no lanterns, tagged runners join the hunters.
select pg_temp.make('std', '{2,3,4}', '{2}', '{"hints":false,"lanterns":false}');
select pg_temp.start(pg_temp.id('std'));
select pg_temp.pos(pg_temp.id('std'), n, 10 * n, 0) from unnest('{2,3,4}'::int[]) n;
do $$ declare gid uuid := pg_temp.id('std'); el int; begin
  foreach el in array '{1,121,241,301,481,721,1100}'::int[] loop
    perform pg_temp.pos(gid, n, 10 * n, 0) from unnest('{2,3,4}'::int[]) n;
    perform pg_temp.tick(gid, el);
    insert into s select 'std' || el || '/' || n, pg_temp.sees(gid, n) from unnest('{1,2,3}'::int[]) n;
  end loop;
end $$;
select pg_temp.ok('standard: never a hint, a lantern or a countdown to one, for anyone',
  (select count(*) = 21 and bool_and(v->'hint' = 'null' and v->'next_hint_s' = 'null' and v->'lantern' = 'null' and v->'next_lantern_s' = 'null') from s where k like 'std%')
  and pg_temp.pushes(pg_temp.id('std'), '👀%') = 0 and pg_temp.pushes(pg_temp.id('std'), '🏮%') = 0);
select pg_temp.ok('standard: the light still shrinks, and says so once', pg_temp.pushes(pg_temp.id('std'), '🔦 The light is shrinking') = 1
  and (select (v->'light'->'end'->>'radius_m')::numeric < 130 from s where k = 'std1/3'));
select pg_temp.ok('standard: rules in the reply, and no jail anywhere',
  (select bool_and(v->'rules' = '{"on_tag":"join","light_shrinks":true,"hints":false,"lanterns":false}' and v->'jail' = 'null') from s where k like 'std%')
  and (select v->'me' = v->'me' || '{"jailed_at_s":null,"at_jail":false,"safe_until_s":null,"too_close":false,"rescues":0,"rescue":null}' from s where k = 'std1/3'));
select pg_temp.fails('no jail: nobody to pick', format('select pg_temp.as_user(3), public.curfew_pick_rescue(%L, %L)', pg_temp.id('std'), pg_temp.u(4)), 'There''s no jail in this game');
select pg_temp.as_user(1);
select pg_temp.ok('no jail: the jail''s place is null', public.game_jail(pg_temp.id('std')) is null);

select pg_temp.make('hintonly', '{2,3,4}', '{2}', '{"hints":true,"lanterns":false}');
select pg_temp.start(pg_temp.id('hintonly'));
select pg_temp.pos(pg_temp.id('hintonly'), n, 10 * n, 0) from unnest('{2,3,4}'::int[]) n;
select pg_temp.tick(pg_temp.id('hintonly'), 241);
select pg_temp.ok('hints without lanterns', (select v->'hint' <> 'null' and v->>'next_hint_s' = '360' and v->'lantern' = 'null' and v->'next_lantern_s' = 'null'
  from (select pg_temp.sees(pg_temp.id('hintonly'), 2) v) x));
select pg_temp.make('lanternonly', '{2,3,4}', '{2}', '{"hints":false,"lanterns":true}');
select pg_temp.start(pg_temp.id('lanternonly'));
select pg_temp.pos(pg_temp.id('lanternonly'), n, 10 * n, 0) from unnest('{2,3,4}'::int[]) n;
select pg_temp.tick(pg_temp.id('lanternonly'), 241);
select pg_temp.ok('lanterns bring hints with them', (select v->'hint' <> 'null' and v->'lantern' <> 'null' and v->'rules' @> '{"hints":true,"lanterns":true}'
  from (select pg_temp.sees(pg_temp.id('lanternonly'), 2) v) x));

select pg_temp.make('still', '{2,3,4}', '{2}', '{"hints":false,"lanterns":false,"lightShrinks":false}');
select pg_temp.start(pg_temp.id('still'));
select pg_temp.pos(pg_temp.id('still'), 3, 215, 0), pg_temp.pos(pg_temp.id('still'), 4, 300, 0), pg_temp.tick(pg_temp.id('still'), 1100);
select pg_temp.ok('no shrinking: the light is the whole area to the end, and nothing says it shrinks',
  (select v->'light'->'start' = v->'light'->'end' and v->'light'->'end'->>'radius_m' = '220' and v->'me'->>'outside' = 'false' from (select pg_temp.sees(pg_temp.id('still'), 3) v) x)
  and pg_temp.pushes(pg_temp.id('still'), '%shrinking%') = 0
  and (select l.radius_m = 220 from public.games g join public.curfew_games c on c.game_id = g.id cross join lateral public.curfew_light(g, c, 1100) l where g.id = pg_temp.id('still')));
select pg_temp.ok('no shrinking: leaving the area is still warned about, in words that fit',
  (select user_ids = array[pg_temp.u(4)] and title = '⚠️ You''re outside the game area' from public.push_outbox where game_id = pg_temp.id('still') and kind = 'light_warning'));
select pg_temp.pos(pg_temp.id('still'), 4, 300, 0), pg_temp.tick(pg_temp.id('still'), 1160);
select pg_temp.ok('no shrinking: and shows them to hunters after a minute', pg_temp.person(pg_temp.sees(pg_temp.id('still'), 2), 4)->>'outside' = 'true');

-- ========== where the jail is ==========
select pg_temp.make('spot', '{2,3,4}', '{2}', '{"onTag":"jail"}');
create function pg_temp.set_jail(k_ text, north double precision, east double precision default 0) returns void language sql as $$
  select public.set_jail(pg_temp.id(k_), 40.2338 + degrees(north / 6371000), -111.6585 + degrees(east / (6371000 * cos(radians(40.2338))))) $$;
select pg_temp.as_user(1);
set local role authenticated;
select pg_temp.ok('jail: at the start point until it''s moved', public.game_jail(pg_temp.id('spot')) = '{"lat":40.2338,"lng":-111.6585,"radius_m":15,"moved":false}');
select public.set_jail(pg_temp.id('spot'), 40.2342, -111.6585);
select pg_temp.ok('jail: moved', public.game_jail(pg_temp.id('spot')) = '{"lat":40.2342,"lng":-111.6585,"radius_m":15,"moved":true}');
select pg_temp.as_user(4);
select pg_temp.ok('jail: players can look it up', public.game_jail(pg_temp.id('spot'))->>'moved' = 'true');
select pg_temp.fails('jail: players can''t move it', format('select public.set_jail(%L, 40.2338, -111.6585)', pg_temp.id('spot')), 'Only this game''s organizer%');
select pg_temp.as_user(10);
select pg_temp.fails('jail: strangers can''t look it up', format('select public.game_jail(%L)', pg_temp.id('spot')), 'You''re not in this game');
select pg_temp.as_user(11);
select pg_temp.fails('jail: another organizer can''t look it up', format('select public.game_jail(%L)', pg_temp.id('spot')), 'You''re not in this game');
select pg_temp.fails('jail: another organizer can''t move it', format('select public.set_jail(%L, 40.2338, -111.6585)', pg_temp.id('spot')), 'Only this game''s organizer%');
select pg_temp.fails('jail: a game that doesn''t exist', format('select public.game_jail(%L)', gen_random_uuid()), 'You''re not in this game');
select pg_temp.as_user(1);
select public.set_jail(pg_temp.id('spot'));
select pg_temp.ok('jail: no place puts it back at the start', public.game_jail(pg_temp.id('spot'))->>'moved' = 'false');
reset role;
-- 220 m, 59%: ends at 129.8 m, less 35, plus 49 m of drift = 143.8 m = 470 ft.
select pg_temp.ok('jail: right up to the limit is fine', (select pg_temp.set_jail('spot', 143.7) is not null));
select pg_temp.fails('jail: past it isn''t', 'select pg_temp.set_jail(''spot'', 144)', 'The light would close in past the jail. Keep it within 470 ft of the start point');
select pg_temp.fails('jail: half a place', format('select public.set_jail(%L, 40.2338)', pg_temp.id('spot')), 'The jail needs a place on the map');
select pg_temp.fails('jail: not a number', format('select public.set_jail(%L, ''NaN'', -111.6585)', pg_temp.id('spot')), 'The jail needs a place on the map');
select pg_temp.fails('jail: off the globe', format('select public.set_jail(%L, 91, -111.6585)', pg_temp.id('spot')), 'The jail needs a place on the map');
select pg_temp.ok('jail: refusals change nothing', (select abs(public.dist_m(40.2338, -111.6585, lat, lng) - 143.7) < 0.01 from public.curfew_jail_spots where game_id = pg_temp.id('spot')));
select public.update_game_config(pg_temp.id('spot'), '{"lightShrinks":false}');
select pg_temp.set_jail('spot', 184.9);
select pg_temp.fails('jail: with no shrinking only the area counts', 'select pg_temp.set_jail(''spot'', 186)', 'The jail has to be inside the game area. Keep it within 605 ft of the start point');
select public.update_game_config(pg_temp.id('spot'), '{"lightShrinks":true}');
select pg_temp.fails('start: refuses a jail the new settings leave behind', format('select pg_temp.start(%L)', pg_temp.id('spot')), 'The jail is too far out for this game area. Move it, or put it back%');
select pg_temp.set_jail('spot', 100), public.set_start_point(pg_temp.id('spot'), 40.2368, -111.6585, 220);
select pg_temp.fails('start: or a moved start point', format('select pg_temp.start(%L)', pg_temp.id('spot')), 'The jail is too far out%');
select pg_temp.ok('a refused start leaves the lobby as it was', (select status = 'LOBBY' from public.games where id = pg_temp.id('spot')) and not exists(select 1 from public.curfew_games where game_id = pg_temp.id('spot')));
select public.update_game_config(pg_temp.id('spot'), '{"onTag":"join"}');
select pg_temp.ok('jail: gone when tagged runners join the hunters', public.game_jail(pg_temp.id('spot')) is null);
select pg_temp.fails('jail: and can''t be placed then', 'select pg_temp.set_jail(''spot'', 10)', 'Tagged runners join the hunters in this game%');
select public.set_jail(pg_temp.id('spot'));
select public.update_game_config(pg_temp.id('spot'), '{"onTag":"jail"}'), pg_temp.start(pg_temp.id('spot'));
select pg_temp.fails('jail: locked once the game starts', 'select pg_temp.set_jail(''spot'', 10)', 'The jail is locked once the game starts');
select pg_temp.fails('jail: nor put back', format('select public.set_jail(%L)', pg_temp.id('spot')), 'The jail is locked once the game starts');
select pg_temp.ok('jail: still there to look up', public.game_jail(pg_temp.id('spot')) = '{"lat":40.2368,"lng":-111.6585,"radius_m":15,"moved":false}');
insert into ids values ('bare', public.create_game('Bare', 'instant', null, '', '{"rules":2,"onTag":"jail"}', 'curfew')), ('sardraft', public.create_game('Sar draft', 'instant', null, ''));
select pg_temp.ok('jail: no start point, no place yet', public.game_jail(pg_temp.id('bare')) is null and public.game_jail(pg_temp.id('sardraft')) is null);
select pg_temp.fails('jail: needs the start point first', 'select pg_temp.set_jail(''bare'', 10)', 'Set the start point first');
select pg_temp.fails('jail: not in Sardines', 'select pg_temp.set_jail(''sardraft'', 10)', 'Only Curfew has a jail');

-- Many starts, with the jail anywhere it's allowed: the whole circle keeps 20 m of light around it
-- at every second, and the light never leaves the organizer's circle.
do $$
declare
  gid uuid := pg_temp.make('drift', '{2,3,4}', '{2}', '{"onTag":"jail"}');
  g public.games; c public.curfew_games; v record; i int; reach double precision; el int; l record;
  worst double precision := 99; over_ double precision := -99; drifts double precision[] := '{}'; n int := 0;
begin
  for v in select * from (values (100, 10, true), (100, 95, true), (160, 60, true), (220, 59, true), (380, 47, true), (300, 100, true), (220, 59, false)) x(size, pct, shr)
             cross join unnest(array[0, 0.02, 0.4, 0.8, 0.999]) far loop
    perform pg_temp.as_user(1);
    perform public.set_start_point(gid, 40.2338, -111.6585, v.size);
    perform public.update_game_config(gid, jsonb_build_object('lightEndPct', v.pct, 'lightShrinks', v.shr));
    select public.curfew_jail_reach(gm) into reach from public.games gm where id = gid;
    for i in 1..12 loop
      perform public.set_jail(gid, o.o_lat, o.o_lng) from public.curfew_offset(40.2338, -111.6585, reach * v.far, i * pi() / 6 + 0.1) o;
      delete from public.curfew_games where game_id = gid; delete from public.curfew_players where game_id = gid;
      perform public.curfew_start(gid, 3);
      select * into g from public.games where id = gid; select * into c from public.curfew_games where game_id = gid;
      for el in select generate_series(0, 1200, 100) loop
        select * into l from public.curfew_light(g, c, el);
        worst := least(worst, l.radius_m - public.dist_m(l.lat, l.lng, c.jail_lat, c.jail_lng) - 15);
        over_ := greatest(over_, public.dist_m(40.2338, -111.6585, l.lat, l.lng) + l.radius_m - v.size);
      end loop;
      if v.size = 220 and v.shr and v.far = 0.4 then drifts := drifts || public.dist_m(40.2338, -111.6585, c.end_lat, c.end_lng); end if;
      n := n + 1;
    end loop;
  end loop;
  perform pg_temp.ok('jail: 420 starts, always 20 m of light to spare (' || round(worst::numeric, 3) || ')', n = 420 and worst > 19.95);
  perform pg_temp.ok('jail: and the light never leaves the area', over_ < 0.05);
  perform pg_temp.ok('jail: the light still drifts as far as it can', (select max(d) > 48.9 from unnest(drifts) d));
end $$;

-- ========== a jail game ==========
-- 2 and 3 hunt, 4 to 8 run. No hints or lanterns unless cfg says so. The jail is the start point.
create function pg_temp.jail_game(k_ text, cfg jsonb default '{}', players int[] default '{2,3,4,5,6,7,8}', hunters int[] default '{2,3}') returns uuid language plpgsql as $$
declare gid uuid; n int;
begin
  gid := pg_temp.make(k_, players, hunters, '{"onTag":"jail","hints":false,"lanterns":false}'::jsonb || cfg);
  perform pg_temp.start(gid);
  foreach n in array players loop perform pg_temp.pos(gid, n, 60 + n, 0); end loop;
  perform pg_temp.tick(gid, 1);
  return gid;
end $$;
-- These people send a location from the jail (the rest send nothing), and the game ticks.
create function pg_temp.at_jail(gid uuid, el double precision, who int[], off_m double precision default 0) returns void language plpgsql as $$
declare n int;
begin
  foreach n in array who loop perform pg_temp.pos(gid, n, off_m, 0); end loop;
  perform pg_temp.tick(gid, el);
end $$;
create function pg_temp.tag(gid uuid, n int, by_ int default null) returns void language plpgsql as $$
begin perform pg_temp.as_user(n); perform public.curfew_tagged(gid, pg_temp.u(by_)); end $$;
create function pg_temp.rescue(gid uuid, n int) returns jsonb language sql as $$ select pg_temp.sees(gid, n)->'me'->'rescue' $$;

select pg_temp.jail_game('j', '{"hints":true,"lanterns":true}');
select pg_temp.play_to(pg_temp.id('j'), 100);
select pg_temp.as_user(4);
set local role authenticated;
select public.curfew_tagged(pg_temp.id('j'), pg_temp.u(2));
select public.curfew_tagged(pg_temp.id('j'), pg_temp.u(2));
reset role;
insert into s select 'jail' || n, pg_temp.sees(pg_temp.id('j'), n) from unnest('{1,2,3,4,5}'::int[]) n;
select pg_temp.ok('tagged: straight to jail, not a hunter; the tagger gets one tag for two taps',
  (select v->'me' = v->'me' || '{"role":"jailed","started_as":"runner","jailed_at_s":100,"tagged_at_s":100,"at_jail":false,"rescue":null,"too_close":false}' and v->'counts' = '{"runners":4,"hunters":2,"jailed":1}' from s where k = 'jail4')
  and (select v->'me'->>'tags' = '1' from s where k = 'jail2') and (pg_temp.pl(pg_temp.id('j'), 4)).times_jailed = 1);
select pg_temp.ok('tagged: nobody gets a push about it', (select count(*) = 0 from public.push_outbox where game_id = pg_temp.id('j') and kind = 'moment' and title not like '👀%'));
select pg_temp.ok('jail: free runners, jailed players and the organizer get who''s in it',
  (select bool_and(v->'jail' = jsonb_build_object('lat', 40.2338, 'lng', -111.6585, 'radius_m', 15, 'people',
    jsonb_build_array(jsonb_build_object('user_id', pg_temp.u(4), 'name', 'Player 04', 'since_s', 100, 'arrived', false)))) from s where k in ('jail1','jail4','jail5')));
select pg_temp.ok('jail: hunters get the place and the number, not who', (select bool_and(v->'jail' = '{"lat":40.2338,"lng":-111.6585,"radius_m":15,"people":[]}' and v->'counts'->>'jailed' = '1') from s where k in ('jail2','jail3')));
select pg_temp.ok('jail: a jailed player sees only themselves on the map, and no tag list', (select jsonb_array_length(v->'people') = 1 and v->'people'->0->>'group' = 'me' and v->'taggers' = '[]' and v->'hint' = 'null' from s where k = 'jail4'));
select pg_temp.ok('jail: the watching organizer sees them as jailed', (select jsonb_array_length(v->'people') = 7 and pg_temp.person(v, 4)->>'group' = 'jailed' from s where k = 'jail1'));
select pg_temp.fails('jail: a jailed player can''t tag', format('select pg_temp.as_user(5), public.curfew_tagged(%L, %L)', pg_temp.id('j'), pg_temp.u(4)), 'Pick someone who''s a hunter%');

-- Arriving: 20 m counts, 21 doesn't, a vague location doesn't.
select pg_temp.at_jail(pg_temp.id('j'), 110, '{4}', 21);
select pg_temp.ok('arrived: not at 21 m', pg_temp.sees(pg_temp.id('j'), 4)->'me'->>'at_jail' = 'false');
select pg_temp.pos(pg_temp.id('j'), 4, 0, 0, 40), pg_temp.tick(pg_temp.id('j'), 112);
select pg_temp.ok('arrived: not from a vague location', pg_temp.sees(pg_temp.id('j'), 4)->'me'->>'at_jail' = 'false');
select pg_temp.at_jail(pg_temp.id('j'), 115, '{4}', 19);
select pg_temp.ok('arrived: at 19 m, and runners are told', pg_temp.sees(pg_temp.id('j'), 4)->'me'->>'at_jail' = 'true' and pg_temp.sees(pg_temp.id('j'), 5)->'jail'->'people'->0->>'arrived' = 'true');
select pg_temp.tick(pg_temp.id('j'), 176);
select pg_temp.ok('arrived: over after 60 seconds without a location', pg_temp.sees(pg_temp.id('j'), 4)->'me'->>'at_jail' = 'false');

-- Out of the other rules while in jail: 4 is the only one with a fresh location, far outside, then silent.
select pg_temp.pos(pg_temp.id('j'), 4, 500, 0);
update public.player_positions set recorded_at = recorded_at - interval '70 seconds' where game_id = pg_temp.id('j') and user_id <> pg_temp.u(4);
select pg_temp.tick(pg_temp.id('j'), 241);
select pg_temp.ok('jailed: no hint about them, no warning, not shown for being outside',
  (select hint_n = 2 and hint_at_s = 176 from public.curfew_games where game_id = pg_temp.id('j')) and pg_temp.pushes(pg_temp.id('j'), '⚠️%') = 0
  and (pg_temp.pl(pg_temp.id('j'), 4)).out_since_s is null);
select pg_temp.ok('jailed: the lantern push skips them', (select not pg_temp.u(4) = any(user_ids) and cardinality(user_ids) = 4 from public.push_outbox where game_id = pg_temp.id('j') and body like 'Stand by it%'));
select pg_temp.at_lantern(pg_temp.id('j'), 4), pg_temp.tick(pg_temp.id('j'), 250);
select pg_temp.at_lantern(pg_temp.id('j'), 4), pg_temp.tick(pg_temp.id('j'), 262);
select pg_temp.ok('jailed: no use to a lantern', (pg_temp.pl(pg_temp.id('j'), 4)).unseen_until_s is null and (select lantern_spots = 2 from public.curfew_games where game_id = pg_temp.id('j')));
select pg_temp.tick(pg_temp.id('j'), 400);
select pg_temp.ok('jailed: hunters aren''t shown a silent phone', pg_temp.person(pg_temp.sees(pg_temp.id('j'), 2), 4) is null and pg_temp.person(pg_temp.sees(pg_temp.id('j'), 2), 5)->>'stale' = 'true');
delete from public.player_positions where game_id = pg_temp.id('j') and user_id = pg_temp.u(4);
select pg_temp.ok('jailed: nor named for having no location', pg_temp.sees(pg_temp.id('j'), 2)->'no_location' = '[]' and pg_temp.sees(pg_temp.id('j'), 4)->'me'->>'at_jail' = 'false');

-- ---------- a rescue ----------
select pg_temp.jail_game('r');
select pg_temp.play_to(pg_temp.id('r'), 50), pg_temp.tag(pg_temp.id('r'), 4, 2);
select pg_temp.play_to(pg_temp.id('r'), 60), pg_temp.tag(pg_temp.id('r'), 5, 2);
select pg_temp.play_to(pg_temp.id('r'), 70), pg_temp.tag(pg_temp.id('r'), 6, 3);
select pg_temp.at_jail(pg_temp.id('r'), 98, '{4,5}');
select pg_temp.ok('rescue: nothing to show outside the circle', pg_temp.rescue(pg_temp.id('r'), 7) = 'null');
select pg_temp.at_jail(pg_temp.id('r'), 100, '{7}', 14);
select pg_temp.at_jail(pg_temp.id('r'), 106, '{7}', 14);
select pg_temp.ok('rescue: six seconds in, whoever has been in longest is next', pg_temp.rescue(pg_temp.id('r'), 7) = jsonb_build_object('target', pg_temp.u(4), 'progress_s', 6, 'need_s', 10, 'must_leave', false));
select pg_temp.fails('pick: not someone who hasn''t arrived', format('select pg_temp.as_user(7), public.curfew_pick_rescue(%L, %L)', pg_temp.id('r'), pg_temp.u(6)), 'They haven''t reached the jail yet');
select pg_temp.fails('pick: not a free runner', format('select pg_temp.as_user(7), public.curfew_pick_rescue(%L, %L)', pg_temp.id('r'), pg_temp.u(8)), 'They''re not in jail');
select pg_temp.fails('pick: not a hunter or a stranger', format('select pg_temp.as_user(7), public.curfew_pick_rescue(%L, %L)', pg_temp.id('r'), pg_temp.u(10)), 'They''re not in jail');
select pg_temp.fails('pick: not by a hunter', format('select pg_temp.as_user(2), public.curfew_pick_rescue(%L, %L)', pg_temp.id('r'), pg_temp.u(5)), 'Only free runners%');
select pg_temp.fails('pick: not by someone in jail', format('select pg_temp.as_user(4), public.curfew_pick_rescue(%L, %L)', pg_temp.id('r'), pg_temp.u(5)), 'Only free runners%');
select pg_temp.fails('pick: not by a stranger', format('select pg_temp.as_user(10), public.curfew_pick_rescue(%L, %L)', pg_temp.id('r'), pg_temp.u(5)), 'You''re not in this game');
select pg_temp.fails('pick: not by an organizer who isn''t playing', format('select pg_temp.as_user(1), public.curfew_pick_rescue(%L, %L)', pg_temp.id('r'), pg_temp.u(5)), 'You''re not in this game');
select pg_temp.as_user(7);
set local role authenticated;
select public.curfew_pick_rescue(pg_temp.id('r'), pg_temp.u(5));
reset role;
select pg_temp.ok('pick: shown to the rescuer', pg_temp.rescue(pg_temp.id('r'), 7)->>'target' = pg_temp.u(5)::text);
select pg_temp.at_jail(pg_temp.id('r'), 109.5, '{7}', 14);
select pg_temp.ok('rescue: 9.5 seconds isn''t enough', pg_temp.roles(pg_temp.id('r'), 'jailed') = '{4,5,6}');
select pg_temp.at_jail(pg_temp.id('r'), 110, '{7}', 14);
insert into s select 'free' || n, pg_temp.sees(pg_temp.id('r'), n) from unnest('{1,2,4,5,7,8}'::int[]) n;
select pg_temp.ok('rescue: ten seconds frees the one they picked, and only them', pg_temp.roles(pg_temp.id('r'), 'jailed') = '{4,6}'
  and (select v->'counts' = '{"runners":3,"hunters":2,"jailed":2}' from s where k = 'free2'));
select pg_temp.ok('rescue: the freed player is a runner who can''t be tagged for 20 seconds',
  (select v->'me' = v->'me' || '{"role":"runner","safe_until_s":130,"jailed_at_s":null,"tagged_at_s":null,"at_jail":false}' from s where k = 'free5'));
select pg_temp.ok('rescue: the rescuer gets the credit and has to leave first', (select v->'me'->>'rescues' = '1' and v->'me'->'rescue' = '{"target":null,"progress_s":0,"need_s":10,"must_leave":true}' from s where k = 'free7'));
select pg_temp.ok('rescue pushes: who freed them; hunters hear someone got out, with no names',
  (select count(*) = 2 and bool_and(kind = 'moment') and bool_or(user_ids = array[pg_temp.u(5)] and title = '🔓 You''re free' and body like 'Player 07 got you out.%')
     and bool_or(user_ids = array[pg_temp.u(2), pg_temp.u(3)] and title = '🔓 Someone broke out of jail' and body not like '%Player%') from public.push_outbox where game_id = pg_temp.id('r') and title like '🔓%'));
select pg_temp.ok('rescue: hunters aren''t told who, where or by whom', (select v::text not like '%Player 05%' and v::text not like '%Player 07%' and pg_temp.person(v, 5) is null and pg_temp.person(v, 7) is null from s where k = 'free2'));
select pg_temp.at_jail(pg_temp.id('r'), 116, '{4,5,7}', 3);
select pg_temp.at_jail(pg_temp.id('r'), 128, '{4,5,7}', 3);
select pg_temp.ok('one at a time: staying put frees nobody else, not the rescuer nor the one who just got out', pg_temp.roles(pg_temp.id('r'), 'jailed') = '{4,6}' and pg_temp.rescue(pg_temp.id('r'), 5)->>'must_leave' = 'true');

-- ---------- safe time ----------
select pg_temp.play_to(pg_temp.id('r'), 117.5);
select pg_temp.fails('safe: can''t be tagged, and says how long', format('select pg_temp.tag(%L, 5, 2)', pg_temp.id('r')), 'You can''t be tagged for 13 more seconds');
select pg_temp.play_to(pg_temp.id('r'), 129.2);
select pg_temp.fails('safe: one second is one second', format('select pg_temp.tag(%L, 5, 2)', pg_temp.id('r')), 'You can''t be tagged for 1 more second');
select pg_temp.ok('safe: a refused tag changes nothing', (pg_temp.pl(pg_temp.id('r'), 2)).tags = 2 and (pg_temp.pl(pg_temp.id('r'), 5)).times_jailed = 1 and (pg_temp.pl(pg_temp.id('r'), 5)).caught_s is null);
-- A four-minute pause with 12 seconds of it left.
create function pg_temp.pause_for(gid uuid, secs int) returns void language plpgsql as $$
begin
  update public.games set status = 'PAUSED', paused_at = now() - make_interval(secs => secs), ends_at = ends_at - make_interval(secs => secs), seek_starts_at = seek_starts_at - make_interval(secs => secs) where id = gid;
  update public.curfew_games set tick_at = tick_at - make_interval(secs => secs) where game_id = gid;
  update public.curfew_players set fix_at = fix_at - make_interval(secs => secs) where game_id = gid;
  update public.player_positions set recorded_at = recorded_at - make_interval(secs => secs) where game_id = gid;
  perform pg_temp.as_user(1); perform public.resume_game(gid);
  delete from public.mode_ticks where game_id = gid;
end $$;
select pg_temp.tick(pg_temp.id('r'), 118);
select pg_temp.pause_for(pg_temp.id('r'), 240);
select pg_temp.ok('safe: a pause doesn''t use it up', pg_temp.sees(pg_temp.id('r'), 5)->'me'->>'safe_until_s' = '130');
select pg_temp.fails('safe: still can''t be tagged after it', format('select pg_temp.tag(%L, 5, 2)', pg_temp.id('r')), 'You can''t be tagged for 12 more seconds');
select pg_temp.play_to(pg_temp.id('r'), 130), pg_temp.tag(pg_temp.id('r'), 5, 3);
select pg_temp.ok('safe: over at 20 seconds, and back to jail', pg_temp.sees(pg_temp.id('r'), 5)->'me' @> '{"role":"jailed","jailed_at_s":130,"safe_until_s":null}' and (pg_temp.pl(pg_temp.id('r'), 5)).times_jailed = 2);

-- ---------- leaving and coming back; undo from jail ----------
select pg_temp.at_jail(pg_temp.id('r'), 140, '{7}', 16);
select pg_temp.ok('leaving the circle clears it', pg_temp.rescue(pg_temp.id('r'), 7) = 'null' and not (pg_temp.pl(pg_temp.id('r'), 7)).must_leave);
select pg_temp.at_jail(pg_temp.id('r'), 145, '{7,4,5}');
select pg_temp.at_jail(pg_temp.id('r'), 152, '{7}', 16);
select pg_temp.at_jail(pg_temp.id('r'), 156, '{7}');
select pg_temp.ok('stepping out starts the ten seconds over', pg_temp.roles(pg_temp.id('r'), 'jailed') = '{4,5,6}' and pg_temp.rescue(pg_temp.id('r'), 7)->>'progress_s' = '0');
select pg_temp.at_jail(pg_temp.id('r'), 166, '{7}');
select pg_temp.ok('and frees a second person: longest in jail when nobody''s picked', pg_temp.roles(pg_temp.id('r'), 'jailed') = '{5,6}' and (pg_temp.pl(pg_temp.id('r'), 7)).rescues = 2);
select pg_temp.fails('undo from jail: not by the player', format('select pg_temp.as_user(6), public.curfew_undo_tag(%L, %L)', pg_temp.id('r'), pg_temp.u(6)), 'Only this game''s organizer%');
select pg_temp.fails('undo: someone who was already freed has no tag', format('select pg_temp.as_user(1), public.curfew_undo_tag(%L, %L)', pg_temp.id('r'), pg_temp.u(4)), 'They haven''t been tagged');
select pg_temp.as_user(1), public.curfew_undo_tag(pg_temp.id('r'), pg_temp.u(6));
select pg_temp.ok('undo from jail: a runner again, tag taken back, time in jail doesn''t count, told in words that fit',
  (pg_temp.pl(pg_temp.id('r'), 6)).times_jailed = 0 and (pg_temp.pl(pg_temp.id('r'), 6)).jailed_s = 0 and (pg_temp.pl(pg_temp.id('r'), 3)).tags = 1
  and pg_temp.sees(pg_temp.id('r'), 6)->'me' @> '{"role":"runner","jailed_at_s":null,"safe_until_s":null}'
  and (select user_ids = array[pg_temp.u(6)] and body = 'The organizer took back your tag, so you''re out of jail. Stay in the light.' from public.push_outbox where game_id = pg_temp.id('r') and title = '🏃 You''re a runner again'));

-- ---------- an organizer who hunts can still take back a tag ----------
select pg_temp.jail_game('orghunt', '{}', '{1,3,4,5}', '{1,3}');
select pg_temp.ok('organizer hunting: nobody to undo yet', pg_temp.sees(pg_temp.id('orghunt'), 1)->'undo' = '[]');
select pg_temp.play_to(pg_temp.id('orghunt'), 50), pg_temp.tag(pg_temp.id('orghunt'), 4, 3);
insert into s select 'oh' || n, pg_temp.sees(pg_temp.id('orghunt'), n) from unnest('{1,3,4,5}'::int[]) n;
select pg_temp.ok('organizer hunting: gets who they can undo, and the jail list stays empty',
  (select v->'undo' = jsonb_build_array(pg_temp.u(4)) and v->'jail'->'people' = '[]' and v->>'organizer_view' = 'false' from s where k = 'oh1'));
select pg_temp.ok('organizer hunting: nobody else gets that', (select count(*) = 3 and bool_and(not v ? 'undo') from s where k in ('oh3','oh4','oh5')));
select pg_temp.as_user(1), public.curfew_undo_tag(pg_temp.id('orghunt'), pg_temp.u(4));
select pg_temp.ok('organizer hunting: the undo works', pg_temp.roles(pg_temp.id('orghunt'), 'runner') = '{4,5}' and pg_temp.sees(pg_temp.id('orghunt'), 1)->'undo' = '[]');

-- ---------- pauses, late ticks and quiet phones in the middle ----------
select pg_temp.jail_game('p');
select pg_temp.play_to(pg_temp.id('p'), 50), pg_temp.tag(pg_temp.id('p'), 4, 2);
select pg_temp.at_jail(pg_temp.id('p'), 100, '{4,7}');
select pg_temp.at_jail(pg_temp.id('p'), 106, '{7}');
select pg_temp.pause_for(pg_temp.id('p'), 300);
select public.tick_game(pg_temp.id('p'));
select pg_temp.ok('pause mid-rescue: progress stays, the pause isn''t counted, and the jailed player hasn''t left',
  pg_temp.rescue(pg_temp.id('p'), 7) = jsonb_build_object('target', pg_temp.u(4), 'progress_s', 6, 'need_s', 10, 'must_leave', false) and pg_temp.roles(pg_temp.id('p'), 'jailed') = '{4}');
select pg_temp.pos(pg_temp.id('p'), 7, 0, 0);
delete from public.mode_ticks where game_id = pg_temp.id('p');
select public.tick_game(pg_temp.id('p'));
select pg_temp.ok('pause mid-rescue: the first location after it doesn''t finish it either', pg_temp.roles(pg_temp.id('p'), 'jailed') = '{4}');
select pg_temp.at_jail(pg_temp.id('p'), 109, '{7}');
select pg_temp.ok('pause mid-rescue: 9 seconds of play', pg_temp.roles(pg_temp.id('p'), 'jailed') = '{4}');
select pg_temp.at_jail(pg_temp.id('p'), 110, '{7}');
select pg_temp.ok('pause mid-rescue: 10 seconds of play', pg_temp.roles(pg_temp.id('p'), 'jailed') = '{}' and (pg_temp.pl(pg_temp.id('p'), 4)).safe_until_s = 130);

select pg_temp.jail_game('late');
select pg_temp.play_to(pg_temp.id('late'), 50), pg_temp.tag(pg_temp.id('late'), 4, 2);
select pg_temp.at_jail(pg_temp.id('late'), 100, '{4,7}');
select pg_temp.tick(pg_temp.id('late'), 108);
select pg_temp.tick(pg_temp.id('late'), 120);
select pg_temp.ok('late: one location and then silence frees nobody, and progress doesn''t run away',
  pg_temp.roles(pg_temp.id('late'), 'jailed') = '{4}' and pg_temp.rescue(pg_temp.id('late'), 7)->>'progress_s' = '6');
-- The next tick is 25 seconds later; the phone's newest location is from second 112.
select pg_temp.pos(pg_temp.id('late'), 7, 0, 0, 5, 13), pg_temp.tick(pg_temp.id('late'), 125);
select pg_temp.ok('late: a tick that comes late still counts the ten seconds, and safe time starts now', pg_temp.roles(pg_temp.id('late'), 'jailed') = '{}' and (pg_temp.pl(pg_temp.id('late'), 4)).safe_until_s = 145);
select pg_temp.play_to(pg_temp.id('late'), 200), pg_temp.tag(pg_temp.id('late'), 4, 2);
select pg_temp.at_jail(pg_temp.id('late'), 205, '{7}', 50);
select pg_temp.at_jail(pg_temp.id('late'), 210, '{4,7}');
select pg_temp.at_jail(pg_temp.id('late'), 245, '{4,7}');
select pg_temp.ok('quiet: more than 30 seconds between two locations starts over', pg_temp.roles(pg_temp.id('late'), 'jailed') = '{4}' and pg_temp.rescue(pg_temp.id('late'), 7)->>'progress_s' = '0');
select pg_temp.tick(pg_temp.id('late'), 306);
select pg_temp.ok('quiet: after a minute they''re not in the circle any more', pg_temp.rescue(pg_temp.id('late'), 7) = 'null');
-- Finished in the last seconds, with the only tick after the end.
select pg_temp.at_jail(pg_temp.id('late'), 1185, '{4,7}');
select pg_temp.pos(pg_temp.id('late'), 7, 0, 0), pg_temp.pos(pg_temp.id('late'), 4, 0, 0), pg_temp.tick(pg_temp.id('late'), 1205);
select pg_temp.as_user(4);
select pg_temp.ok('late: a rescue finished just before time runs out counts, without a push about safe time',
  (select v->>'end_reason' = '5 runners made it' and v->'me'->>'survived' = 'true' from (select public.mode_results(pg_temp.id('late')) v) x)
  and (select count(*) = 1 from public.push_outbox where game_id = pg_temp.id('late') and title = '🔓 You''re free'));

-- ---------- nobody there yet; two rescuers; a rescuer who's tagged ----------
select pg_temp.jail_game('two');
select pg_temp.at_jail(pg_temp.id('two'), 90, '{7}');
select pg_temp.play_to(pg_temp.id('two'), 91), pg_temp.tag(pg_temp.id('two'), 4, 2);
select pg_temp.play_to(pg_temp.id('two'), 92), pg_temp.tag(pg_temp.id('two'), 5, 2);
select pg_temp.at_jail(pg_temp.id('two'), 104, '{7}');
select pg_temp.ok('nobody has arrived: the time keeps, for nobody yet', pg_temp.rescue(pg_temp.id('two'), 7) = '{"target":null,"progress_s":10,"need_s":10,"must_leave":false}' and pg_temp.roles(pg_temp.id('two'), 'jailed') = '{4,5}');
select pg_temp.at_jail(pg_temp.id('two'), 106, '{5}', 12);
select pg_temp.ok('the first arrival is freed at once, even with someone else in jail longer', pg_temp.roles(pg_temp.id('two'), 'jailed') = '{4}');
select pg_temp.play_to(pg_temp.id('two'), 130), pg_temp.tag(pg_temp.id('two'), 6, 3);
select pg_temp.play_to(pg_temp.id('two'), 131), pg_temp.tag(pg_temp.id('two'), 5, 3);
select pg_temp.at_jail(pg_temp.id('two'), 140, '{7}', 40);
select pg_temp.at_jail(pg_temp.id('two'), 200, '{4,5,6,7,8}', 5);
select pg_temp.ok('two rescuers: each is shown a different person', pg_temp.rescue(pg_temp.id('two'), 7)->>'target' = pg_temp.u(4)::text and pg_temp.rescue(pg_temp.id('two'), 8)->>'target' = pg_temp.u(6)::text);
select pg_temp.as_user(8), public.curfew_pick_rescue(pg_temp.id('two'), pg_temp.u(4));
select pg_temp.ok('two rescuers: a pick comes before "longest in jail"', pg_temp.rescue(pg_temp.id('two'), 7)->>'target' = pg_temp.u(6)::text and pg_temp.rescue(pg_temp.id('two'), 8)->>'target' = pg_temp.u(4)::text);
select pg_temp.as_user(7), public.curfew_pick_rescue(pg_temp.id('two'), pg_temp.u(4));
select pg_temp.at_jail(pg_temp.id('two'), 210, '{7,8}', 5);
select pg_temp.ok('two rescuers, same pick, same second: two different people get out', pg_temp.roles(pg_temp.id('two'), 'jailed') = '{5}'
  and (pg_temp.pl(pg_temp.id('two'), 7)).rescues = 2 and (pg_temp.pl(pg_temp.id('two'), 8)).rescues = 1 and pg_temp.pushes(pg_temp.id('two'), '🔓 2 people broke out of jail') = 1);
select pg_temp.tick(pg_temp.id('two'), 210), pg_temp.tick(pg_temp.id('two'), 210);
select pg_temp.ok('ticking again changes nothing', pg_temp.roles(pg_temp.id('two'), 'jailed') = '{5}' and pg_temp.pushes(pg_temp.id('two'), '🔓%') = 5);
-- 7 leaves and comes back, then is tagged 6 seconds in.
select pg_temp.at_jail(pg_temp.id('two'), 220, '{7,8}', 40);
select pg_temp.at_jail(pg_temp.id('two'), 230, '{5,7}');
select pg_temp.at_jail(pg_temp.id('two'), 236, '{5,7}');
select pg_temp.tag(pg_temp.id('two'), 7, 2);
select pg_temp.at_jail(pg_temp.id('two'), 245, '{5,7}');
select pg_temp.ok('a rescuer tagged mid-rescue: in jail (already there), nobody freed', pg_temp.roles(pg_temp.id('two'), 'jailed') = '{5,7}'
  and pg_temp.sees(pg_temp.id('two'), 7)->'me' @> '{"role":"jailed","at_jail":true,"rescue":null,"rescues":2}');
-- 8 finishes, but the tick for it hasn't run when the hunter gets them.
select pg_temp.at_jail(pg_temp.id('two'), 250, '{5,7,8}');
select pg_temp.pos(pg_temp.id('two'), 8, 0, 0), pg_temp.play_to(pg_temp.id('two'), 261);
insert into public.mode_ticks values (pg_temp.id('two'), now());
select pg_temp.tag(pg_temp.id('two'), 8, 2);
select pg_temp.ok('a rescuer tagged right after finishing: the rescue counts', pg_temp.roles(pg_temp.id('two'), 'jailed') = '{7,8}' and (pg_temp.pl(pg_temp.id('two'), 8)).rescues = 2
  and (pg_temp.pl(pg_temp.id('two'), 5)).caught_s is null);

-- ---------- people who go ----------
select pg_temp.at_jail(pg_temp.id('two'), 280, '{4}', 40);
select pg_temp.at_jail(pg_temp.id('two'), 290, '{4,7,8}', 5);
select pg_temp.as_user(4), public.curfew_pick_rescue(pg_temp.id('two'), pg_temp.u(7));
select pg_temp.as_user(1), public.remove_player(pg_temp.id('two'), pg_temp.u(7), 'Went home');
select pg_temp.ok('a jailed player who leaves: off the list and the count, and the rescue moves on',
  (select v->'counts'->>'jailed' = '1' and jsonb_array_length(v->'jail'->'people') = 1 and v->'me'->'rescue'->>'target' = pg_temp.u(8)::text from (select pg_temp.sees(pg_temp.id('two'), 4) v) x));
select pg_temp.fails('a jailed player who left can''t be picked', format('select pg_temp.as_user(4), public.curfew_pick_rescue(%L, %L)', pg_temp.id('two'), pg_temp.u(7)), 'They''re not in jail');
select pg_temp.at_jail(pg_temp.id('two'), 300, '{4}', 5);
select pg_temp.ok('and someone else gets out', pg_temp.roles(pg_temp.id('two'), 'runner') @> '{8}' and (pg_temp.pl(pg_temp.id('two'), 4)).rescues = 1);

-- ---------- too close ----------
select pg_temp.at_jail(pg_temp.id('two'), 400, '{2}', 14), pg_temp.at_jail(pg_temp.id('two'), 400, '{3}', 16);
select pg_temp.at_jail(pg_temp.id('two'), 419, '{2}', 14);
select pg_temp.ok('too close: not at 19 seconds', pg_temp.sees(pg_temp.id('two'), 2)->'me'->>'too_close' = 'false');
select pg_temp.at_jail(pg_temp.id('two'), 420, '{2}', 14), pg_temp.at_jail(pg_temp.id('two'), 420, '{3}', 16);
select pg_temp.ok('too close: at 20 seconds, only for that hunter, and no push', pg_temp.sees(pg_temp.id('two'), 2)->'me'->>'too_close' = 'true' and pg_temp.sees(pg_temp.id('two'), 3)->'me'->>'too_close' = 'false'
  and pg_temp.sees(pg_temp.id('two'), 2)->'me'->'rescue' = 'null' and not exists(select 1 from public.push_outbox where game_id = pg_temp.id('two') and body like '%tep back%'));
select pg_temp.at_jail(pg_temp.id('two'), 425, '{2}', 16);
select pg_temp.ok('too close: over once they step back', pg_temp.sees(pg_temp.id('two'), 2)->'me'->>'too_close' = 'false');

-- ---------- endings and results ----------
select pg_temp.jail_game('end', '{}', '{2,4,5,6}', '{2}');
select pg_temp.play_to(pg_temp.id('end'), 100), pg_temp.tag(pg_temp.id('end'), 4, 2);
select pg_temp.at_jail(pg_temp.id('end'), 190, '{4,5}');
select pg_temp.at_jail(pg_temp.id('end'), 200, '{4,5}');
select pg_temp.play_to(pg_temp.id('end'), 300), pg_temp.tag(pg_temp.id('end'), 5, 2);
select pg_temp.play_to(pg_temp.id('end'), 350), pg_temp.tag(pg_temp.id('end'), 6);
select pg_temp.ok('people in jail don''t end it while someone is free', (select status = 'ACTIVE' from public.games where id = pg_temp.id('end')));
select pg_temp.play_to(pg_temp.id('end'), 500), pg_temp.tag(pg_temp.id('end'), 4, 2);
select pg_temp.ok('the last free runner is tagged: over at once', (select status = 'FINISHED' and end_reason = 'Every runner was caught' from public.games where id = pg_temp.id('end')));
select pg_temp.as_user(4);
set local role authenticated;
insert into s values ('end4', public.mode_results(pg_temp.id('end')));
reset role;
select pg_temp.ok('results: ranked by time free, jail left out', (select jsonb_agg(jsonb_build_array(r->>'name', r->'place', r->'lasted_s', r->'survived', r->'rescues')) from s, jsonb_array_elements(v->'runners') r where k = 'end4')
  = '[["Player 04",1,400,false,0],["Player 06",2,350,false,0],["Player 05",3,300,false,1]]');
select pg_temp.ok('results: mine, the game''s setting and the most rescues', (select v->'me' @> '{"role":"jailed","rescues":0,"times_jailed":2,"lasted_s":400,"tagged_at_s":500,"tags":0}' and v->>'on_tag' = 'jail'
  and v->'most_rescues' = '{"name":"Player 05","rescues":1}' and v->'most_tags' = '{"name":"Player 02","tags":3}' and v->'survivors' = '[]' and jsonb_array_length(v->'hunters') = 1 from s where k = 'end4'));
select pg_temp.fails('over: nobody to pick', format('select pg_temp.as_user(5), public.curfew_pick_rescue(%L, %L)', pg_temp.id('end'), pg_temp.u(4)), 'This game is over');

select pg_temp.jail_game('time', '{}', '{2,4,5,6,7}', '{2}');
select pg_temp.play_to(pg_temp.id('time'), 100), pg_temp.tag(pg_temp.id('time'), 4, 2);
select pg_temp.at_jail(pg_temp.id('time'), 190, '{4,5}');
select pg_temp.at_jail(pg_temp.id('time'), 200, '{4,5}');
select pg_temp.play_to(pg_temp.id('time'), 900), pg_temp.tag(pg_temp.id('time'), 7, 2);
select pg_temp.as_user(1), public.pause_game(pg_temp.id('time'), 'Water');
select pg_temp.fails('paused: no picking', format('select pg_temp.as_user(5), public.curfew_pick_rescue(%L, %L)', pg_temp.id('time'), pg_temp.u(7)), 'The game is paused');
select pg_temp.ok('paused: nobody''s place, and nobody''s name from the jail', (select bool_and(not pg_temp.sees(pg_temp.id('time'), n) ?| array['people','jail','me']) from unnest('{1,2,5,7}'::int[]) n));
select pg_temp.as_user(1), public.resume_game(pg_temp.id('time'));
select pg_temp.tick(pg_temp.id('time'), 1201);
select pg_temp.as_user(4);
insert into s values ('time4', public.mode_results(pg_temp.id('time')));
select pg_temp.ok('time runs out: only free runners made it; they share 1st, jail time or not', (select v->>'end_reason' = '3 runners made it'
  and (select jsonb_agg(jsonb_build_array(r->>'name', r->'place', r->'lasted_s', r->'survived', r->'shared')) from jsonb_array_elements(v->'runners') r)
    = '[["Player 04",1,1100,true,true],["Player 05",1,1200,true,true],["Player 06",1,1200,true,true],["Player 07",4,900,false,false]]' from s where k = 'time4'));
select pg_temp.ok('results without a jail say so', (select v->>'on_tag' = 'join' and v->'most_rescues' = 'null' and v->'me' @> '{"rescues":0,"times_jailed":0}' from s where k = 'res6'));

-- The last free runner goes home while others sit in jail.
select pg_temp.jail_game('lasthome', '{}', '{2,4,5}', '{2}');
select pg_temp.play_to(pg_temp.id('lasthome'), 100), pg_temp.tag(pg_temp.id('lasthome'), 4, 2);
select pg_temp.as_user(1), public.remove_player(pg_temp.id('lasthome'), pg_temp.u(5), 'Went home');
select pg_temp.tick(pg_temp.id('lasthome'), 110);
select pg_temp.ok('no free runner left: the game ends', (select status = 'FINISHED' and end_reason = 'Every runner was caught' from public.games where id = pg_temp.id('lasthome')));

-- ---------- privacy in a jail game, all at once ----------
-- 4 and 5 in jail, 6 getting one out, 7 free elsewhere, 8 outside the light too long.
select pg_temp.jail_game('priv');
select pg_temp.play_to(pg_temp.id('priv'), 50), pg_temp.tag(pg_temp.id('priv'), 4, 2), pg_temp.tag(pg_temp.id('priv'), 5, 2);
select pg_temp.pos(pg_temp.id('priv'), 8, 400, 8), pg_temp.tick(pg_temp.id('priv'), 60);
select pg_temp.pos(pg_temp.id('priv'), n, n, n / 2.0) from unnest('{4,5,6}'::int[]) n;
select pg_temp.pos(pg_temp.id('priv'), n, 10 * n, 7 * n) from unnest('{2,3,7}'::int[]) n;
select pg_temp.pos(pg_temp.id('priv'), 8, 400, 8), pg_temp.tick(pg_temp.id('priv'), 121);
create temp table jviews on commit drop as select n, pg_temp.sees(pg_temp.id('priv'), n) v from unnest('{1,2,3,4,5,6,7,8}'::int[]) n;
create temp table jleaks on commit drop as
  select w.n viewer, o.n other, w.v::text like '%' || pp.lat::text || '%' or pg_temp.person(w.v, o.n) is not null as place_seen,
         w.v::text like '%' || pg_temp.u(o.n) || '%' or w.v::text like '%Player 0' || o.n || '%' as named
    from jviews w cross join unnest('{2,3,4,5,6,7,8}'::int[]) o(n)
    join public.player_positions pp on pp.game_id = pg_temp.id('priv') and pp.user_id = pg_temp.u(o.n);
select pg_temp.ok('privacy: free and jailed runners see no one else''s place', (select count(*) = 5 and bool_and(viewer = other) from jleaks where viewer >= 4 and place_seen));
select pg_temp.ok('privacy: hunters see hunters and the exposed runner', (select bool_and(a = '{2,3,8}') from (select array_agg(other order by other) a from jleaks where viewer in (2,3) and place_seen group by viewer) x));
select pg_temp.ok('privacy: hunters get no name or id of anyone in jail, of the rescuer or of a free runner', (select bool_and(a = '{2,3,8}') from (select array_agg(other order by other) a from jleaks where viewer in (2,3) and named group by viewer) x));
select pg_temp.ok('privacy: jailed players get the jail''s names and not the rescuer''s', (select bool_and(a = '{4,5}') from (select array_agg(other order by other) a from jleaks where viewer in (4,5) and named group by viewer) x));
select pg_temp.ok('privacy: free runners get the jail and the hunters'' names, not who else is free',
  (select bool_and(a = (select array_agg(x order by x) from unnest(array[2,3,4,5,viewer]) x)) from (select viewer, array_agg(other order by other) a from jleaks where viewer >= 6 and named group by viewer) x));
select pg_temp.ok('privacy: only the rescuer sees the rescue', (select bool_and((v->'me'->'rescue' <> 'null') = (n = 6)) from jviews where n > 1));
select pg_temp.ok('privacy: the watching organizer sees all seven', (select count(*) = 7 from jleaks where viewer = 1 and place_seen));
select pg_temp.fails('privacy: strangers get nothing from a jail game', format('select pg_temp.sees(%L, 10)', pg_temp.id('priv')), 'You''re not in this game');
select pg_temp.as_user(7);
set local role authenticated;
select pg_temp.fails('privacy: nor may anyone list the jail directly', format('select * from public.curfew_in_jail(%L, 1)', pg_temp.id('priv')), 'permission denied%');
select pg_temp.fails('privacy: nor read where it was put', 'select * from public.curfew_jail_spots', 'permission denied%');
reset role;

-- Accounts, last because the people are gone for good. 6 has picked 5, who deletes theirs.
select pg_temp.as_user(6), public.curfew_pick_rescue(pg_temp.id('priv'), pg_temp.u(5));
select pg_temp.as_user(5), public.delete_account();
select pg_temp.pos(pg_temp.id('priv'), 4, 4, 2), pg_temp.pos(pg_temp.id('priv'), 6, 6, 3), pg_temp.tick(pg_temp.id('priv'), 131);
select pg_temp.ok('a jailed player deletes their account: the rescue goes to the other one and the game goes on',
  pg_temp.roles(pg_temp.id('priv'), 'jailed') = '{}' and pg_temp.roles(pg_temp.id('priv'), 'runner') = '{4,6,7,8}' and (select status = 'ACTIVE' from public.games where id = pg_temp.id('priv')));
select pg_temp.play_to(pg_temp.id('priv'), 200), pg_temp.tag(pg_temp.id('priv'), 4, 2);
select pg_temp.as_user(n), public.delete_account() from unnest('{6,7,8}'::int[]) n;
select pg_temp.tick(pg_temp.id('priv'), 210);
select pg_temp.ok('the last free runners delete their accounts: the game ends', (select status = 'FINISHED' and end_reason = 'Every runner was caught' from public.games where id = pg_temp.id('priv')));
select pg_temp.as_user(4);
select pg_temp.ok('and its results still open', (select v->'me' @> '{"times_jailed":2,"place":1}' and jsonb_array_length(v->'runners') = 1 from (select public.mode_results(pg_temp.id('priv')) v) x));
select pg_temp.as_user(1);
select public.delete_game(pg_temp.id('late'));
select pg_temp.ok('deleting a jail game takes its rows along', not exists(select 1 from public.curfew_players where game_id = pg_temp.id('late')));
insert into public.curfew_jail_spots values (pg_temp.id('bare'), 40, -111);
select public.delete_game(pg_temp.id('bare'));
select pg_temp.ok('and where its jail was put', not exists(select 1 from public.curfew_jail_spots where game_id = pg_temp.id('bare')));

-- ---------- the real reporting path, and accounts ----------
update public.mode_ticks set ticked_at = now() - interval '5 seconds';
select pg_temp.as_user(3);
set local role authenticated;
select pg_temp.ok('a phone reports through report_location and it counts', (public.report_location(pg_temp.id('orgplay'), 40.25, -111.6585, 6, now() + interval '1 second')->>'tracking')::boolean);
reset role;
select pg_temp.tick(pg_temp.id('orgplay'), 140);
select pg_temp.ok('far away by the real path: outside', (pg_temp.pl(pg_temp.id('orgplay'), 3)).out_since_s = 140);
select pg_temp.as_user(3), public.curfew_tagged(pg_temp.id('orgplay'), pg_temp.u(2));
delete from auth.users where id = pg_temp.u(2);
select pg_temp.tick(pg_temp.id('orgplay'), 150);
select pg_temp.ok('deleting an account mid-game removes their rows and the game goes on',
  not exists(select 1 from public.curfew_players where user_id = pg_temp.u(2)) and (pg_temp.pl(pg_temp.id('orgplay'), 3)).caught_s = 140 and (pg_temp.pl(pg_temp.id('orgplay'), 3)).caught_by is null
  and pg_temp.sees(pg_temp.id('orgplay'), 1)->'counts' = '{"runners":2,"hunters":1,"jailed":0}');
select pg_temp.as_user(1);
select public.curfew_undo_tag(pg_temp.id('orgplay'), pg_temp.u(3));
select pg_temp.ok('undo works after the tagger is gone', pg_temp.roles(pg_temp.id('orgplay'), 'runner') = '{1,3,4}');
select public.delete_game(pg_temp.id('g'));
select pg_temp.ok('deleting a game takes its Curfew rows along', not exists(select 1 from public.curfew_games where game_id = pg_temp.id('g')) and not exists(select 1 from public.curfew_players where game_id = pg_temp.id('g')));

-- ---------- wrong game ----------
insert into ids values ('sar', public.create_game('Sardines', 'instant', null, ''));
select pg_temp.as_user(4), public.join_game((select join_code from public.games where id = pg_temp.id('sar')));
select pg_temp.fails('a Sardines game refuses Curfew tags', format('select public.curfew_tagged(%L)', pg_temp.id('sar')), 'That isn''t part of this game');

-- ---------- who may call what ----------
select pg_temp.ok('private: ' || p.oid::regprocedure, not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute'))
  from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname like 'curfew\_%' and p.proname not in ('curfew_tagged','curfew_undo_tag','curfew_pick_rescue');
select pg_temp.ok('signed-in only: ' || p.oid::regprocedure, has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute'))
  from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('curfew_tagged','curfew_undo_tag','curfew_pick_rescue','set_jail','game_jail');
select pg_temp.ok('locked search path: ' || p.proname, 'search_path=""' = any(p.proconfig)) from pg_proc p
 where p.pronamespace = 'public'::regnamespace and (p.proname like 'curfew\_%' or p.proname in ('set_jail','game_jail'));
select pg_temp.ok('locked down and not broadcast: ' || t,
  not has_table_privilege('authenticated', 'public.' || t, 'select, insert, update, delete') and not has_table_privilege('anon', 'public.' || t, 'select, insert, update, delete')
  and (select relrowsecurity from pg_class where oid = ('public.' || t)::regclass) and not exists(select 1 from pg_publication_tables where tablename = t))
  from unnest(array['curfew_games','curfew_players','curfew_jail_spots']) t;

do $$ begin
  raise exception 'TEST RESULTS %', (select json_agg(json_build_object('check', check_name, 'result', result) order by at) from out);
end $$;
rollback;
