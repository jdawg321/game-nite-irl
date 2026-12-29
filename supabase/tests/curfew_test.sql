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
-- A started game. Everyone in `players` joins; `hunters` are picked by hand when given.
create function pg_temp.make(k_ text, players int[], hunters int[], cfg jsonb default '{}', radius int default 220) returns uuid language plpgsql as $$
declare gid uuid; i int; code text;
begin
  perform pg_temp.as_user(1);
  gid := public.create_game('Curfew ' || k_, 'instant', null, 'Provo',
    '{"minPlayers":2}'::jsonb || case when hunters is null then '{}'::jsonb else jsonb_build_object('method','manual','hunters',greatest(1,cardinality(hunters))) end || cfg, 'curfew');
  insert into ids values (k_, gid);
  select join_code into code from public.games where id = gid;
  foreach i in array players loop
    perform pg_temp.as_user(i); perform public.join_game(code, array['curfew']);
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
  (select bool_and(v ?& array['me','light','lantern','next_lantern_s','counts','hint','next_hint_s','taggers','people','phase','elapsed_s']
     and v->'me' ?& array['role','started_as','tags','tagged_at_s','unseen_until_s','outside','outside_s','exposed','lantern_progress_s']
     and v->'light' = v->'light' || '{"hold_s":300,"shrink_s":720}' and v->'light'->'start' ?& array['lat','lng','radius_m'] and v->'light'->'end' ?& array['lat','lng','radius_m']
     and v->'people'->0 ?& array['user_id','name','lat','lng','group','stale','outside','recorded_at']
     and v->'counts' = '{"runners":4,"hunters":2}' and v->>'next_hint_s' = '120' and v->>'next_lantern_s' = '240') from s where k in ('r4','h2')));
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
  (select v->'me' = v->'me' || '{"role":"hunter","started_as":"runner","tagged_at_s":700,"tags":0,"outside":false,"exposed":false}' and v->'counts' = '{"runners":3,"hunters":3}' and v->'taggers' = '[]' from s where k = 'tag5')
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
select pg_temp.ok('someone who was removed isn''t counted', pg_temp.sees(pg_temp.id('one'), 4)->'counts' = '{"runners":1,"hunters":1}');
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
  and pg_temp.sees(pg_temp.id('orgplay'), 1)->'counts' = '{"runners":2,"hunters":1}');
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
  from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname like 'curfew\_%' and p.proname not in ('curfew_tagged','curfew_undo_tag');
select pg_temp.ok('signed-in only: ' || p.oid::regprocedure, has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute'))
  from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('curfew_tagged','curfew_undo_tag');
select pg_temp.ok('locked search path: ' || p.proname, 'search_path=""' = any(p.proconfig)) from pg_proc p
 where p.pronamespace = 'public'::regnamespace and p.proname like 'curfew\_%';
select pg_temp.ok('locked down and not broadcast: ' || t,
  not has_table_privilege('authenticated', 'public.' || t, 'select, insert, update, delete') and not has_table_privilege('anon', 'public.' || t, 'select, insert, update, delete')
  and (select relrowsecurity from pg_class where oid = ('public.' || t)::regclass) and not exists(select 1 from pg_publication_tables where tablename = t))
  from unnest(array['curfew_games','curfew_players']) t;

do $$ begin
  raise exception 'TEST RESULTS %', (select json_agg(json_build_object('check', check_name, 'result', result) order by at) from out);
end $$;
rollback;
