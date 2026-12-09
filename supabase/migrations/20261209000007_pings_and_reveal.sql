-- 1. Direction pings: an optional add-on to any clue type. Every pingEveryMin
--    minutes after seeking starts, seekers get the compass bearing from their
--    latest position to the hiding group, valid for 15 seconds.
-- 2. End-of-game reveal: once a game is over, everyone can see where the
--    hiding group ended and how far they were from it.

create or replace function public.default_config() returns jsonb
language sql immutable set search_path = '' as $$
  select jsonb_build_object(
    'hiders',1,'method','random','headStart',true,'headStartMin',3,
    'startMode','manual','durationMin',20,'reveal','proximity','revealEveryMin',2,
    'threshold',15,'accuracyMax',20,'seekersSeeSeekers',false,'hidersSeeSeekers',true,
    'capacity',50,'minPlayers',4,'distRef','origin','hiderRank','separate',
    'pingEnabled',false,'pingEveryMin',3)
$$;

-- Initial compass bearing (0 = north, clockwise) from point 1 to point 2.
create function public.bearing_deg(lat1 double precision, lng1 double precision,
                                   lat2 double precision, lng2 double precision) returns double precision
language sql immutable set search_path = '' as $$
  select (((degrees(atan2(
            sin(radians(lng2 - lng1)) * cos(radians(lat2)),
            cos(radians(lat1)) * sin(radians(lat2))
              - sin(radians(lat1)) * cos(radians(lat2)) * cos(radians(lng2 - lng1))
          )) + 360)::numeric % 360))::double precision
$$;

-- The caller's ping state: when the next ping fires and, during the 15 s a
-- ping is showing, the bearing toward the hiding group. Seekers only.
create function public.my_ping(gid uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  uid uuid := (select auth.uid());
  g public.games;
  every_s int;
  since_s double precision;
  k int;
  fired_at timestamptz;
  me public.player_positions;
  h record;
begin
  select * into g from public.games where id = gid;
  if g.id is null or not public.is_game_member(gid) then return null; end if;
  if not coalesce((g.config->>'pingEnabled')::boolean, false) then return jsonb_build_object('enabled', false); end if;
  if g.status <> 'ACTIVE' or g.seek_starts_at is null or public.in_hiding_group(gid, uid) then
    return jsonb_build_object('enabled', true);
  end if;
  every_s := greatest(1, coalesce((g.config->>'pingEveryMin')::int, 3)) * 60;
  since_s := extract(epoch from now() - g.seek_starts_at);
  if since_s < every_s then
    return jsonb_build_object('enabled', true, 'next_at', g.seek_starts_at + make_interval(secs => every_s));
  end if;
  k := floor(since_s / every_s)::int;
  fired_at := g.seek_starts_at + make_interval(secs => k * every_s);
  if now() >= fired_at + interval '15 seconds' then
    return jsonb_build_object('enabled', true, 'next_at', fired_at + make_interval(secs => every_s));
  end if;

  -- A ping is showing: bearing from my latest position to the freshest hiding-group position.
  select * into me from public.player_positions where game_id = gid and user_id = uid;
  select pp.lat, pp.lng into h from public.player_positions pp
   where pp.game_id = gid and public.in_hiding_group(gid, pp.user_id)
   order by pp.recorded_at desc limit 1;
  if me.user_id is null or not found then
    return jsonb_build_object('enabled', true, 'fired_at', fired_at,
                              'next_at', fired_at + make_interval(secs => every_s));
  end if;
  return jsonb_build_object('enabled', true, 'fired_at', fired_at,
    'active_until', fired_at + interval '15 seconds',
    'next_at', fired_at + make_interval(secs => every_s),
    'bearing', round(public.bearing_deg(me.lat, me.lng, h.lat, h.lng)::numeric, 1));
end $$;

-- After the game: where the initial hiders ended, where I ended, and the distance.
create function public.game_reveal(gid uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  uid uuid := (select auth.uid());
  g public.games;
  me record;
  hiders jsonb;
  d double precision;
  nearest_seeker double precision;
  i_hid boolean;
begin
  select * into g from public.games where id = gid;
  if g.id is null or g.status not in ('FINISHED','TERMINATED') then return null; end if;
  if not public.is_game_member(gid) and g.organizer_id <> uid then return null; end if;

  select coalesce(jsonb_agg(jsonb_build_object('name', pr.display_name, 'lat', pp.lat, 'lng', pp.lng)), '[]'::jsonb)
    into hiders
    from public.game_roles r
    join public.player_positions pp using (game_id, user_id)
    join public.profiles pr on pr.id = r.user_id
   where r.game_id = gid and r.role = 'hider';

  select pp.lat, pp.lng, pp.best_distance_m, gp.found_at, r.role
    into me
    from public.game_players gp
    join public.game_roles r using (game_id, user_id)
    left join public.player_positions pp using (game_id, user_id)
   where gp.game_id = gid and gp.user_id = uid;

  i_hid := coalesce(me.role = 'hider', false);
  if me.lat is not null then
    select min(public.dist_m(me.lat, me.lng, pp.lat, pp.lng)) into d
      from public.game_roles r join public.player_positions pp using (game_id, user_id)
     where r.game_id = gid and r.role = 'hider' and r.user_id <> uid;
  end if;
  if i_hid then
    select min(pp.best_distance_m) into nearest_seeker
      from public.game_roles r join public.player_positions pp using (game_id, user_id)
     where r.game_id = gid and r.role = 'seeker';
  end if;

  return jsonb_build_object(
    'hiders', hiders,
    'me', case when me.lat is null then null else jsonb_build_object('lat', me.lat, 'lng', me.lng) end,
    'distance_m', round(d::numeric, 0),
    'best_distance_m', round(me.best_distance_m::numeric, 0),
    'found', me.found_at is not null,
    'was_hider', i_hid,
    'nearest_seeker_m', round(nearest_seeker::numeric, 0));
end $$;

revoke execute on function public.bearing_deg(double precision, double precision, double precision, double precision),
  public.my_ping(uuid), public.game_reveal(uuid) from public, anon;
grant execute on function public.my_ping(uuid), public.game_reveal(uuid) to authenticated;
