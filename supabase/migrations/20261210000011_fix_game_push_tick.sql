-- game_push_tick: the loop variable `r` clashed with the `r` alias for game_roles
-- in the "seekers released" queries. Renamed to `pr`.
create or replace function public.game_push_tick() returns void
language plpgsql security definer set search_path = '' as $$
declare
  g public.games;
  mins int;
  every_s int;
  k int;
  pr record;
begin
  -- Keep live games moving (PREPARING → ACTIVE → FINISHED) even with every app closed.
  for g in select * from public.games where status in ('PREPARING','ACTIVE') loop
    perform public.tick_game(g.id);
  end loop;

  -- 30-minute reminder for scheduled games.
  for g in select * from public.games
            where status in ('DRAFT','LOBBY') and kind = 'scheduled'
              and starts_at > now() and starts_at <= now() + interval '30 minutes' loop
    if public.claim_game_push(g.id, 'reminder') then
      perform public.queue_push(g.id, 'reminder', public.joined_players(g.id),
        '⏰ 30 minutes to go', g.title || ' starts soon. Charge your phone.');
    end if;
  end loop;

  for g in select * from public.games where status = 'ACTIVE' loop
    mins := greatest(1, ceil(extract(epoch from g.ends_at - now()) / 60))::int;

    -- Seekers released.
    if g.seek_starts_at <= now() and g.seek_starts_at > now() - interval '2 minutes'
       and public.claim_game_push(g.id, 'released') then
      perform public.queue_push(g.id, 'released',
        (select coalesce(array_agg(p.user_id), '{}') from public.game_players p join public.game_roles r using (game_id, user_id)
          where p.game_id = g.id and p.status = 'joined' and r.role = 'seeker'),
        '🔦 Seekers are loose!', 'Ready or not. Find the hiding group in the next ' || mins || ' minutes.');
      perform public.queue_push(g.id, 'released',
        (select coalesce(array_agg(p.user_id), '{}') from public.game_players p join public.game_roles r using (game_id, user_id)
          where p.game_id = g.id and p.status = 'joined' and r.role = 'hider'),
        '🔦 Seekers are loose!', 'Stay hidden and stay quiet. ' || mins || ' minutes to survive.');
    end if;

    -- 5 minutes left (skipped for games too short for it to mean anything).
    if now() >= g.ends_at - interval '5 minutes' and now() < g.ends_at - interval '1 minute'
       and g.ends_at - g.seek_starts_at > interval '7 minutes'
       and public.claim_game_push(g.id, 'five_min') then
      perform public.queue_push(g.id, 'five_min', public.joined_players(g.id),
        '⌛ 5 minutes left', 'Last chance to squeeze in.');
    end if;

    -- Direction pings: one per ping, grouped by direction so each seeker gets theirs.
    if coalesce((g.config->>'pingEnabled')::boolean, false) and now() >= g.seek_starts_at then
      every_s := greatest(1, coalesce((g.config->>'pingEveryMin')::int, 3)) * 60;
      k := floor(extract(epoch from now() - g.seek_starts_at) / every_s)::int;
      if k >= 1 and now() < g.seek_starts_at + make_interval(secs => k * every_s) + interval '45 seconds'
         and public.claim_game_push(g.id, 'ping', k) then
        for pr in
          select public.compass_word(public.bearing_deg(me.lat, me.lng, h.lat, h.lng)) dir, array_agg(me.user_id) uids
            from public.player_positions me
            join public.game_players p on p.game_id = me.game_id and p.user_id = me.user_id and p.status = 'joined'
            cross join lateral (
              select pp.lat, pp.lng from public.player_positions pp
               where pp.game_id = g.id and public.in_hiding_group(g.id, pp.user_id)
               order by pp.recorded_at desc limit 1) h
           where me.game_id = g.id and not public.in_hiding_group(g.id, me.user_id)
           group by 1
        loop
          perform public.queue_push(g.id, 'ping', pr.uids, '🧭 Ping!',
            'The hiding group is ' || pr.dir || ' of you. Go go go.');
        end loop;
      end if;
    end if;
  end loop;
end $$;
