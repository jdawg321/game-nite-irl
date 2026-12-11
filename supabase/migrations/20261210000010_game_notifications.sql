-- In-game push notifications (game-show voice), sent by the server so they arrive
-- with the app closed:
--   lobby       lobby opened                 → joined players (not the organizer who opened it)
--   reminder    30 min before a scheduled game → joined players
--   released    seekers released             → everyone in the game (different words per role)
--   ping        a direction ping fires       → seekers, with the compass direction
--   find_confirm a seeker says they found you → the hiding group        (always on)
--   find_result your find confirmed/rejected  → that seeker             (always on)
--   five_min    5 minutes left               → everyone in the game
--   game_over   game finished or ended       → everyone in the game
-- Each is sent once per game (game_push_sent). A pg_cron job ticks every 15 s:
-- it advances live games (so they end on time even if every app is closed) and
-- sends the time-based ones. Messages go to push_outbox; a trigger hands each to
-- the `game-push` edge function, which delivers through Apple.

create extension if not exists pg_cron;

create table public.notification_prefs (
  user_id uuid primary key references auth.users(id) on delete cascade,
  prefs jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
alter table public.notification_prefs enable row level security;
revoke all on public.notification_prefs from anon, authenticated;

create table public.push_outbox (
  id uuid primary key default gen_random_uuid(),
  kind text not null,
  game_id uuid references public.games(id) on delete cascade,
  user_ids uuid[] not null,
  title text not null,
  body text not null,
  status text not null default 'queued' check (status in ('queued','sending','sent','failed')),
  sent_count int,
  failed_count int,
  error text,
  created_at timestamptz not null default now(),
  sent_at timestamptz
);
alter table public.push_outbox enable row level security;
revoke all on public.push_outbox from anon, authenticated;

create table public.game_push_sent (
  game_id uuid not null references public.games(id) on delete cascade,
  kind text not null,
  seq int not null default 0,
  at timestamptz not null default now(),
  primary key (game_id, kind, seq)
);
alter table public.game_push_sent enable row level security;
revoke all on public.game_push_sent from anon, authenticated;

-- ---------- preferences ----------
create function public.wants_push(uid uuid, k text) returns boolean
language sql stable security definer set search_path = '' as $$
  select k in ('find_confirm','find_result')
      or coalesce((select (prefs->>k)::boolean from public.notification_prefs where user_id = uid), true)
$$;

create function public.my_notification_prefs() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce((select prefs from public.notification_prefs where user_id = (select auth.uid())), '{}'::jsonb)
$$;

create function public.set_notification_pref(k text, enabled boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if k not in ('lobby','reminder','released','ping','five_min','game_over') then
    raise exception 'That notification can''t be turned off' using errcode = '22023';
  end if;
  insert into public.notification_prefs(user_id, prefs) values ((select auth.uid()), jsonb_build_object(k, enabled))
  on conflict (user_id) do update set prefs = public.notification_prefs.prefs || jsonb_build_object(k, enabled), updated_at = now();
end $$;

-- ---------- queueing ----------
-- Claims a once-per-game notification; true only the first time.
create function public.claim_game_push(gid uuid, k text, s int default 0) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.game_push_sent(game_id, kind, seq) values (gid, k, s) on conflict do nothing;
  return found;
end $$;

create function public.queue_push(gid uuid, k text, uids uuid[], t text, b text) returns void
language plpgsql security definer set search_path = '' as $$
declare who uuid[];
begin
  select array_agg(distinct u) into who from unnest(uids) u
   where public.wants_push(u, k) and exists(select 1 from public.push_devices d where d.user_id = u);
  if who is null then return; end if;
  insert into public.push_outbox(kind, game_id, user_ids, title, body) values (k, gid, who, t, b);
end $$;

create function public.joined_players(gid uuid) returns uuid[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(user_id), '{}') from public.game_players where game_id = gid and status = 'joined'
$$;

create function public.compass_word(b double precision) returns text
language sql immutable set search_path = '' as $$
  select (array['north','northeast','east','southeast','south','southwest','west','northwest'])
         [(floor((((b + 22.5)::numeric % 360) / 45))::int % 8) + 1]
$$;

-- ---------- event triggers ----------
create function public.games_push() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'LOBBY' and old.status is distinct from 'LOBBY' and public.claim_game_push(new.id, 'lobby') then
    perform public.queue_push(new.id, 'lobby', array_remove(public.joined_players(new.id), new.organizer_id),
      '🐟 The lobby is open',
      'Grab your crew and head to the start point. ' || new.title || ' is about to squeeze.');
  end if;
  if new.status in ('FINISHED','TERMINATED') and old.status not in ('FINISHED','TERMINATED')
     and public.claim_game_push(new.id, 'game_over') then
    if new.status = 'FINISHED' then
      perform public.queue_push(new.id, 'game_over', public.joined_players(new.id),
        '🏁 Time''s up!', 'Tap to see where they were hiding.');
    else
      perform public.queue_push(new.id, 'game_over', array_remove(public.joined_players(new.id), new.organizer_id),
        '🏁 Game over', 'The organizer ended ' || new.title || '. Tap to see where everyone was.');
    end if;
  end if;
  return new;
end $$;
create trigger games_push after update of status on public.games
  for each row execute function public.games_push();

create function public.finds_push() returns trigger
language plpgsql security definer set search_path = '' as $$
declare who text;
begin
  select coalesce(display_name, 'A seeker') into who from public.profiles where id = new.seeker_id;
  if new.status = 'confirming' and (tg_op = 'INSERT' or old.status is distinct from 'confirming') then
    perform public.queue_push(new.game_id, 'find_confirm',
      (select coalesce(array_agg(p.user_id), '{}') from public.game_players p
        where p.game_id = new.game_id and p.status = 'joined' and public.in_hiding_group(new.game_id, p.user_id)),
      '👀 Did ' || who || ' find you?', 'Tap to confirm or deny. Be honest.');
  elsif tg_op = 'UPDATE' and new.status is distinct from old.status and new.status in ('verified','rejected') then
    if new.status = 'verified' then
      perform public.queue_push(new.game_id, 'find_result', array[new.seeker_id],
        '🐟 You''re in!', 'They confirmed your find. Squeeze in and stay quiet.');
    else
      perform public.queue_push(new.game_id, 'find_result', array[new.seeker_id],
        '❌ Not quite', 'That find didn''t count. Keep looking.');
    end if;
  end if;
  return new;
end $$;
create trigger finds_push after insert or update of status on public.finds
  for each row execute function public.finds_push();

-- ---------- timer ----------
create function public.game_push_tick() returns void
language plpgsql security definer set search_path = '' as $$
declare
  g public.games;
  mins int;
  every_s int;
  k int;
  r record;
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
        for r in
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
          perform public.queue_push(g.id, 'ping', r.uids, '🧭 Ping!',
            'The hiding group is ' || r.dir || ' of you. Go go go.');
        end loop;
      end if;
    end if;
  end loop;
end $$;

-- ---------- delivery ----------
create function public.push_outbox_dispatch() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform net.http_post(
    url := 'https://bfilcrkwmkvrdnrbllbd.supabase.co/functions/v1/game-push',
    body := jsonb_build_object('id', new.id),
    headers := '{"Content-Type":"application/json"}'::jsonb);
  return new;
end $$;
create trigger push_outbox_dispatch after insert on public.push_outbox
  for each row execute function public.push_outbox_dispatch();

-- Old sent-notification rows aren't needed once a game is over.
create function public.push_cleanup() returns void
language sql security definer set search_path = '' as $$
  delete from public.push_outbox where created_at < now() - interval '7 days';
$$;

revoke execute on function public.wants_push(uuid, text), public.claim_game_push(uuid, text, int),
  public.queue_push(uuid, text, uuid[], text, text), public.joined_players(uuid), public.compass_word(double precision),
  public.games_push(), public.finds_push(), public.game_push_tick(), public.push_outbox_dispatch(), public.push_cleanup()
from public, anon, authenticated;
revoke execute on function public.my_notification_prefs(), public.set_notification_pref(text, boolean) from public, anon;
grant execute on function public.my_notification_prefs(), public.set_notification_pref(text, boolean) to authenticated;

select cron.schedule('game-push-tick', '15 seconds', 'select public.game_push_tick()');
select cron.schedule('push-cleanup', '17 4 * * *', 'select public.push_cleanup()');
