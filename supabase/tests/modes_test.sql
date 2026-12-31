-- The shared server side of the new game modes, in a rolled-back transaction (nothing is sent).
-- The hooks are swapped for recorders here, so this keeps passing whatever the modes' own
-- migrations put in them. Moving version 1 games over is tested by `run.mjs upgrade`.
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

-- Recorders in place of the real hooks.
create table public.test_ticks(n int generated always as identity, el double precision);
create or replace function public.curfew_start(gid uuid, n int) returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.game_roles r set role = 'runner' from public.game_players p
   where r.game_id = gid and p.game_id = gid and p.user_id = r.user_id and p.status = 'joined';
  update public.game_roles set role = 'hunter' where game_id = gid and user_id = '00000000-0000-0000-0000-000000000002';
end $$;
create or replace function public.curfew_tick(gid uuid, el double precision) returns void language sql security definer set search_path = '' as $$
  insert into public.test_ticks(el) values (el) $$;
create or replace function public.curfew_end_reason(gid uuid) returns text language sql stable security definer set search_path = '' as $$ select '3 runners made it'::text $$;
create or replace function public.curfew_state(gid uuid, uid uuid, playing boolean) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('who', uid, 'playing', playing, 'people', '[]'::jsonb, 'phase', 'the hook must not win') $$;
create or replace function public.curfew_results(gid uuid, uid uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('who', uid) $$;
create or replace function public.hot_zone_start(gid uuid, n int) returns void language plpgsql security definer set search_path = '' as $$ begin return; end $$;
create or replace function public.hot_zone_tick(gid uuid, el double precision) returns void language plpgsql security definer set search_path = '' as $$
begin raise exception 'broken on purpose'; end $$;

-- ---------- builds already on phones ----------
set local role authenticated;
select pg_temp.as_user(1);
insert into ids values ('old', public.create_game(p_title => 'Old App Night', p_kind => 'scheduled',
  p_starts_at => now() + interval '20 minutes', p_location => 'Provo', p_config => '{"minPlayers":3,"madeUp":1}'));
select pg_temp.ok('old app: a game made without a mode is Sardines',
  (select mode = 'sardines' from public.games where id = pg_temp.id('old')));
reset role;
select pg_temp.ok('old app: Sardines settings are the same as ever, and kept as sent',
  (select config = public.default_config() || '{"minPlayers":3,"madeUp":1}' from public.games where id = pg_temp.id('old')));
set local role authenticated;
select pg_temp.as_user(2);
select public.join_game(code => (select lower(join_code) from public.games where id = pg_temp.id('old')));
select pg_temp.ok('old app: joining Sardines with only a code works',
  exists(select 1 from public.game_roles where game_id = pg_temp.id('old') and role = 'pending'));
select pg_temp.ok('Sardines has no mode state', public.mode_state(pg_temp.id('old')) is null);
select pg_temp.as_user(1);
select pg_temp.fails('Sardines refuses Curfew roles',
  format('select public.set_player_role(%L, %L, ''hunter'')', pg_temp.id('old'), pg_temp.u(2)), 'That role isn''t part%');
select public.set_player_role(pg_temp.id('old'), pg_temp.u(2), 'hider');
select pg_temp.ok('Sardines still takes a hider pick', (select role = 'hider' from public.game_roles where game_id = pg_temp.id('old')));

-- ---------- creating a new-mode game ----------
insert into ids values ('c', public.create_game('Curfew Night', 'scheduled', now() + interval '20 minutes', 'Provo',
  '{"rules":2,"hunters":99,"hintEveryMin":0,"durationMin":"long","method":"manual","onTag":"swim","minPlayers":3,"reveal":"proximity"}', 'curfew'));
select pg_temp.ok('Curfew settings: in range, right type, no Sardines keys',
  (select mode = 'curfew' and config = '{"rules":2,"hunters":8,"method":"manual","headStart":true,"headStartMin":2,"durationMin":20,"onTag":"join",
     "lightShrinks":true,"lightEndPct":59,"hints":false,"hintEveryMin":1,"lanterns":false,"lanternSpots":2,"minPlayers":3,"capacity":50,"accuracyMax":20}'::jsonb from public.games where id = pg_temp.id('c')));
select public.update_game_config(pg_temp.id('c'), '{"hunters":1,"hiders":4}');
select pg_temp.ok('changing Curfew settings keeps the rest',
  (select (config->>'hunters')::int = 1 and config->>'method' = 'manual' and not config ? 'hiders' from public.games where id = pg_temp.id('c')));
select pg_temp.fails('an unknown game is refused', 'select public.create_game(''Nope'', ''instant'', null, '''', ''{}'', ''chess'')', '%doesn''t have that game');

select public.update_game_config(pg_temp.id('c'), '{"rules":1,"onTag":"jail","lanterns":true}');
select pg_temp.ok('lanterns turn hints on, jail is kept and the rules stay at version 2',
  (select config @> '{"rules":2,"onTag":"jail","lanterns":true,"hints":true,"hunters":1}' from public.games where id = pg_temp.id('c')));
select public.update_game_config(pg_temp.id('c'), '{"hints":false}');
select pg_temp.ok('hints can''t be off while lanterns are on',
  (select config @> '{"lanterns":true,"hints":true}' from public.games where id = pg_temp.id('c')));
select public.update_game_config(pg_temp.id('c'), '{"hints":false,"lanterns":false,"lightShrinks":false}');
select pg_temp.ok('hints, lanterns and the shrinking light can all be off',
  (select config @> '{"lanterns":false,"hints":false,"lightShrinks":false}' from public.games where id = pg_temp.id('c')));

-- Build 8 sends no "rules". It can't show these games, so it can't set one up either.
select pg_temp.fails('build 8 can''t create ' || m, format('select public.create_game(p_title => ''Old Night'', p_kind => ''instant'', p_config => %L, p_mode => %L)', cfg, m),
    'Update Game Nite to set up this one')
  from (values ('curfew', '{"hunters":2,"method":"random"}'), ('hot_zone', '{"zones":5,"multiplier":3}'), ('curfew', '{"rules":1}'), ('hot_zone', '{"rules":"2"}'), ('curfew', null)) v(m, cfg);
select pg_temp.fails('build 8 can''t create one without settings', 'select public.create_game(p_title => ''Old Night'', p_kind => ''instant'', p_mode => ''hot_zone'')', 'Update Game Nite to set up this one');
select pg_temp.fails('build 8 can''t switch to Hot Zone', format('select public.set_game_mode(%L, ''hot_zone'', ''{"zones":5}'')', pg_temp.id('c')), 'Update Game Nite to set up this one');
select pg_temp.fails('build 8 can''t switch to Curfew', format('select public.set_game_mode(%L, ''curfew'')', pg_temp.id('c')), 'Update Game Nite to set up this one');

select public.set_game_mode(pg_temp.id('c'), 'hot_zone', '{"rules":2,"zones":3,"zonesLive":9,"zoneOpenMin":1,"multiplier":3}');
reset role;
select pg_temp.ok('switching games starts from the new defaults',
  (select mode = 'hot_zone' and config = public.mode_default_config('hot_zone') || '{"zones":5,"zonesLive":3,"zoneOpenMin":2}' from public.games where id = pg_temp.id('c')));
set local role authenticated;
select pg_temp.as_user(9);
select pg_temp.fails('another organizer can''t switch it', format('select public.set_game_mode(%L, ''curfew'')', pg_temp.id('c')), 'Only this game''s organizer%');
select pg_temp.as_user(1);
select public.set_game_mode(pg_temp.id('c'), 'curfew', '{"rules":2,"minPlayers":3}');

select public.create_game('Default Night', 'instant', null, '', '{"rules":2}', 'hot_zone');
select pg_temp.ok('Hot Zone defaults', exists(select 1 from public.games where title = 'Default Night' and config = '{"rules":2,"headStart":false,"headStartMin":3,"durationMin":20,"zones":6,"zonesLive":2,
     "zoneOpenMin":4,"zoneRadiusM":20,"takeS":10,"minPlayers":4,"capacity":50,"accuracyMax":20}'::jsonb));
-- Old apps switch back to Sardines without sending "rules".
insert into ids values ('sw', public.create_game('Switch Night', 'instant', null, '', '{"rules":2}', 'curfew'));
select public.set_game_mode(pg_temp.id('sw'), 'sardines', '{"minPlayers":3}');
reset role;
select pg_temp.ok('switching to Sardines needs no version and leaves plain Sardines settings',
  (select mode = 'sardines' and config = public.default_config() || '{"minPlayers":3}' from public.games where id = pg_temp.id('sw')));
set local role authenticated;

-- A Hot Zone head start: the minutes are kept and the clock waits for them.
insert into ids values ('hs', public.create_game('Head Start', 'instant', null, 'Provo', '{"rules":2,"headStart":true,"headStartMin":4,"minPlayers":2,"zones":5}', 'hot_zone'));
select pg_temp.ok('Hot Zone keeps the head start minutes',
  (select config @> '{"headStart":true,"headStartMin":4}' from public.games where id = pg_temp.id('hs')));
select public.update_game_config(pg_temp.id('hs'), '{"headStartMin":3}');
do $$ declare i int; begin
  for i in 2..3 loop
    perform pg_temp.as_user(i);
    perform public.join_game((select join_code from public.games where id = pg_temp.id('hs')), array['hot_zone2']);
  end loop;
end $$;
select pg_temp.as_user(1);
select public.set_start_point(pg_temp.id('hs'), 40.2338, -111.6585, 230);
select public.set_zones(pg_temp.id('hs'), '[{"name":"A","lat":40.2338,"lng":-111.6585},{"name":"B","lat":40.2347,"lng":-111.6585},{"name":"C","lat":40.2329,"lng":-111.6585},
  {"name":"D","lat":40.2338,"lng":-111.6573},{"name":"E","lat":40.2338,"lng":-111.6597}]');
select public.open_lobby(pg_temp.id('hs'));
select public.start_game(pg_temp.id('hs'));
select pg_temp.ok('Hot Zone play waits for the head start',
  (select seek_starts_at - started_at = interval '3 minutes 10 seconds' and ends_at - seek_starts_at = interval '20 minutes'
     from public.games where id = pg_temp.id('hs')));

-- ---------- joining ----------
select pg_temp.as_user(2);
select pg_temp.fails('an old app can''t join Curfew',
  format('select public.join_game(%L)', (select join_code from public.games where id = pg_temp.id('c'))), 'Update Game Nite to play this one');
select pg_temp.fails('build 8 can''t join Curfew',
  format('select public.join_game(%L, array[''sardines'',''curfew'',''hot_zone''])', (select join_code from public.games where id = pg_temp.id('c'))), 'Update Game Nite to play this one');
select pg_temp.fails('an app that only knows Hot Zone can''t join Curfew',
  format('select public.join_game(%L, array[''sardines'',''hot_zone2''])', (select join_code from public.games where id = pg_temp.id('c'))), 'Update Game Nite to play this one');
do $$ declare i int; begin
  for i in 2..5 loop
    perform pg_temp.as_user(i);
    perform public.join_game((select join_code from public.games where id = pg_temp.id('c')), array['sardines','curfew','hot_zone','curfew2','hot_zone2']);
  end loop;
end $$;
select pg_temp.as_user(1);
select pg_temp.fails('nobody can be put in jail by hand',
  format('select public.set_player_role(%L, %L, ''jailed'')', pg_temp.id('c'), pg_temp.u(5)), 'That role isn''t part%');
select pg_temp.as_user(5);
select pg_temp.ok('Curfew: joining leaves you without a role', (select role = 'pending' from public.game_roles where game_id = pg_temp.id('c')));
select pg_temp.ok('no state before the game starts', public.mode_state(pg_temp.id('c')) is null and public.mode_results(pg_temp.id('c')) is null);
select pg_temp.as_user(1);
select pg_temp.fails('can''t switch once someone joined', format('select public.set_game_mode(%L, ''sardines'')', pg_temp.id('c')), 'People have already joined%');

insert into ids values ('h', public.create_game('Zone Night', 'instant', null, 'Provo', '{"rules":2,"minPlayers":2}', 'hot_zone'));
select pg_temp.as_user(2);
select pg_temp.fails('build 8 can''t join Hot Zone',
  format('select public.join_game(%L, array[''sardines'',''curfew'',''hot_zone''])', (select join_code from public.games where id = pg_temp.id('h'))), 'Update Game Nite to play this one');
select pg_temp.as_user(3);
select public.join_game((select join_code from public.games where id = pg_temp.id('old')), array['sardines','curfew','hot_zone']);
select pg_temp.ok('build 8 still joins Sardines', exists(select 1 from public.game_roles where game_id = pg_temp.id('old') and role = 'pending'));
select public.leave_game(pg_temp.id('old'));
do $$ declare i int; begin
  for i in 2..7 loop
    perform pg_temp.as_user(i);
    perform public.join_game((select join_code from public.games where id = pg_temp.id('h')), array['hot_zone2']);
  end loop;
end $$;
reset role;
select pg_temp.ok('Hot Zone: six people join into three and three',
  (select count(*) filter (where role = 'blue') = 3 and count(*) filter (where role = 'gold') = 3 from public.game_roles where game_id = pg_temp.id('h')));
insert into ids select 'blue', user_id from public.game_roles where game_id = pg_temp.id('h') and role = 'blue' order by user_id limit 1;
insert into ids select 'gold', user_id from public.game_roles where game_id = pg_temp.id('h') and role = 'gold' order by user_id limit 1;
update public.game_players set status = 'left' where game_id = pg_temp.id('h') and user_id = pg_temp.id('gold');
set local role authenticated;
select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', pg_temp.id('blue')), true);
select public.join_game((select join_code from public.games where id = pg_temp.id('h')), array['hot_zone2']);
select pg_temp.ok('Hot Zone: tapping Join again keeps your team', (select role = 'blue' from public.game_roles where game_id = pg_temp.id('h')));
select public.leave_game(pg_temp.id('h'));
reset role;
update public.game_players set status = 'left' where game_id = pg_temp.id('h') and user_id in
  (select user_id from public.game_roles where game_id = pg_temp.id('h') and role = 'gold');
set local role authenticated;
select public.join_game((select join_code from public.games where id = pg_temp.id('h')), array['hot_zone2']);
select pg_temp.ok('Hot Zone: coming back puts you on the smaller team', (select role = 'gold' from public.game_roles where game_id = pg_temp.id('h')));
select pg_temp.as_user(1);
select public.set_player_role(pg_temp.id('h'), pg_temp.id('blue'), 'blue');
select pg_temp.fails('Hot Zone refuses Sardines roles',
  format('select public.set_player_role(%L, %L, ''hider'')', pg_temp.id('h'), pg_temp.id('blue')), 'That role isn''t part%');

-- ---------- lobby, start, countdown ----------
reset role;
select public.game_push_tick();
select pg_temp.ok('reminder names the game', (select body = 'Curfew Night starts soon. It''s a game of Curfew. Charge your phone.' from public.push_outbox
  where kind = 'reminder' and game_id = pg_temp.id('c')));
select pg_temp.ok('Sardines reminder wording is unchanged', (select body = 'Old App Night starts soon. Charge your phone.' from public.push_outbox
  where kind = 'reminder' and game_id = pg_temp.id('old')));
set local role authenticated;
select pg_temp.as_user(1);
select public.open_lobby(pg_temp.id('c'));
select pg_temp.fails('start needs a start point', format('select public.start_game(%L)', pg_temp.id('c')), 'Set the start point first');
select public.set_start_point(pg_temp.id('c'), 40.2338, -111.6585, 220);
select public.start_game(pg_temp.id('c'));
reset role;
select pg_temp.ok('lobby push: worded for the mode', (select title = '📍 The lobby is open' and cardinality(user_ids) = 4 from pg_temp.last('lobby')));
select pg_temp.ok('start: 10 s countdown, 2 min head start, 20 min of play',
  (select status = 'PREPARING' and seek_starts_at = now() + interval '130 seconds' and ends_at = seek_starts_at + interval '20 minutes'
     and public.mode_elapsed(g) = -130 from public.games g where id = pg_temp.id('c')));
set local role authenticated;
select pg_temp.as_user(3);
select pg_temp.ok('state: countdown', (select s->>'phase' = 'countdown' and (s->>'elapsed_s')::numeric = -130 and (s->>'duration_s')::int = 1200
  and s->>'mode' = 'curfew' and (s->>'organizer_view')::boolean = false and s ? 'seek_starts_at' and s ? 'ends_at' from (select public.mode_state(pg_temp.id('c')) s) x));
select pg_temp.as_user(8);
select pg_temp.fails('state: outsiders get nothing', format('select public.mode_state(%L)', pg_temp.id('c')), 'You''re not in this game');
select pg_temp.fails('results: outsiders get nothing', format('select public.mode_results(%L)', pg_temp.id('c')), 'You''re not in this game');
select pg_temp.as_user(9);
select pg_temp.fails('state: another organizer gets nothing', format('select public.mode_state(%L)', pg_temp.id('c')), 'You''re not in this game');

reset role;
select pg_temp.play_to(pg_temp.id('c'), -30);
set local role authenticated;
select pg_temp.as_user(3);
select pg_temp.ok('state: head start', public.mode_state(pg_temp.id('c'))->>'phase' = 'head_start');
reset role;
select pg_temp.fails('helper: not before play begins', format('select public.require_live_mode(%L, ''curfew'')', pg_temp.id('c')), 'The game hasn''t started yet');
select pg_temp.ok('no ticks before play begins', not exists(select 1 from public.test_ticks));

-- ---------- live ----------
select pg_temp.play_to(pg_temp.id('c'), 5);
select public.game_push_tick();
select pg_temp.ok('released: runners', (select title = '🔦 The hunters are out' and body = 'Stay in the light and don''t get tagged. 20 minutes to go.'
  and cardinality(user_ids) = 3 from public.push_outbox where kind = 'released' and title like '%hunters%'));
select pg_temp.ok('released: hunters', (select body = 'Tag every runner in the next 20 minutes.' and user_ids = array[pg_temp.u(2)]
  from public.push_outbox where kind = 'released' and title = '🔦 Go find them'));
select public.game_push_tick();
select pg_temp.ok('released: only once', (select count(*) = 2 from public.push_outbox where kind = 'released'));

set local role authenticated;
select pg_temp.as_user(3);
select public.report_location(pg_temp.id('c'), 40.2338, -111.6585, 6, now());
select pg_temp.ok('state: live, with the mode''s own fields under the common ones',
  (select s->>'phase' = 'live' and s->>'who' = pg_temp.u(3)::text and (s->>'playing')::boolean and s ? 'people' from (select public.mode_state(pg_temp.id('c')) s) x));
select pg_temp.as_user(1);
select pg_temp.ok('state: an organizer who isn''t playing is marked as watching',
  (select (s->>'organizer_view')::boolean and not (s->>'playing')::boolean from (select public.mode_state(pg_temp.id('c')) s) x));
reset role;
select pg_temp.ok('ticks: many calls in one second tick once, with the seconds of play', (select count(*) = 1 and min(el) = 5 from public.test_ticks));
update public.mode_ticks set ticked_at = now() - interval '1 second';
select public.tick_game(pg_temp.id('c'));
select pg_temp.ok('ticks: again a second later', (select count(*) = 2 from public.test_ticks));
select pg_temp.ok('helper: returns the live game',
  (select r.id = pg_temp.id('c') from (select set_config('request.jwt.claims', format('{"sub":"%s"}', pg_temp.u(3)), true)) a,
     lateral public.require_live_mode(pg_temp.id('c'), 'curfew') r));
select pg_temp.fails('helper: the wrong game is refused', format('select public.require_live_mode(%L, ''hot_zone'')', pg_temp.id('c')), 'That isn''t part%');

-- Positions good enough to use.
insert into public.player_positions(game_id, user_id, lat, lng, accuracy_m, recorded_at) values
  (pg_temp.id('c'), pg_temp.u(2), 40.2338, -111.6585, 6, now() - interval '61 seconds'),
  (pg_temp.id('c'), pg_temp.u(4), 40.2338, -111.6585, 36, now()),
  (pg_temp.id('c'), pg_temp.u(5), 40.2338, -111.6585, 35, now() - interval '59 seconds');
select pg_temp.ok('fresh positions: old and vague ones are left out',
  (select array_agg(user_id order by user_id) = array[pg_temp.u(3), pg_temp.u(5)] from public.mode_fresh_positions(pg_temp.id('c'))));

-- Sardines-only functions.
set local role authenticated;
select pg_temp.as_user(1);
select pg_temp.ok('the old map shows nobody, even to the organizer', not exists(select 1 from public.visible_positions(pg_temp.id('c'))));
select pg_temp.as_user(3);
select pg_temp.ok('the old map shows a player nobody', not exists(select 1 from public.visible_positions(pg_temp.id('c'))));
select pg_temp.fails('no Sardines finds', format('select public.request_find(%L, 40.2338, -111.6585, 6, now())', pg_temp.id('c')), 'Only seekers%');
select pg_temp.ok('Sardines clue, ping, results and reveal give nothing away',
  (public.my_clue(pg_temp.id('c')) ? 'lat') is not true and (public.my_ping(pg_temp.id('c')) ? 'bearing') is not true
  and not exists(select 1 from public.game_results(pg_temp.id('c'))) and public.game_reveal(pg_temp.id('c')) is null);

-- ---------- pauses ----------
reset role;
select pg_temp.play_to(pg_temp.id('c'), 300);
set local role authenticated;
select pg_temp.as_user(1);
select public.pause_game(pg_temp.id('c'), 'Water break');
reset role;
-- Paused 7 minutes ago, so 7 minutes of clock have gone by since second 300 of play.
update public.games set paused_at = paused_at - interval '7 minutes', ends_at = ends_at - interval '7 minutes',
       seek_starts_at = seek_starts_at - interval '7 minutes' where id = pg_temp.id('c');
delete from public.test_ticks;
set local role authenticated;
select pg_temp.as_user(1);
select pg_temp.ok('paused: the clock is frozen and only the common fields are sent',
  (select s->>'phase' = 'paused' and (s->>'elapsed_s')::numeric = 300 and not s ? 'people' and not s ? 'who' from (select public.mode_state(pg_temp.id('c')) s) x));
reset role;
select pg_temp.ok('paused: no ticks', not exists(select 1 from public.test_ticks));
select pg_temp.fails('helper: not while paused', format('select public.require_live_mode(%L, ''curfew'', false)', pg_temp.id('c')), 'The game is paused');
set local role authenticated;
select pg_temp.as_user(1);
select public.resume_game(pg_temp.id('c'));
reset role;
select pg_temp.ok('resumed: play picks up at the same second', (select public.mode_elapsed(g) = 300 from public.games g where id = pg_temp.id('c')));

-- ---------- moments switch ----------
set local role authenticated;
select pg_temp.as_user(4);
select public.set_notification_pref('moment', false);
reset role;
select pg_temp.ok('Game moments off also quiets the light warning and the vote',
  not public.wants_push(pg_temp.u(4), 'moment') and not public.wants_push(pg_temp.u(4), 'light_warning') and not public.wants_push(pg_temp.u(4), 'zone_vote')
  and public.wants_push(pg_temp.u(4), 'game_over') and public.wants_push(pg_temp.u(5), 'light_warning'));
set local role authenticated;
select pg_temp.fails('safety alerts still can''t be switched off', 'select public.set_notification_pref(''incident'', false)', 'That notification can''t%');
reset role;

-- ---------- the end ----------
select pg_temp.play_to(pg_temp.id('c'), 960);
select public.game_push_tick();
select pg_temp.ok('5 minutes left', (select title = '⌛ 5 minutes left' and body like 'Runners, stay%' and cardinality(user_ids) = 4 from pg_temp.last('five_min')));
select pg_temp.play_to(pg_temp.id('c'), 1212);
delete from public.test_ticks;
select public.game_push_tick();
select pg_temp.ok('time''s up: one last tick at the final second', (select count(*) = 1 and min(el) = 1200 from public.test_ticks));
select pg_temp.ok('time''s up: finished, with the mode''s own result line',
  (select status = 'FINISHED' and end_reason = '3 runners made it' and public.mode_elapsed(g) = 1200 from public.games g where id = pg_temp.id('c')));
select pg_temp.ok('game over push', (select title = '🏁 Game over' and body = '3 runners made it. Tap to see the results.' and cardinality(user_ids) = 4 from pg_temp.last('game_over')));
set local role authenticated;
select pg_temp.as_user(3);
select pg_temp.ok('over: state has only the common fields', (select s->>'phase' = 'over' and not s ? 'who' from (select public.mode_state(pg_temp.id('c')) s) x));
select pg_temp.ok('results: common fields plus the mode''s own', (select r->>'mode' = 'curfew' and r->>'end_reason' = '3 runners made it'
  and (r->>'duration_s')::int = 1200 and r->>'who' = pg_temp.u(3)::text from (select public.mode_results(pg_temp.id('c')) r) x));
reset role;
select pg_temp.fails('helper: not once it''s over', format('select public.require_live_mode(%L, ''curfew'', false)', pg_temp.id('c')), 'This game is over');

-- A broken mode can't block locations, keep a game running or stop the shared timer.
set local role authenticated;
select pg_temp.as_user(1);
select public.set_start_point(pg_temp.id('h'), 40.2338, -111.6585, 230);
select public.open_lobby(pg_temp.id('h'));
select public.start_game(pg_temp.id('h'));
reset role;
select pg_temp.ok('Hot Zone: play starts right after the countdown', (select seek_starts_at = now() + interval '10 seconds' from public.games where id = pg_temp.id('h')));
set local client_min_messages = error;
select pg_temp.play_to(pg_temp.id('h'), 10);
set local role authenticated;
select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', pg_temp.id('blue')), true);
select pg_temp.ok('a failing tick doesn''t stop a phone from reporting',
  (public.report_location(pg_temp.id('h'), 40.2338, -111.6585, 6, now())->>'tracking')::boolean);
reset role;
select public.game_push_tick();
select pg_temp.ok('released: Hot Zone', (select title = '🚩 The zones are open' and body = 'Take a zone and hold it. They close and new ones open as you play. 20 minutes on the clock.' from pg_temp.last('released')));
select pg_temp.play_to(pg_temp.id('h'), 1201);
select public.game_push_tick();
select pg_temp.ok('a failing tick doesn''t keep a game from ending', (select status = 'FINISHED' from public.games where id = pg_temp.id('h')));
set local client_min_messages = notice;

-- The same pushes with a jail and no shrinking light.
insert into public.games(title, join_code, organizer_id, mode, status, config, started_at, seek_starts_at, ends_at)
select 'Jail Night', 'GN-JAIL', pg_temp.u(1), 'curfew', 'ACTIVE', public.mode_config('curfew', '{"onTag":"jail","lightShrinks":false}'),
       now() - interval '1 minute', now() - interval '5 seconds', now() + interval '1195 seconds';
insert into ids select 'jail', id from public.games where title = 'Jail Night';
insert into public.game_players(game_id, user_id) select pg_temp.id('jail'), pg_temp.u(i) from generate_series(2, 4) i;
insert into public.game_roles(game_id, user_id, role) select pg_temp.id('jail'), pg_temp.u(i), (array['hunter','runner','jailed'])[i - 1]::public.player_role from generate_series(2, 4) i;
select public.mode_timeline_push(g) from public.games g where id = pg_temp.id('jail');
select pg_temp.ok('released, no shrinking light: runners hear about the game area',
  exists(select 1 from public.push_outbox where game_id = pg_temp.id('jail') and body = 'Stay in the game area and don''t get tagged. 20 minutes to go.' and user_ids = array[pg_temp.u(3)]));
select pg_temp.ok('released, jail: hunters hear about the jail',
  exists(select 1 from public.push_outbox where game_id = pg_temp.id('jail') and body = 'Tag every runner and keep them in jail. 20 minutes to go.' and user_ids = array[pg_temp.u(2)]));
update public.games set seek_starts_at = now() - interval '16 minutes', ends_at = now() + interval '4 minutes' where id = pg_temp.id('jail');
select public.mode_timeline_push(g) from public.games g where id = pg_temp.id('jail');
select pg_temp.ok('5 minutes left, no shrinking light', exists(select 1 from public.push_outbox where game_id = pg_temp.id('jail') and kind = 'five_min'
  and body = 'Runners, stay in the game area. Hunters, this is your last chance.'));
delete from public.games where id = pg_temp.id('jail');

-- Stopped during a pause.
set local role authenticated;
select pg_temp.as_user(1);
insert into ids values ('p', public.create_game('Stopped Night', 'instant', null, '', '{"rules":2,"minPlayers":2}', 'curfew'));
do $$ declare i int; begin
  for i in 2..4 loop perform pg_temp.as_user(i); perform public.join_game((select join_code from public.games where id = pg_temp.id('p')), array['curfew2']); end loop;
end $$;
select pg_temp.as_user(1);
select public.set_start_point(pg_temp.id('p'), 40.2338, -111.6585, 220);
select public.open_lobby(pg_temp.id('p'));
select public.start_game(pg_temp.id('p'));
reset role;
select pg_temp.play_to(pg_temp.id('p'), 100);
select public.tick_game(pg_temp.id('p'));
update public.games set status = 'PAUSED', paused_at = now() - interval '3 minutes', ends_at = ends_at - interval '3 minutes' where id = pg_temp.id('p');
set local role authenticated;
select pg_temp.as_user(1);
select public.terminate_game(pg_temp.id('p'), 'Rain');
reset role;
select pg_temp.ok('stopped while paused: the pause isn''t counted as play', (select public.mode_elapsed(g) = 100 from public.games g where id = pg_temp.id('p')));
select pg_temp.ok('stopped: push wording, not to the organizer who stopped it',
  (select body = 'The organizer ended Stopped Night. Tap to see the results.' and not pg_temp.u(1) = any(user_ids) from pg_temp.last('game_over')));
set local role authenticated;
select pg_temp.as_user(1);
select public.delete_game(pg_temp.id('p'));
reset role;
select pg_temp.ok('deleting a game takes its tick row with it', not exists(select 1 from public.mode_ticks where game_id = pg_temp.id('p')));

-- ---------- who may call what ----------
select pg_temp.ok('private: ' || f, not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'))
  from unnest(array[
    'public.mode_default_config(text)', 'public.mode_config(text, jsonb)', 'public.require_rules2(text, jsonb)', 'public.mode_elapsed(public.games)',
    'public.require_live_mode(uuid, text, boolean)', 'public.mode_fresh_positions(uuid, int)', 'public.smaller_team(uuid, uuid)',
    'public.curfew_start(uuid, int)', 'public.curfew_tick(uuid, double precision)', 'public.curfew_end_reason(uuid)',
    'public.curfew_state(uuid, uuid, boolean)', 'public.curfew_results(uuid, uuid)',
    'public.hot_zone_start(uuid, int)', 'public.hot_zone_tick(uuid, double precision)', 'public.hot_zone_end_reason(uuid)',
    'public.hot_zone_state(uuid, uuid, boolean)', 'public.hot_zone_results(uuid, uuid)',
    'public.run_mode_tick(uuid, text, double precision)', 'public.mode_timeline_push(public.games)',
    'public.wants_push(uuid, text)', 'public.finish_game(uuid, text)', 'public.game_push_tick()', 'public.games_push()']) f;
select pg_temp.ok('signed-in only: ' || f, has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute'))
  from unnest(array[
    'public.join_game(text, text[])', 'public.create_game(text, text, timestamptz, text, jsonb, text)',
    'public.set_game_mode(uuid, text, jsonb)', 'public.mode_state(uuid)', 'public.mode_results(uuid)',
    'public.tick_game(uuid)', 'public.start_game(uuid)', 'public.terminate_game(uuid, text)', 'public.update_game_config(uuid, jsonb)',
    'public.set_player_role(uuid, uuid, public.player_role)', 'public.visible_positions(uuid)', 'public.set_notification_pref(text, boolean)']) f;
select pg_temp.ok('the old signatures are gone, so calls can''t be ambiguous',
  (select count(*) = 2 from pg_proc where pronamespace = 'public'::regnamespace and proname in ('join_game','create_game')));
select pg_temp.ok('the tick table is private, locked down and not broadcast to phones',
  not has_table_privilege('authenticated', 'public.mode_ticks', 'select, insert, update, delete') and not has_table_privilege('anon', 'public.mode_ticks', 'select, insert, update, delete')
  and (select relrowsecurity from pg_class where oid = 'public.mode_ticks'::regclass)
  and not exists(select 1 from pg_publication_tables where tablename = 'mode_ticks'));
-- Catches any table or function in public that a mode migration forgot to lock down.
select pg_temp.ok('every table in public has row security on', not exists(
  select 1 from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and c.relname <> 'test_ticks'
     and not c.relrowsecurity));

do $$ begin
  raise exception 'TEST RESULTS %', (select json_agg(json_build_object('check', check_name, 'result', result) order by at) from out);
end $$;
rollback;
