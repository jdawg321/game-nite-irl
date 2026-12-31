// Migrations 19 and later on a database that already has version 1 games in it: one still being
// played (the migration has to stop), drafts and lobbies (settings move over) and finished games
// (settings stay, and every result anyone could open before still opens with the same values).
// Run by run.mjs as "upgrade".
const seed = `
create schema t;
create function t.u(n int) returns uuid language sql as $$ select ('00000000-0000-0000-0000-00000000000' || n)::uuid $$;
create function t.as_user(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', t.u(n)), false) $$;
create table t.ids(k text primary key, v uuid);
create function t.id(name text) returns uuid language sql as $$ select v from t.ids where k = name $$;
create table t.before(k text, viewer int, results jsonb, config jsonb);
insert into auth.users(id, aud, role, email) select t.u(i), 'authenticated', 'authenticated', 't' || i || '@test.local' from generate_series(1, 7) i;
update public.profiles set display_name = 'Player ' || right(id::text, 1), age_ok = true, rules_ack_at = now() where id = any(select t.u(i) from generate_series(1, 7) i);
update public.profiles set is_organizer = true where id = t.u(1);

create function t.play_to(gid uuid, el double precision) returns void language plpgsql as $$
declare d int;
begin
  select (config->>'durationMin')::int * 60 into d from public.games where id = gid;
  update public.games set started_at = now() - interval '1 hour', status = 'ACTIVE',
         seek_starts_at = now() - make_interval(secs => el), ends_at = now() + make_interval(secs => d - el) where id = gid;
  delete from public.mode_ticks where game_id = gid;
  perform public.tick_game(gid);
end $$;
-- A game made the way build 8 makes one: no "rules" in the settings.
create function t.make(k text, m text, cfg jsonb, players int, start boolean) returns uuid language plpgsql as $$
declare gid uuid; i int;
begin
  perform t.as_user(1);
  gid := public.create_game(p_title => 'Game ' || k, p_kind => 'instant', p_config => cfg, p_mode => m);
  insert into t.ids values (k, gid);
  perform public.set_start_point(gid, 40.2338, -111.6585, 230);
  if m = 'hot_zone' then
    perform public.set_zones(gid, '[{"name":"Bridge","lat":40.2338,"lng":-111.6585},{"name":"Oak","lat":40.2347,"lng":-111.6585},{"name":"Pond","lat":40.2329,"lng":-111.6585}]');
  end if;
  for i in 2..players + 1 loop
    perform t.as_user(i);
    perform public.join_game((select join_code from public.games where id = gid), array['sardines','curfew','hot_zone']);
  end loop;
  perform t.as_user(1);
  if start then perform public.open_lobby(gid); perform public.start_game(gid); end if;
  return gid;
end $$;
create function t.stand(gid uuid, n int, z_lat double precision) returns void language sql as $$
  insert into public.player_positions(game_id, user_id, lat, lng, accuracy_m, recorded_at) values (gid, t.u(n), z_lat, -111.6585, 5, now())
  on conflict (game_id, user_id) do update set lat = excluded.lat, recorded_at = excluded.recorded_at $$;

-- Finished: Curfew with two tags, Hot Zone with takeovers and a called zone.
select t.make('curfew done', 'curfew', '{"minPlayers":2,"hunters":1,"method":"manual"}', 5, false);
select public.set_player_role(t.id('curfew done'), t.u(2), 'hunter');
select public.open_lobby(t.id('curfew done')), public.start_game(t.id('curfew done'));
select t.play_to(t.id('curfew done'), 300);
select t.as_user(3), public.curfew_tagged(t.id('curfew done'), t.u(2));
select t.play_to(t.id('curfew done'), 500);
select t.as_user(4), public.curfew_tagged(t.id('curfew done'), t.u(3));
select t.play_to(t.id('curfew done'), 1201);

select t.make('zones done', 'hot_zone', '{"minPlayers":2,"zones":3,"multiplier":3}', 6, false);
select public.set_player_role(t.id('zones done'), t.u(n), case when n % 2 = 0 then 'blue' else 'gold' end::public.player_role) from generate_series(2, 7) n;
select public.open_lobby(t.id('zones done')), public.start_game(t.id('zones done'));
do $$ declare s int; begin
  for s in 0..12 loop
    perform t.stand(t.id('zones done'), 2, 40.2338), t.stand(t.id('zones done'), 3, 40.2347), t.stand(t.id('zones done'), 4, 40.2338);
    perform t.play_to(t.id('zones done'), s * 5);
  end loop;
  perform t.play_to(t.id('zones done'), 601); perform t.play_to(t.id('zones done'), 630); perform t.play_to(t.id('zones done'), 1201);
end $$;

-- Not started yet.
select t.make('curfew lobby', 'curfew', '{"minPlayers":3,"hunters":4,"lightEndPct":53,"hintEveryMin":3,"method":"volunteer"}', 4, false);
select t.as_user(1), public.open_lobby(t.id('curfew lobby'));
select t.make('zones draft', 'hot_zone', '{"minPlayers":2,"zones":3,"multiplier":4,"zoneRadiusM":25,"durationMin":15}', 2, false);
select t.as_user(1);
insert into t.ids values ('sardines draft', public.create_game(p_title => 'Sardines Night', p_kind => 'instant', p_config => '{"minPlayers":3,"madeUp":1}'));

-- Still being played.
select t.make('live', 'curfew', '{"minPlayers":2}', 3, true);
insert into t.before select i.k, n, null, g.config from t.ids i join public.games g on g.id = i.v cross join generate_series(1, 7) n;
do $$ declare b record; begin
  for b in select * from t.before where k like '%done' loop
    perform t.as_user(b.viewer);
    if b.viewer = 1 or exists(select 1 from public.game_players where game_id = t.id(b.k) and user_id = t.u(b.viewer)) then
      update t.before set results = public.mode_results(t.id(b.k)) where k = b.k and viewer = b.viewer;
    end if;
  end loop;
end $$;
`;

const checks = `
create table t.out(n int generated always as identity, check_name text, result text);
create function t.ok(name text, cond boolean) returns void language sql as $$
  insert into t.out(check_name, result) values (name, case when coalesce(cond, false) then 'PASS' else 'FAIL' end) $$;
create function t.config(name text) returns jsonb language sql as $$ select config from public.games where id = t.id(name) $$;
select t.ok('the finished games had something to show', (select count(*) = 13 and bool_and(results ? 'end_reason') from t.before where results is not null)
  and exists(select 1 from t.before where k = 'curfew done' and jsonb_array_length(results->'survivors') = 2)
  and exists(select 1 from t.before where k = 'zones done' and jsonb_array_length(results->'hot_zones') >= 1 and (results->'score'->>'blue')::int > 0));
do $$ declare b record; r jsonb; begin
  for b in select * from t.before where results is not null loop
    perform t.as_user(b.viewer);
    r := public.mode_results(t.id(b.k));
    perform t.ok('version 1 results still open with everything they had: ' || b.k || ', viewer ' || b.viewer, r @> b.results);
  end loop;
end $$;
select t.ok('finished games keep their settings', (select bool_and(t.config(k) = config) from t.before where k like '%done'));
select t.ok('Sardines settings are untouched', (select bool_and(t.config(k) = config) from t.before where k = 'sardines draft'));
select t.ok('a Curfew lobby keeps what still applies', t.config('curfew lobby') = public.mode_default_config('curfew')
  || '{"minPlayers":3,"hunters":4,"lightEndPct":53,"hintEveryMin":3,"method":"volunteer"}');
select t.ok('a Hot Zone draft: at least 5 spots, no multiplier', t.config('zones draft') = public.mode_default_config('hot_zone')
  || '{"minPlayers":2,"zones":5,"takeS":20,"zoneRadiusM":25,"durationMin":15}');
select t.ok('people who had joined are still in', (select count(*) = 4 from public.game_players where game_id = t.id('curfew lobby') and status = 'joined'));

-- They joined with build 8, so the game can't start until they've updated and joined again.
create function t.start_error(name text) returns text language plpgsql as $$
begin perform t.as_user(1); perform public.start_game(t.id(name)); return null; exception when others then return sqlerrm; end $$;
create function t.join_again(name text, n int, modes text[]) returns text language plpgsql as $$
begin perform t.as_user(n); perform public.leave_game(t.id(name)); perform public.join_game((select join_code from public.games where id = t.id(name)), modes); return null;
exception when others then return sqlerrm; end $$;
select t.ok('only people in games that haven''t started are marked', (select count(*) = 6 and bool_and(game_id in (t.id('curfew lobby'), t.id('zones draft'))) from public.game_players where needs_update));
select t.ok('Curfew won''t start with build 8 players in it', t.start_error('curfew lobby') = 'Player 2, Player 3 and 2 others joined before the rules changed. Ask them to update Game Nite, leave this game and join it again.');
select t.ok('joining again on build 8 doesn''t help', t.join_again('curfew lobby', 2, array['sardines','curfew','hot_zone']) = 'Update Game Nite to play this one'
  and (select needs_update from public.game_players where game_id = t.id('curfew lobby') and user_id = t.u(2)));
select t.ok('on the new build it does', (select bool_and(t.join_again('curfew lobby', n, array['sardines','curfew2','hot_zone2']) is null) from generate_series(2, 4) n)
  and t.start_error('curfew lobby') like 'Player 5 joined before%');
select t.as_user(5), public.leave_game(t.id('curfew lobby'));
select t.ok('someone who left doesn''t hold it up', t.start_error('curfew lobby') is null);
select t.ok('and it starts', (select status = 'PREPARING' from public.games where id = t.id('curfew lobby')));
select t.as_user(1), public.set_zones(t.id('zones draft'), '[{"name":"Bridge","lat":40.2338,"lng":-111.6585},{"name":"Oak","lat":40.2347,"lng":-111.6585},{"name":"Pond","lat":40.2329,"lng":-111.6585},{"name":"Slide","lat":40.2338,"lng":-111.6573},{"name":"Court","lat":40.2338,"lng":-111.6597}]');
select t.as_user(1), public.open_lobby(t.id('zones draft'));
select t.ok('Hot Zone won''t start either', t.start_error('zones draft') like 'Player 2 and Player 3 joined before%');
select t.ok('until they join again', (select bool_and(t.join_again('zones draft', n, array['hot_zone2']) is null) from generate_series(2, 3) n) and t.start_error('zones draft') is null);
`;

/** db has migrations up to 18. apply(version) runs one migration file or throws. */
export async function upgradeChecks(db, versions, apply) {
  await db.exec(seed);
  const out = [];
  const check = (name, pass, why = "") => out.push({ check: name, result: pass ? "PASS" : `FAIL${why && ": " + why}` });
  let stopped = "";
  for (const v of versions) {
    if (v.startsWith("20261230000020")) {
      for (const status of ["PREPARING", "ACTIVE", "PAUSED"]) {
        await db.exec(`update public.games set status = '${status}', paused_at = ${status === "PAUSED" ? "now()" : "null"} where id = t.id('live')`);
        stopped = "";
        try { await apply(v); } catch (e) { stopped = e.message; }
        check(`the migration stops while a game is ${status}`, /^Not now: 1 Curfew or Hot Zone game/.test(stopped), stopped || "it ran");
      }
      const left = await db.query(`select count(*)::int as n from public.games where config ? 'rules'`);
      check("stopping changed nothing", left.rows[0].n === 0);
      await db.exec(`update public.games set status = 'ACTIVE', paused_at = null where id = t.id('live'); select t.as_user(1), public.terminate_game(t.id('live'), 'Update');`);
    }
    await apply(v);
  }
  await db.exec(checks);
  const rows = await db.query("select check_name, result from t.out order by n");
  return out.concat(rows.rows.map((r) => ({ check: r.check_name, result: r.result })));
}
