-- Broadcast permissions. Runs in a transaction that is rolled back, so nothing is sent
-- (pg_net requests queued inside a rolled-back transaction are discarded).
begin;
create temp table out(at timestamptz default clock_timestamp(), check_name text, result text) on commit drop;
grant all on out to authenticated;
create function pg_temp.ok(name text, cond boolean) returns void language sql as $$
  insert into out(check_name, result) values (name, case when cond then 'PASS' else 'FAIL' end) $$;

insert into auth.users(id, instance_id, aud, role, email)
values ('00000000-0000-0000-0000-000000000009', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 't9@test.local');

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000009","role":"authenticated"}', true);
select pg_temp.ok('player is not admin', not public.am_admin());
do $$ begin
  perform public.send_broadcast('Hi', 'Spam', 'everyone', null);
  insert into out(check_name, result) values ('player cannot broadcast', 'FAIL');
exception when others then insert into out(check_name, result) values ('player cannot broadcast', 'PASS'); end $$;
do $$ begin
  perform public.broadcast_counts(null);
  insert into out(check_name, result) values ('player cannot see audience counts', 'FAIL');
exception when others then insert into out(check_name, result) values ('player cannot see audience counts', 'PASS'); end $$;
select pg_temp.ok('player cannot read devices or broadcasts',
  not has_table_privilege('authenticated', 'public.push_devices', 'select')
  and not has_table_privilege('authenticated', 'public.push_broadcasts', 'select')
  and not has_table_privilege('authenticated', 'public.push_admins', 'insert'));
select public.register_device(repeat('ab', 32), 'production');
do $$ begin
  perform public.register_device('not-a-token', 'production');
  insert into out(check_name, result) values ('junk device tokens are refused', 'FAIL');
exception when others then insert into out(check_name, result) values ('junk device tokens are refused', 'PASS'); end $$;

select set_config('request.jwt.claims', '{"sub":"90252511-d70f-43e8-8faf-b9eaf188d720","role":"authenticated"}', true);
select pg_temp.ok('Jordan is admin', public.am_admin());
select pg_temp.ok('admin sees the new phone in Everyone', (public.broadcast_counts(null)->>'everyone')::int >= 1);
do $$ declare b uuid; begin
  b := public.send_broadcast('Test', 'Rolled back', 'everyone', null);
  insert into out(check_name, result) values ('admin can queue a broadcast',
    case when public.broadcast_status(b)->>'status' = 'queued' then 'PASS' else 'FAIL' end);
end $$;

select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000009","role":"authenticated"}', true);
select public.unregister_device(repeat('ab', 32));
reset role;
select pg_temp.ok('signing out removes the phone', not exists(select 1 from public.push_devices where token = repeat('ab', 32)));

do $$ begin
  raise exception 'TEST RESULTS %', (select json_agg(json_build_object('check', check_name, 'result', result) order by at) from out);
end $$;
rollback;
