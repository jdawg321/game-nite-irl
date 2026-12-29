-- One whole game of Curfew and one of Hot Zone, from creating them to the results, with the
-- same calls and settings the app sends. 14 people play Curfew, 16 play Hot Zone, and player 1
-- organizes and watches. Everything runs in one transaction and is ROLLED BACK.
-- The single rules have their own files (curfew_test.sql, hot_zone_test.sql). This one checks
-- that a game holds together, and prints real replies for the app's decoding test:
--   node supabase/tests/local/run.mjs modes_full_game --fixtures ios/GameNiteTests/Fixtures
begin;

create temp table out(at timestamptz default clock_timestamp(), check_name text, result text) on commit drop;
create temp table ids(k text primary key, v uuid) on commit drop;
create function pg_temp.ok(name text, cond boolean) returns void language sql as $$
  insert into out(check_name, result) values (name, case when coalesce(cond, false) then 'PASS' else 'FAIL' end) $$;
create function pg_temp.eq(name text, got text, want text) returns void language sql as $$
  insert into out(check_name, result) values (name, case when got = want then 'PASS' else 'FAIL: ' || coalesce(got, 'null') || ', expected ' || want end) $$;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('00000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.n(u uuid) returns int language sql as $$ select right(u::text, 12)::int $$;
create function pg_temp.id(name text) returns uuid language sql as $$ select v from ids where k = name $$;

-- Runs one call the way the app does: signed in as player n, with only an app user's rights.
create function pg_temp.app(n int, q text) returns text language plpgsql as $$
declare r text;
begin
  perform set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', pg_temp.u(n)), true);
  set local role authenticated;
  execute q into r;
  reset role;
  return r;
end $$;
create function pg_temp.refused(name text, n int, q text, want text) returns void language plpgsql as $$
begin
  perform pg_temp.app(n, q);
  insert into out(check_name, result) values (name, 'FAIL: it was allowed');
exception when others then
  reset role;
  insert into out(check_name, result) values (name, case when sqlerrm like want then 'PASS' else 'FAIL: ' || sqlerrm end);
end $$;
create function pg_temp.sees(gid uuid, n int) returns jsonb language sql as $$
  select pg_temp.app(n, format('select public.mode_state(gid => %L)', gid))::jsonb $$;
create function pg_temp.result(gid uuid, n int) returns jsonb language sql as $$
  select pg_temp.app(n, format('select public.mode_results(gid => %L)', gid))::jsonb $$;
-- Hands a real reply to the test runner.
create function pg_temp.fixture(name text, body jsonb) returns void language plpgsql as $$
begin raise notice 'FIXTURE % %', name, body; end $$;
create function pg_temp.row_fixture(name text, gid uuid) returns void language sql as $$
  select pg_temp.fixture(name, to_jsonb(g)) from public.games g where g.id = gid $$;

-- A phone reports where it is. The game's clock doesn't move here: see `clock`.
create sequence pg_temp.fixes;
create function pg_temp.at(gid uuid, n int, lat double precision, lng double precision) returns void language sql as $$
  select pg_temp.app(n, format('select public.report_location(gid => %L, lat => %s, lng => %s, accuracy_m => 6, recorded_at => %L, on_demand => false)',
    gid, lat, lng, now() + nextval('pg_temp.fixes') * interval '1 microsecond')) $$;
-- Moves the clock to `el` seconds of play and ticks. now() stands still inside a transaction,
-- so the game is moved back instead.
create function pg_temp.clock(gid uuid, el double precision) returns void language plpgsql as $$
declare d int;
begin
  select (config->>'durationMin')::int * 60 into d from public.games where id = gid;
  update public.games set started_at = now() - interval '1 hour',
         seek_starts_at = now() - make_interval(secs => el), ends_at = now() + make_interval(secs => d - el) where id = gid;
  delete from public.mode_ticks where game_id = gid;
  perform pg_temp.app(1, format('select public.tick_game(gid => %L)', gid));
end $$;
-- A ten-minute pause at this moment. What everyone gets meanwhile lands in `body`.
create function pg_temp.pause(gid uuid, n int) returns jsonb language plpgsql as $$
declare body jsonb;
begin
  perform pg_temp.app(1, format('select public.pause_game(gid => %L, reason => ''Water break'', is_emergency => false)', gid));
  body := pg_temp.sees(gid, n);
  update public.games set paused_at = paused_at - interval '10 minutes', ends_at = ends_at - interval '10 minutes',
         seek_starts_at = seek_starts_at - interval '10 minutes' where id = gid;
  perform pg_temp.app(1, format('select public.resume_game(gid => %L)', gid));
  return body;
end $$;

insert into auth.users(id, instance_id, aud, role, email)
select pg_temp.u(i), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 't' || i || '@test.local'
  from generate_series(1, 17) i;
update public.profiles set age_ok = true, rules_ack_at = now(), is_organizer = (id = pg_temp.u(1)),
  display_name = (array['Jordan','Maya','Lucas','Ava','Theo','Sam','Priya','Leo','Nina','Dev','Eli','Kai','Zoe','Ben','Ivy','Omar','Ruth'])[pg_temp.n(id)]
 where id in (select pg_temp.u(i) from generate_series(1, 17) i);
insert into public.push_devices(token, user_id, env)
select repeat(lpad(i::text, 2, '0'), 32), pg_temp.u(i), 'production' from generate_series(1, 17) i;

-- ============================== Curfew ==============================
insert into ids values ('c', pg_temp.app(1, $q$select public.create_game(p_title => 'Friday Night Curfew', p_kind => 'instant', p_starts_at => null,
  p_location => 'Downtown Provo', p_mode => 'curfew', p_config => '{"hunters":2,"method":"random","headStart":true,"headStartMin":2,"durationMin":20,
  "lightEndPct":59,"hintEveryMin":2,"lanternSpots":2,"minPlayers":4,"capacity":50,"accuracyMax":20}')$q$)::uuid);
select pg_temp.app(1, format('select public.set_start_point(gid => %L, lat => 40.2338, lng => -111.6585, radius_m => 220)', pg_temp.id('c')));
create function pg_temp.join_all(gid uuid, last int) returns void language plpgsql as $$
declare i int; code text := (select join_code from public.games where id = gid);
begin
  for i in 2..last loop
    perform pg_temp.app(i, format('select public.join_game(code => %L, app_modes => ''{sardines,curfew,hot_zone}'')', code));
  end loop;
end $$;
select pg_temp.refused('curfew: an older app is told to update', 2,
  format('select public.join_game(code => %L)', (select join_code from public.games where id = pg_temp.id('c'))), 'Update Game Nite to play this one');
select pg_temp.join_all(pg_temp.id('c'), 15);
select pg_temp.app(1, format('select public.open_lobby(gid => %L)', pg_temp.id('c')));
select pg_temp.app(i, format('select public.set_ready(gid => %L, is_ready => true, lat => 40.2338, lng => -111.6585, accuracy_m => 6)', pg_temp.id('c')))
  from generate_series(2, 15) i;
select pg_temp.ok('curfew: 14 people joined and are here',
  (select count(*) = 14 and bool_and(ready) from public.game_players where game_id = pg_temp.id('c') and status = 'joined'));
select pg_temp.row_fixture('game_curfew_lobby', pg_temp.id('c'));
select pg_temp.app(1, format('select public.start_game(gid => %L)', pg_temp.id('c')));

-- h: the two hunters. r: the twelve runners, in order.
create temp table cast_ on commit drop as
select array_agg(pg_temp.n(user_id) order by user_id) filter (where role = 'hunter') h,
       array_agg(pg_temp.n(user_id) order by user_id) filter (where role = 'runner') r
  from public.game_roles where game_id = pg_temp.id('c');
select pg_temp.ok('curfew: two hunters and twelve runners', (select cardinality(h) = 2 and cardinality(r) = 12 from cast_));
create function pg_temp.h(i int) returns int language sql as $$ select h[i] from cast_ $$;
create function pg_temp.r(i int) returns int language sql as $$ select r[i] from cast_ $$;

-- Everyone walks inside the last circle, which the light always covers, except:
--   runner 1 is outside the light from 125 to 200, runner 2's phone is quiet from 125 to 235,
--   runners 3 and 4 stand by the first lantern.
create function pg_temp.curfew_step(gid uuid, el int) returns void language plpgsql as $$
declare c public.curfew_games; i int; n int; o record;
begin
  select * into c from public.curfew_games where game_id = gid;
  for n in 2..15 loop
    i := coalesce(array_position((select r from cast_), n), 0);
    if i = 2 and el between 125 and 235 then continue; end if;
    if i = 1 and el between 125 and 200 then
      select * into o from public.curfew_offset(40.2338, -111.6585, 300, 0);
    elsif i in (3, 4) and c.lantern_lit and c.lantern_n = 1 then
      o := row(c.lantern_lat, c.lantern_lng);
      perform pg_temp.at(gid, n, c.lantern_lat, c.lantern_lng);
      continue;
    else
      select * into o from public.curfew_offset(c.end_lat, c.end_lng, 40 + 5 * n, n * 0.45 + el / 300.0);
    end if;
    perform pg_temp.at(gid, n, o.o_lat, o.o_lng);
  end loop;
end $$;
-- What nobody may ever get, looked at as every player.
create temp table leaks(el int, n int, what text) on commit drop;
create function pg_temp.curfew_look(gid uuid, el int) returns void language plpgsql as $$
declare n int; s jsonb; role_ text;
begin
  for n in 2..15 loop
    s := pg_temp.sees(gid, n);
    select role::text into role_ from public.game_roles where game_id = gid and user_id = pg_temp.u(n);
    if s->'me'->>'role' <> role_ then insert into leaks values (el, n, 'wrong role'); end if;
    if role_ = 'runner' and (jsonb_array_length(s->'people') > 1 or s->'hint' <> 'null') then
      insert into leaks values (el, n, 'a runner got somebody''s place or a hint');
    end if;
    if exists(select 1 from jsonb_array_elements(s->'people') p
                join public.curfew_players cp on cp.game_id = gid and cp.user_id = (p->>'user_id')::uuid
               where p->>'group' = 'runner' and not cp.exposed and p->>'stale' <> 'true') then
      insert into leaks values (el, n, 'a hunter got a free runner''s place');
    end if;
  end loop;
end $$;

select pg_temp.curfew_step(pg_temp.id('c'), -120);
select pg_temp.fixture('curfew_countdown_hunter', pg_temp.sees(pg_temp.id('c'), pg_temp.h(1)));
select pg_temp.clock(pg_temp.id('c'), -60);
select pg_temp.fixture('curfew_head_start_hunter', pg_temp.sees(pg_temp.id('c'), pg_temp.h(1))),
       pg_temp.fixture('curfew_head_start_runner', pg_temp.sees(pg_temp.id('c'), pg_temp.r(1)));
select pg_temp.ok('curfew: head start, and hunters see only hunters',
  (select s->>'phase' = 'head_start' and jsonb_array_length(s->'people') = 2 from (select pg_temp.sees(pg_temp.id('c'), pg_temp.h(1)) s) x));

do $$
declare
  gid uuid := pg_temp.id('c');
  el int := 0;
  seen jsonb;
begin
  while el <= 1195 loop
    if (select status <> 'ACTIVE' from public.games where id = gid) then
      insert into out(check_name, result) values ('curfew: runs its whole length', 'FAIL: over at ' || el); exit;
    end if;
    perform pg_temp.curfew_step(gid, el);
    perform pg_temp.clock(gid, el);
    if el % 30 = 0 then perform pg_temp.curfew_look(gid, el); end if;
    case el
      when 10 then
        perform pg_temp.refused('curfew: a hunter can''t be tagged', pg_temp.h(1), format('select public.curfew_tagged(gid => %L)', gid), 'Only runners%');
      when 125 then perform pg_temp.fixture('curfew_outside_runner', pg_temp.sees(gid, pg_temp.r(1)));
      when 175 then
        perform pg_temp.ok('curfew: 50 seconds outside isn''t given away yet', not exists(
          select 1 from jsonb_array_elements(pg_temp.sees(gid, pg_temp.h(1))->'people') p where p->>'group' = 'runner'));
      when 195 then
        seen := pg_temp.sees(gid, pg_temp.h(1));
        perform pg_temp.ok('curfew: hunters see the runner who stayed outside, live',
          (select count(*) = 1 and bool_and(p->>'user_id' = pg_temp.u(pg_temp.r(1))::text and p->>'outside' = 'true')
             from jsonb_array_elements(seen->'people') p where p->>'group' = 'runner'));
      when 210 then perform pg_temp.ok('curfew: back inside, off the hunters'' map', not exists(
          select 1 from jsonb_array_elements(pg_temp.sees(gid, pg_temp.h(1))->'people') p where p->>'user_id' = pg_temp.u(pg_temp.r(1))::text));
      when 235 then
        perform pg_temp.fixture('curfew_quiet_hunter', pg_temp.sees(gid, pg_temp.h(1)));
        perform pg_temp.ok('curfew: a quiet phone''s last spot shows, marked old',
          (select bool_or(p->>'user_id' = pg_temp.u(pg_temp.r(2))::text and p->>'stale' = 'true')
             from jsonb_array_elements(pg_temp.sees(gid, pg_temp.h(1))->'people') p));
      when 245 then
        perform pg_temp.fixture('curfew_lantern_runner', pg_temp.sees(gid, pg_temp.r(5)));
        perform pg_temp.fixture('curfew_hint_hunter', pg_temp.sees(gid, pg_temp.h(1)));
        perform pg_temp.fixture('curfew_organizer', pg_temp.sees(gid, 1));
        perform pg_temp.ok('curfew: the organizer sees all 14', jsonb_array_length(pg_temp.sees(gid, 1)->'people') = 14);
        perform pg_temp.ok('curfew: hunters have a hint, runners don''t',
          pg_temp.sees(gid, pg_temp.h(1))->'hint' <> 'null' and pg_temp.sees(gid, pg_temp.r(5))->'hint' = 'null');
      when 250 then perform pg_temp.fixture('curfew_at_lantern_runner', pg_temp.sees(gid, pg_temp.r(3)));
      when 260 then
        seen := pg_temp.sees(gid, pg_temp.r(3));
        perform pg_temp.fixture('curfew_unseen_runner', seen);
        perform pg_temp.ok('curfew: the two by the lantern are unseen and it goes out',
          (seen->'me'->>'unseen_until_s')::int > 260 and seen->'lantern' = 'null'
          and (select count(*) = 2 from public.curfew_players cp where cp.game_id = gid and cp.unseen_until_s is not null));
      when 300 then
        perform pg_temp.app(pg_temp.r(6), format('select public.curfew_tagged(gid => %L, by_user => %L)', gid, pg_temp.u(pg_temp.h(1))));
        perform pg_temp.fixture('curfew_just_tagged', pg_temp.sees(gid, pg_temp.r(6)));
        perform pg_temp.ok('curfew: a tag switches sides at once', (select s->'me'->>'role' = 'hunter' and s->'me'->>'started_as' = 'runner'
          and s->'counts' = '{"runners":11,"hunters":3}' from (select pg_temp.sees(gid, pg_temp.r(6)) s) x));
      when 400 then
        perform pg_temp.app(pg_temp.r(7), format('select public.curfew_tagged(gid => %L, by_user => %L)', gid, pg_temp.u(pg_temp.r(6))));
        perform pg_temp.refused('curfew: only the organizer undoes a tag', pg_temp.r(7),
          format('select public.curfew_undo_tag(gid => %L, uid => %L)', gid, pg_temp.u(pg_temp.r(7))), 'Only this game''s organizer%');
        perform pg_temp.app(1, format('select public.curfew_undo_tag(gid => %L, uid => %L)', gid, pg_temp.u(pg_temp.r(7))));
        perform pg_temp.ok('curfew: an undone tag gives the runner back', pg_temp.sees(gid, 1)->'counts' = '{"runners":11,"hunters":3}');
      when 500 then
        seen := pg_temp.pause(gid, pg_temp.h(1));
        perform pg_temp.fixture('curfew_paused', seen);
        perform pg_temp.ok('curfew: paused shows nobody''s place', seen->>'phase' = 'paused' and not seen ?| array['people','hint','lantern','me']);
        perform pg_temp.ok('curfew: a pause doesn''t use up play', (pg_temp.sees(gid, 1)->>'elapsed_s')::numeric between 499 and 501);
      when 600 then
        -- Runner 6 was caught at 300 and now catches one. Runner 8 never saw who it was.
        perform pg_temp.app(pg_temp.r(7), format('select public.curfew_tagged(gid => %L, by_user => %L)', gid, pg_temp.u(pg_temp.r(6))));
        perform pg_temp.app(pg_temp.r(8), format('select public.curfew_tagged(gid => %L)', gid));
      when 900 then
        for i in 9..12 loop
          perform pg_temp.app(pg_temp.r(i), format('select public.curfew_tagged(gid => %L, by_user => %L)', gid, pg_temp.u(pg_temp.h(1 + i % 2))));
        end loop;
      when 1100 then
        perform pg_temp.fixture('curfew_late_runner', pg_temp.sees(gid, pg_temp.r(1)));
        perform pg_temp.ok('curfew: near the end there''s no more lantern to wait for', pg_temp.sees(gid, pg_temp.r(1))->'next_lantern_s' = 'null');
      else null;
    end case;
    el := el + 5;
  end loop;
end $$;
select pg_temp.clock(pg_temp.id('c'), 1201);
select pg_temp.eq('curfew: ends when time runs out', (select status || ' · ' || end_reason from public.games where id = pg_temp.id('c')), 'FINISHED · 5 runners made it');
select pg_temp.eq('curfew: nobody ever got what they shouldn''t', (select coalesce(string_agg(distinct what, '; '), 'nothing') from leaks), 'nothing');
select pg_temp.row_fixture('game_curfew_finished', pg_temp.id('c'));
select pg_temp.fixture('curfew_over', pg_temp.sees(pg_temp.id('c'), pg_temp.r(1))),
       pg_temp.fixture('curfew_results_survivor', pg_temp.result(pg_temp.id('c'), pg_temp.r(1))),
       pg_temp.fixture('curfew_results_caught', pg_temp.result(pg_temp.id('c'), pg_temp.r(6))),
       pg_temp.fixture('curfew_results_hunter', pg_temp.result(pg_temp.id('c'), pg_temp.h(1))),
       pg_temp.fixture('curfew_results_organizer', pg_temp.result(pg_temp.id('c'), 1));
select pg_temp.ok('curfew results: five share 1st, then by how long they lasted',
  (select (select array_agg((x->>'place')::int order by o) from jsonb_array_elements(r->'runners') with ordinality t(x, o)) = '{1,1,1,1,1,6,6,6,6,10,10,12}'
      and jsonb_array_length(r->'survivors') = 5 and r->'runners'->11->>'lasted_s' = '300' and r->'runners'->0->>'lasted_s' = '1200'
     from (select pg_temp.result(pg_temp.id('c'), 1) r) x));
select pg_temp.ok('curfew results: tags add up, and the undone one doesn''t count',
  (select (select sum((x->>'tags')::int) from jsonb_array_elements(r->'hunters') x) = 6 and r->'most_tags'->>'tags' = '3'
     from (select pg_temp.result(pg_temp.id('c'), 1) r) x));
select pg_temp.eq('curfew pushes: each kind once',
  (select string_agg(kind || ' ' || n, ', ' order by kind) from (select kind, count(*) n from public.push_outbox
     where game_id = pg_temp.id('c') and kind in ('game_over','light_warning','lobby') group by kind) x), 'game_over 1, light_warning 1, lobby 1');

-- ============================== Hot Zone ==============================
insert into ids values ('z', pg_temp.app(1, $q$select public.create_game(p_title => 'Friday Night Hot Zone', p_kind => 'instant', p_starts_at => null,
  p_location => 'Downtown Provo', p_mode => 'hot_zone', p_config => '{"headStart":false,"durationMin":20,"zones":5,"zoneRadiusM":20,"takeS":20,
  "multiplier":3,"minPlayers":4,"capacity":50,"accuracyMax":20}')$q$)::uuid);
select pg_temp.app(1, format('select public.set_start_point(gid => %L, lat => 40.2338, lng => -111.6585, radius_m => 230)', pg_temp.id('z')));
select pg_temp.join_all(pg_temp.id('z'), 17);
select pg_temp.app(1, format('select public.open_lobby(gid => %L)', pg_temp.id('z')));
select pg_temp.refused('hot zone: can''t start without zones', 1, format('select public.start_game(gid => %L)', pg_temp.id('z')), 'Place 3 to 7 zones first');
select pg_temp.app(1, format('select public.set_zones(gid => %L, p_zones => %L)', pg_temp.id('z'),
  (select jsonb_agg(jsonb_build_object('name', name, 'lat', o.o_lat, 'lng', o.o_lng) order by i)
     from (values (1, 'Bridge', 0, 0), (2, 'Oak', 150, 0), (3, 'Slide', 150, 1.57), (4, 'Pond', 150, 3.14), (5, 'Field', 150, 4.71)) v(i, name, d, a)
    cross join lateral public.curfew_offset(40.2338, -111.6585, d, a) o)));
select pg_temp.ok('hot zone: joining makes even teams',
  (select count(*) filter (where role = 'blue') = 8 and count(*) filter (where role = 'gold') = 8 from public.game_roles where game_id = pg_temp.id('z')));
select pg_temp.app(1, format('select public.shuffle_teams(gid => %L)', pg_temp.id('z')));
-- The organizer makes even numbers Blue and odd ones Gold.
select pg_temp.app(1, format('select public.set_player_role(gid => %L, uid => %L, p_role => %L)', pg_temp.id('z'), pg_temp.u(i), case i % 2 when 0 then 'blue' else 'gold' end))
  from generate_series(2, 17) i;
select pg_temp.fixture('hot_zone_game_zones', pg_temp.app(2, format('select public.game_zones(gid => %L)', pg_temp.id('z')))::jsonb);
select pg_temp.row_fixture('game_hot_zone_lobby', pg_temp.id('z'));
select pg_temp.app(1, format('select public.start_game(gid => %L)', pg_temp.id('z')));

-- Blue: four each in Bridge and Oak. Gold: eight in Slide, until six of them go to Bridge at 1000.
create function pg_temp.zone_step(gid uuid, el int) returns void language plpgsql as $$
declare n int; z public.hot_zone_zones;
begin
  for n in 2..17 loop
    select * into z from public.hot_zone_zones hz where hz.game_id = gid
       and hz.id = case when n % 2 = 1 then case when el >= 1000 and n > 5 then 1 else 3 end when n <= 8 then 1 else 2 end;
    perform pg_temp.at(gid, n, z.lat + (n - 9) * 0.000005, z.lng);
  end loop;
end $$;
truncate leaks;
create function pg_temp.zone_look(gid uuid, el int) returns void language sql as $$
  insert into leaks
  select el, n, 'an opponent''s place' from generate_series(2, 17) n
   cross join lateral jsonb_array_elements(pg_temp.sees(gid, n)->'people') p
   where pg_temp.n((p->>'user_id')::uuid) % 2 <> n % 2 $$;
create function pg_temp.vote(gid uuid, n int, z int) returns void language sql as $$
  select pg_temp.app(n, format('select public.hot_zone_vote(gid => %L, zone_id => %s)', gid, z)) $$;
create function pg_temp.score(gid uuid) returns text language sql as $$ select blue || '-' || gold from public.hot_zone_games where game_id = gid $$;

select pg_temp.zone_step(pg_temp.id('z'), -5);
select pg_temp.fixture('hot_zone_countdown', pg_temp.sees(pg_temp.id('z'), 2));
do $$
declare
  gid uuid := pg_temp.id('z');
  el int := 0;
  seen jsonb;
begin
  while el <= 1195 loop
    perform pg_temp.zone_step(gid, el);
    perform pg_temp.clock(gid, el);
    if el % 60 = 0 then perform pg_temp.zone_look(gid, el); end if;
    case el
      when 10 then
        seen := pg_temp.sees(gid, 2);
        perform pg_temp.fixture('hot_zone_taking', seen);
        perform pg_temp.ok('hot zone: halfway to taking the zone you''re in',
          seen->'zones'->0->>'taking' = 'blue' and seen->'zones'->0->>'taking_s' in ('10', '10.0') and seen->'me'->>'zone_id' = '1' and seen->'zones'->0->>'blue' = '4');
        perform pg_temp.ok('hot zone: no head counts for the zones you aren''t in', seen->'zones'->1->'blue' = 'null' and seen->'zones'->2->'gold' = 'null');
      when 600 then
        -- Two zones against one since 0:20.
        perform pg_temp.eq('hot zone: score at half time', pg_temp.score(gid), '232-116');
      when 605 then
        perform pg_temp.refused('hot zone: the team ahead doesn''t vote', 2, format('select public.hot_zone_vote(gid => %L, zone_id => 1)', gid), 'Only Gold votes this time');
        perform pg_temp.vote(gid, 3, 1); perform pg_temp.vote(gid, 5, 1); perform pg_temp.vote(gid, 7, 3); perform pg_temp.vote(gid, 9, 3);
        perform pg_temp.vote(gid, 5, 3);
        perform pg_temp.fixture('hot_zone_voting', pg_temp.sees(gid, 5));
        perform pg_temp.fixture('hot_zone_waiting_for_vote', pg_temp.sees(gid, 2));
        perform pg_temp.fixture('hot_zone_organizer_vote', pg_temp.sees(gid, 1));
        perform pg_temp.ok('hot zone: votes and changed votes count, and the other team isn''t shown them',
          (pg_temp.sees(gid, 5)->'vote') @> '{"round":1,"team":"gold","my_vote":3,"tally":[{"zone_id":3,"votes":3},{"zone_id":1,"votes":1}]}'
          and not (pg_temp.sees(gid, 2)->'vote') ?| array['tally','my_vote']);
      when 700 then
        perform pg_temp.fixture('hot_zone_hot', pg_temp.sees(gid, 2));
        seen := pg_temp.pause(gid, 2);
        perform pg_temp.fixture('hot_zone_paused', seen);
        perform pg_temp.ok('hot zone: paused shows nobody''s place', seen->>'phase' = 'paused' and not seen ?| array['people','zones','score','me']);
      when 845 then perform pg_temp.vote(gid, 3, 3);
      when 1010 then
        perform pg_temp.fixture('hot_zone_losing', pg_temp.sees(gid, 2));
        perform pg_temp.fixture('hot_zone_organizer', pg_temp.sees(gid, 1));
        perform pg_temp.ok('hot zone: Gold is taking Bridge while both teams are in it',
          (pg_temp.sees(gid, 2)->'zones'->0) @> '{"owner":"blue","taking":"gold","contested":true,"blue":4,"gold":6}');
      when 1025 then
        perform pg_temp.vote(gid, 3, 1);
        perform pg_temp.fixture('hot_zone_both', pg_temp.sees(gid, 3));
        perform pg_temp.ok('hot zone: one zone can be hot while the next is being picked',
          (select s->'hot'->>'zone_id' = '3' and s->'vote'->>'round' = '3' from (select pg_temp.sees(gid, 3) s) x));
      else null;
    end case;
    el := el + 5;
  end loop;
end $$;
select pg_temp.clock(pg_temp.id('z'), 1201);
-- Worked out by hand: 232-116 at 600, 240-120 at 620, Slide hot to 800, 312-228; 328-236 at 840,
-- 336-240 at 860, Slide hot again, 400-336 at 1020 when Gold takes Bridge, 404-352 at 1040,
-- then Bridge is hot for Gold until the end.
select pg_temp.eq('hot zone: Gold comes from behind', (select status || ' · ' || end_reason from public.games where id = pg_temp.id('z')), 'FINISHED · Gold wins 480 to 436');
select pg_temp.eq('hot zone: nobody ever got an opponent''s place', (select count(*) from leaks)::text, '0');
select pg_temp.fixture('hot_zone_over', pg_temp.sees(pg_temp.id('z'), 2)),
       pg_temp.fixture('hot_zone_results_player', pg_temp.result(pg_temp.id('z'), 7)),
       pg_temp.fixture('hot_zone_results_organizer', pg_temp.result(pg_temp.id('z'), 1));
select pg_temp.ok('hot zone results: score, winner and three calls',
  (select r @> '{"winner":"gold","score":{"blue":436,"gold":480}}' and jsonb_array_length(r->'players') = 16
      and (select array_agg(x->>'zone' order by o) from jsonb_array_elements(r->'hot_zones') with ordinality t(x, o)) = '{Slide,Slide,Bridge}'
     from (select pg_temp.result(pg_temp.id('z'), 1) r) x));
select pg_temp.ok('hot zone results: the six who took both zones share 1st',
  (select count(*) = 6 from jsonb_array_elements(pg_temp.result(pg_temp.id('z'), 1)->'players') p where p->>'place' = '1' and p->>'zones_taken' = '2' and p->>'team' = 'gold'));
select pg_temp.eq('hot zone pushes: three votes, three hot zones, one ending',
  (select string_agg(kind || ' ' || n, ', ' order by kind) from (select kind, count(*) n from public.push_outbox
     where game_id = pg_temp.id('z') and kind in ('game_over','zone_vote','moment') group by kind) x), 'game_over 1, moment 3, zone_vote 3');

-- Stopped early: the seconds since the last tick still count.
insert into ids values ('s', pg_temp.app(1, $q$select public.create_game(p_title => 'Short one', p_kind => 'instant', p_location => '', p_mode => 'hot_zone')$q$)::uuid);
select pg_temp.app(1, format('select public.set_start_point(gid => %L, lat => 40.2338, lng => -111.6585, radius_m => 230)', pg_temp.id('s')));
select pg_temp.app(1, format('select public.set_zones(gid => %L, p_zones => %L)', pg_temp.id('s'), pg_temp.app(1, format('select public.game_zones(gid => %L)', pg_temp.id('z')))));
select pg_temp.join_all(pg_temp.id('s'), 17);
select pg_temp.app(1, format('select public.open_lobby(gid => %L)', pg_temp.id('s')));
select pg_temp.app(1, format('select public.set_player_role(gid => %L, uid => %L, p_role => %L)', pg_temp.id('s'), pg_temp.u(i), case i % 2 when 0 then 'blue' else 'gold' end))
  from generate_series(2, 17) i;
select pg_temp.app(1, format('select public.start_game(gid => %L)', pg_temp.id('s')));
select pg_temp.zone_step(pg_temp.id('s'), 0), pg_temp.clock(pg_temp.id('s'), 0), pg_temp.clock(pg_temp.id('s'), 30);
update public.games set seek_starts_at = seek_starts_at - interval '20 seconds', ends_at = ends_at - interval '20 seconds' where id = pg_temp.id('s');
select pg_temp.app(1, format('select public.terminate_game(gid => %L, reason => ''Rain'')', pg_temp.id('s')));
select pg_temp.eq('stopped early: points up to the last second count',
  (select r->>'end_reason' || ' ' || (r->'score'->>'blue') || '-' || (r->'score'->>'gold') from (select pg_temp.result(pg_temp.id('s'), 2) r) x), 'Rain 12-6');

-- ============================== the app's calls ==============================
-- Every function the app calls, with the argument names it sends. The first list is what the
-- Sardines-only app on people's phones (build 7) sends, so it must go on working.
create temp table calls(app text, fn text, args text[]) on commit drop;
insert into calls select 'build 7', * from (values
  ('am_admin', '{}'::text[]), ('broadcast_counts', '{gid}'), ('broadcast_counts', '{}'), ('broadcast_status', '{bid}'), ('can_report_organizer', '{gid}'),
  ('cancel_incident', '{iid}'), ('confirm_find', '{fid,is_here}'), ('delete_account', '{}'), ('delete_game', '{gid}'),
  ('create_game', '{p_title,p_kind,p_starts_at,p_location,p_config}'), ('create_game', '{p_title,p_kind,p_location,p_config}'),
  ('game_results', '{gid}'), ('game_reveal', '{gid}'), ('join_game', '{code}'), ('leave_game', '{gid}'), ('my_clue', '{gid}'), ('my_incident', '{gid}'),
  ('my_notification_prefs', '{}'), ('my_ping', '{gid}'), ('open_lobby', '{gid}'), ('organizer_incidents', '{}'), ('organizer_reports_open', '{}'),
  ('pause_game', '{gid,reason,is_emergency}'), ('register_device', '{device_token,device_env}'), ('remove_player', '{gid,uid,reason}'),
  ('report_incident', '{gid,p_kind,p_note,p_lat,p_lng,p_accuracy_m,p_recorded_at}'), ('report_incident', '{gid,p_kind}'), ('report_organizer', '{gid,p_note}'),
  ('report_location', '{gid,lat,lng,accuracy_m,recorded_at,on_demand}'), ('request_find', '{gid,lat,lng,accuracy_m,recorded_at}'),
  ('resume_game', '{gid}'), ('review_find', '{fid,approve,reason}'), ('send_broadcast', '{title,body,audience,gid}'), ('send_broadcast', '{title,body,audience}'),
  ('set_notification_pref', '{k,enabled}'), ('set_player_role', '{gid,uid,p_role}'), ('set_ready', '{gid,is_ready,lat,lng,accuracy_m}'), ('set_ready', '{gid,is_ready}'),
  ('set_rules_seen', '{gid,state}'), ('set_start_point', '{gid,lat,lng,radius_m}'), ('set_volunteer', '{gid,is_volunteer}'), ('start_game', '{gid}'),
  ('terminate_game', '{gid,reason}'), ('tick_game', '{gid}'), ('unregister_device', '{device_token}'), ('update_game_config', '{gid,p_config}'), ('visible_positions', '{gid}')) v(fn, args);
insert into calls select 'this app', * from (values
  ('create_game', '{p_title,p_kind,p_starts_at,p_location,p_config,p_mode}'::text[]), ('create_game', '{p_title,p_kind,p_location,p_config,p_mode}'),
  ('join_game', '{code,app_modes}'), ('set_game_mode', '{gid,p_mode,p_config}'), ('mode_state', '{gid}'), ('mode_results', '{gid}'),
  ('curfew_tagged', '{gid,by_user}'), ('curfew_tagged', '{gid}'), ('curfew_undo_tag', '{gid,uid}'),
  ('game_zones', '{gid}'), ('set_zones', '{gid,p_zones}'), ('shuffle_teams', '{gid}'), ('hot_zone_vote', '{gid,zone_id}')) v(fn, args);
-- Exactly one match, or the API can't tell which function is meant.
select pg_temp.eq('app calls: ' || c.app || ' ' || c.fn || ' (' || array_to_string(c.args, ', ') || ')',
  (select count(*) filter (where has_function_privilege('authenticated', p.oid, 'execute')) || ' of ' || count(*) from pg_proc p
    where p.pronamespace = 'public'::regnamespace and p.proname = c.fn
      and c.args <@ coalesce(p.proargnames[1:p.pronargs], '{}')
      and p.pronargs - p.pronargdefaults <= cardinality(c.args)
      and coalesce(p.proargnames[1:p.pronargs - p.pronargdefaults], '{}') <@ c.args), '1 of 1') from calls c;

do $$ begin
  raise exception 'TEST RESULTS %', (select json_agg(json_build_object('check', check_name, 'result', result) order by at) from out);
end $$;
rollback;
