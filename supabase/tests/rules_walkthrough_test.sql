-- Walkthrough progress, in a rolled-back transaction.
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
create function pg_temp.rules_of(n int) returns text language sql as $$
  select rules from public.game_players where game_id = (select v from ids where k='g')
     and user_id = ('00000000-0000-0000-0000-00000000000' || n)::uuid $$;
insert into auth.users(id, instance_id, aud, role, email)
select ('00000000-0000-0000-0000-00000000000' || i)::uuid, '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 't' || i || '@test.local' from generate_series(1, 4) i;
update public.profiles set display_name = 'Player ' || right(id::text, 1), age_ok = true, rules_ack_at = now()
 where id::text like '00000000-0000-0000-0000-00000000000_';
update public.profiles set is_organizer = true where id = '00000000-0000-0000-0000-000000000001';

set local role authenticated;
select pg_temp.as_user(1);
insert into ids values ('g', public.create_game('Rules Test', 'scheduled', now() + interval '1 hour', 'Provo', '{"minPlayers":2}'));
do $$ declare c text; i int; begin
  select lower(join_code) into c from public.games where id = (select v from ids where k='g');
  for i in 2..3 loop perform pg_temp.as_user(i); perform public.join_game(c); end loop; end $$;

select pg_temp.as_user(2);
select pg_temp.ok('starts empty', pg_temp.rules_of(2) is null);
select public.set_rules_seen((select v from ids where k='g'), 'watching');
select pg_temp.ok('watching is saved', pg_temp.rules_of(2) = 'watching');
select pg_temp.ok('only my row changes', pg_temp.rules_of(3) is null);
select public.set_rules_seen((select v from ids where k='g'), 'done');
select pg_temp.ok('done is saved', pg_temp.rules_of(2) = 'done');
select public.set_rules_seen((select v from ids where k='g'), 'watching');
select pg_temp.ok('replaying does not undo done', pg_temp.rules_of(2) = 'done');
do $$ begin
  perform public.set_rules_seen((select v from ids where k='g'), 'bogus');
  perform pg_temp.ok('unknown state refused', false);
exception when others then perform pg_temp.ok('unknown state refused', true); end $$;
do $$ begin
  update public.game_players set rules = 'skipped' where user_id = '00000000-0000-0000-0000-000000000003';
  perform pg_temp.ok('no direct writes', false);
exception when others then perform pg_temp.ok('no direct writes', true); end $$;
select pg_temp.as_user(1);
select pg_temp.ok('organizer can read it', pg_temp.rules_of(2) = 'done');
select pg_temp.as_user(4);
select public.set_rules_seen((select v from ids where k='g'), 'done');
select pg_temp.ok('outsider sees nothing', pg_temp.rules_of(2) is null);
reset role;
select pg_temp.ok('outsider adds nothing', (select count(*) from public.game_players where game_id = (select v from ids where k='g') and user_id = '00000000-0000-0000-0000-000000000004') = 0);
update public.games set status = 'ACTIVE' where id = (select v from ids where k='g');
set local role authenticated;
select pg_temp.as_user(3);
select public.set_rules_seen((select v from ids where k='g'), 'skipped');
reset role;
select pg_temp.ok('locked once the game starts', pg_temp.rules_of(3) is null);
select pg_temp.ok('anon cannot call it', not has_function_privilege('anon', 'public.set_rules_seen(uuid, text)', 'execute'));
select check_name, result from out order by at;
rollback;
