-- In-game notifications, end to end, in a rolled-back transaction (nothing is sent:
-- pg_net requests queued in a rolled-back transaction are discarded).
begin;
create temp table out(at timestamptz default clock_timestamp(), check_name text, result text) on commit drop;
grant all on out to authenticated;
create temp table ids(k text primary key, v uuid) on commit drop;
grant all on ids to authenticated;
create function pg_temp.ok(name text, cond boolean) returns void language sql as $$
  insert into out(check_name, result) values (name, case when cond then 'PASS' else 'FAIL' end) $$;
create function pg_temp.as_user(n int) returns void language sql as $$
  select set_config('request.jwt.claims',
    format('{"sub":"00000000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true); $$;
-- Everything here shares one created_at, and rows aren't always stored in the order they were added.
alter table public.push_outbox add column added bigserial;
create function pg_temp.last(k text) returns public.push_outbox language sql as $$
  select * from public.push_outbox where kind = k order by added desc limit 1 $$;

insert into auth.users(id, instance_id, aud, role, email)
select ('00000000-0000-0000-0000-00000000000' || i)::uuid, '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 't' || i || '@test.local' from generate_series(1, 5) i;
update public.profiles set display_name = 'Player ' || right(id::text, 1), age_ok = true, rules_ack_at = now()
 where id::text like '00000000-0000-0000-0000-00000000000_';
update public.profiles set is_organizer = true where id = '00000000-0000-0000-0000-000000000001';
insert into public.push_devices(token, user_id, env)
select repeat(lpad(i::text, 2, '0'), 32), ('00000000-0000-0000-0000-00000000000' || i)::uuid, 'production'
  from generate_series(1, 5) i;

set local role authenticated;
select pg_temp.as_user(3);
select public.set_notification_pref('five_min', false);
do $$ begin
  perform public.set_notification_pref('find_confirm', false);
  insert into out(check_name, result) values ('find-to-confirm cannot be switched off', 'FAIL');
exception when others then insert into out(check_name, result) values ('find-to-confirm cannot be switched off', 'PASS'); end $$;

select pg_temp.as_user(1);
insert into ids values ('g', public.create_game('Push Test Night', 'scheduled', now() + interval '20 minutes', 'Provo',
  '{"minPlayers":3,"headStartMin":1,"reveal":"proximity","pingEnabled":true,"pingEveryMin":1}'));
select public.set_start_point((select v from ids where k='g'), 40.2338, -111.6585, 500);
do $$ declare i int; c text; begin
  select lower(join_code) into c from public.games where id = (select v from ids where k='g');
  for i in 2..5 loop perform pg_temp.as_user(i); perform public.join_game(c); end loop;
end $$;

reset role;
select public.game_push_tick();
select pg_temp.ok('reminder: 30 min before, to the 4 joined players',
  (select title like '⏰%' and cardinality(user_ids) = 4 from pg_temp.last('reminder')));
select public.game_push_tick();
select pg_temp.ok('reminder: only once', (select count(*) = 1 from public.push_outbox where kind = 'reminder'));
set local role authenticated;

select pg_temp.as_user(1);
select public.open_lobby((select v from ids where k='g'));
reset role;
select pg_temp.ok('lobby open: to players, not the organizer who opened it',
  (select title = '🐟 The lobby is open' and not ('00000000-0000-0000-0000-000000000001'::uuid = any(user_ids))
     and cardinality(user_ids) = 4 from pg_temp.last('lobby')));
set local role authenticated;
select pg_temp.as_user(1);
select public.start_game((select v from ids where k='g'));

reset role;
insert into ids select 'hider', r.user_id from public.game_roles r where r.game_id = (select v from ids where k='g') and r.role = 'hider';
insert into ids select 'seeker', r.user_id from public.game_roles r
  where r.game_id = (select v from ids where k='g') and r.role = 'seeker' order by r.user_id limit 1;
update public.games set status = 'ACTIVE', started_at = now() - interval '2 minutes',
       seek_starts_at = now() - interval '5 seconds', ends_at = now() + interval '20 minutes'
 where id = (select v from ids where k='g');
insert into public.player_positions(game_id, user_id, lat, lng, accuracy_m, recorded_at)
select (select v from ids where k='g'), (select v from ids where k='hider'), 40.2338, -111.6573, 6, now()
on conflict (game_id, user_id) do update set lat = excluded.lat, lng = excluded.lng, recorded_at = now();
insert into public.player_positions(game_id, user_id, lat, lng, accuracy_m, recorded_at)
select (select v from ids where k='g'), (select v from ids where k='seeker'), 40.2338, -111.6585, 6, now()
on conflict (game_id, user_id) do update set lat = excluded.lat, lng = excluded.lng, recorded_at = now();

select public.game_push_tick();
select pg_temp.ok('released: seekers told to find them within the time left',
  exists(select 1 from public.push_outbox where kind = 'released' and body like 'Ready or not. Find the hiding group in the next 20 minutes.'
           and (select v from ids where k='seeker') = any(user_ids)));
select pg_temp.ok('released: hiders told to stay hidden',
  exists(select 1 from public.push_outbox where kind = 'released' and body like 'Stay hidden%'
           and user_ids = array[(select v from ids where k='hider')]));

update public.games set seek_starts_at = now() - interval '65 seconds' where id = (select v from ids where k='g');
select public.game_push_tick();
select pg_temp.ok('ping: the seeker hears the hiding group is east',
  (select body = 'The hiding group is east of you. Go go go.' and user_ids = array[(select v from ids where k='seeker')]
     from pg_temp.last('ping')));
select public.game_push_tick();
select pg_temp.ok('ping: one per ping', (select count(*) = 1 from public.push_outbox where kind = 'ping'));

set local role authenticated;
select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', (select v from ids where k='seeker')), true);
select public.request_find((select v from ids where k='g'), 40.2338, -111.65735, 5, now());
reset role;
select pg_temp.ok('find to confirm: the hider is asked, by name',
  (select title like '👀 Did Player _ find you?' and user_ids = array[(select v from ids where k='hider')]
     from pg_temp.last('find_confirm')));
set local role authenticated;
select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', (select v from ids where k='hider')), true);
select public.confirm_find((select id from public.finds where game_id = (select v from ids where k='g') and status = 'confirming' limit 1), true);
reset role;
select pg_temp.ok('find result: the seeker hears they are in',
  (select title = '🐟 You''re in!' and user_ids = array[(select v from ids where k='seeker')] from pg_temp.last('find_result')));

update public.games set ends_at = now() + interval '4 minutes', seek_starts_at = now() - interval '10 minutes 30 seconds' where id = (select v from ids where k='g');
select public.game_push_tick();
select pg_temp.ok('5 minutes left: everyone except the player who switched it off',
  (select title = '⌛ 5 minutes left' and not ('00000000-0000-0000-0000-000000000003'::uuid = any(user_ids))
     and cardinality(user_ids) = 3 from pg_temp.last('five_min')));

update public.games set ends_at = now() - interval '1 second' where id = (select v from ids where k='g');
select public.game_push_tick();
select pg_temp.ok('the server timer ended the game with nobody''s app open',
  (select status = 'FINISHED' from public.games where id = (select v from ids where k='g')));
select pg_temp.ok('game over: Time''s up to all 4 players',
  (select title = '🏁 Time''s up!' and cardinality(user_ids) = 4 from pg_temp.last('game_over')));
select pg_temp.ok('nothing sent to players with no phone signed up',
  not exists(select 1 from public.push_outbox o where exists(
    select 1 from unnest(o.user_ids) u where not exists(select 1 from public.push_devices d where d.user_id = u))));

do $$ begin
  raise exception 'TEST RESULTS %', (select json_agg(json_build_object('check', check_name, 'result', result) order by at) from out);
end $$;
rollback;
