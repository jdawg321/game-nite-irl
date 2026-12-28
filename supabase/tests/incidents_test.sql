-- Incident reports, end to end, in a rolled-back transaction (nothing is sent).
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
create function pg_temp.fails(name text, q text) returns void language plpgsql as $$
begin
  execute q;
  insert into out(check_name, result) values (name, 'FAIL');
exception when others then insert into out(check_name, result) values (name, 'PASS (' || sqlerrm || ')');
end $$;

insert into auth.users(id, instance_id, aud, role, email)
select ('00000000-0000-0000-0000-00000000000' || i)::uuid, '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 't' || i || '@test.local' from generate_series(1, 6) i;
update public.profiles set display_name = 'Player ' || right(id::text, 1), age_ok = true, rules_ack_at = now()
 where id::text like '00000000-0000-0000-0000-00000000000_';
update public.profiles set is_organizer = true where id::text in
 ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000006');
insert into public.push_devices(token, user_id, env)
select repeat(lpad(i::text, 2, '0'), 32), ('00000000-0000-0000-0000-00000000000' || i)::uuid, 'production'
  from generate_series(1, 6) i;
delete from public.push_admins;

set local role authenticated;
select pg_temp.as_user(1);
insert into ids values ('g', public.create_game('Incident Night', 'instant', null, 'Provo', '{"minPlayers":3}'));
select public.set_start_point((select v from ids where k='g'), 40.2338, -111.6585, 500);
do $$ declare i int; c text; begin
  select lower(join_code) into c from public.games where id = (select v from ids where k='g');
  for i in 2..4 loop perform pg_temp.as_user(i); perform public.join_game(c); end loop;
end $$;
select pg_temp.as_user(2);
select pg_temp.fails('no reports before the lobby opens', format('select public.report_incident(%L, ''hurt'')', (select v from ids where k='g')));
select pg_temp.as_user(1);
select public.open_lobby((select v from ids where k='g'));
select public.start_game((select v from ids where k='g'));

-- Player 2 reports, twice in a row.
select pg_temp.as_user(2);
insert into ids select 'i', (public.report_incident((select v from ids where k='g'), 'hurt', null, 40.2338, -111.6573, 6, now())->>'id')::uuid;
select pg_temp.ok('sending twice keeps one report',
  (public.report_incident((select v from ids where k='g'), 'hurt', 'Twisted ankle', null, null, null, null)->>'id')::uuid = (select v from ids where k='i'));
select pg_temp.ok('reporter sees it waiting', public.my_incident((select v from ids where k='g'))->>'status' = 'open');
reset role;
select pg_temp.ok('one alert, to the organizer only, with distance',
  (select count(*) = 1 and bool_and(user_ids = array['00000000-0000-0000-0000-000000000001'::uuid]
     and title = '🛡 Player 2 needs help' and body = 'Someone''s hurt. 330 ft from the start.') from public.push_outbox where kind = 'incident'));
select pg_temp.ok('second send added the note and kept the location',
  (select note = 'Twisted ankle' and lat = 40.2338 from public.incidents where id = (select v from ids where k='i')));
update public.incidents set alerted_at = now() - interval '61 seconds' where id = (select v from ids where k='i');
set local role authenticated;
select public.report_incident((select v from ids where k='g'), 'hurt');
reset role;
select pg_temp.ok('after a minute it alerts again', (select count(*) = 2 from public.push_outbox where kind = 'incident'));
set local role authenticated;

-- Who can see and act.
select pg_temp.fails('app can''t read the incidents table', 'select * from public.incidents');
select pg_temp.fails('app can''t read organizer reports', 'select * from public.organizer_reports');
select pg_temp.fails('reporter can''t mark it handled', format('select public.handle_incident(%L)', (select v from ids where k='i')));
select pg_temp.as_user(3);
select pg_temp.ok('another player sees nothing', public.my_incident((select v from ids where k='g')) is null
  and not exists(select 1 from public.organizer_incidents()));
select public.cancel_incident((select v from ids where k='i'));
select pg_temp.as_user(5);
select pg_temp.fails('someone not in the game can''t report', format('select public.report_incident(%L, ''hurt'')', (select v from ids where k='g')));
select pg_temp.as_user(6);
select pg_temp.ok('a different organizer sees nothing', not exists(select 1 from public.organizer_incidents()));
select pg_temp.fails('a different organizer can''t respond', format('select public.respond_incident(%L)', (select v from ids where k='i')));

-- Reporter moves; the organizer pauses and still sees the newest spot.
reset role;
insert into public.player_positions(game_id, user_id, lat, lng, accuracy_m, recorded_at)
values ((select v from ids where k='g'), '00000000-0000-0000-0000-000000000002', 40.2340, -111.6570, 8, now() + interval '1 second')
on conflict (game_id, user_id) do update set lat = excluded.lat, lng = excluded.lng, recorded_at = excluded.recorded_at;
set local role authenticated;
select pg_temp.as_user(1);
select pg_temp.fails('the organizer can''t report to themselves', format('select public.report_incident(%L, ''hurt'')', (select v from ids where k='g')));
select public.pause_game((select v from ids where k='g'), 'Safety check', true);
select pg_temp.ok('someone else''s cancel did nothing; organizer sees the newest location while paused',
  (select status = 'open' and lat = 40.2340 and reporter_name = 'Player 2' from public.organizer_incidents()));
select public.respond_incident((select v from ids where k='i'));
reset role;
select pg_temp.ok('reporter hears who is coming',
  (select title = '🛡 Player 1 is on the way' and user_ids = array['00000000-0000-0000-0000-000000000002'::uuid]
     from public.push_outbox where kind = 'incident_update'));
set local role authenticated;
select pg_temp.as_user(3);
select public.report_incident((select v from ids where k='g'), 'uncomfortable');
select pg_temp.ok('can report while paused, with no location', (public.my_incident((select v from ids where k='g'))->>'has_location')::boolean = false);
reset role;
select pg_temp.ok('lock screen stays private for "uncomfortable"',
  exists(select 1 from public.push_outbox where kind = 'incident' and title = '🛡 Player 3 needs help'
           and body = 'Tap to see what''s wrong. No location yet.'));
set local role authenticated;
select pg_temp.as_user(3);
select public.cancel_incident((public.my_incident((select v from ids where k='g'))->>'id')::uuid);
select pg_temp.ok('reporter can cancel', public.my_incident((select v from ids where k='g')) is null);
select pg_temp.as_user(1);
select public.handle_incident((select v from ids where k='i'));
select pg_temp.ok('handled and logged', exists(select 1 from public.audit_log where action = 'incident_handled')
  and (select count(*) = 0 from public.organizer_incidents() where status in ('open','responding')));

-- Reports about the organizer.
select pg_temp.as_user(4);
select pg_temp.ok('hidden when no independent admin exists', not public.can_report_organizer((select v from ids where k='g')));
reset role;
insert into public.push_admins values ('00000000-0000-0000-0000-000000000001');
set local role authenticated;
select pg_temp.ok('hidden when the organizer is the only admin', not public.can_report_organizer((select v from ids where k='g')));
reset role;
insert into public.push_admins values ('00000000-0000-0000-0000-000000000006');
set local role authenticated;
select pg_temp.ok('offered when another admin exists', public.can_report_organizer((select v from ids where k='g')));
select public.report_organizer((select v from ids where k='g'), 'Yelled at a player');
reset role;
select pg_temp.ok('alert goes to the other admin only, without naming the game',
  (select user_ids = array['00000000-0000-0000-0000-000000000006'::uuid] and game_id is null from public.push_outbox where kind = 'organizer_report'));
set local role authenticated;
select pg_temp.as_user(1);
select pg_temp.ok('the organizer sees no trace, even as an admin', not exists(select 1 from public.organizer_reports_open())
  and not exists(select 1 from public.audit_log where detail::text ilike '%yelled%' or action ilike '%organizer%'));
select public.terminate_game((select v from ids where k='g'), 'Done');
select public.delete_game((select v from ids where k='g'));
select pg_temp.as_user(6);
select pg_temp.ok('deleting the game doesn''t erase it', (select note = 'Yelled at a player' and organizer_name = 'Player 1' from public.organizer_reports_open()));
select public.close_organizer_report((select id from public.organizer_reports_open()));
select pg_temp.ok('admin can close it', not exists(select 1 from public.organizer_reports_open()));

do $$ begin
  raise exception 'TEST RESULTS %', (select json_agg(json_build_object('check', check_name, 'result', result) order by at) from out);
end $$;
rollback;
