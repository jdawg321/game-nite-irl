-- In-app incident reports (the shield button on the game map).
--   incidents          a player needs help → that game's organizer, with their location
--   organizer_reports  a report ABOUT the organizer → Game Nite admins only. Kept in its own
--                      table with no link that a game deletion could follow, so the organizer
--                      can neither see it nor erase it.
-- Neither table can be read from the app; everything goes through the functions below.

create table public.incidents (
  id uuid primary key default gen_random_uuid(),
  game_id uuid not null references public.games(id) on delete cascade,
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null check (kind in ('hurt','uncomfortable','unsafe','lost','other')),
  note text check (char_length(note) <= 300),
  status text not null default 'open' check (status in ('open','responding','handled','cancelled')),
  lat double precision,
  lng double precision,
  accuracy_m double precision,
  located_at timestamptz,
  created_at timestamptz not null default now(),
  alerted_at timestamptz not null default now(),
  responded_at timestamptz,
  closed_at timestamptz
);
create index incidents_game_idx on public.incidents(game_id, created_at desc);
create index incidents_reporter_idx on public.incidents(reporter_id);

create table public.organizer_reports (
  id uuid primary key default gen_random_uuid(),
  game_ref uuid not null,               -- not a foreign key on purpose
  game_title text not null,
  organizer_id uuid references public.profiles(id) on delete set null,
  organizer_name text not null,
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  note text not null check (char_length(note) between 1 and 500),
  created_at timestamptz not null default now(),
  handled_at timestamptz
);
create index organizer_reports_reporter_idx on public.organizer_reports(reporter_id);
create index organizer_reports_organizer_idx on public.organizer_reports(organizer_id);

alter table public.incidents enable row level security;
alter table public.organizer_reports enable row level security;
revoke all on public.incidents, public.organizer_reports from anon, authenticated;

-- Safety notifications can't be switched off in the app.
create or replace function public.wants_push(uid uuid, k text) returns boolean
language sql stable security definer set search_path = '' as $$
  select k in ('find_confirm','find_result','incident','incident_update','organizer_report')
      or coalesce((select (prefs->>k)::boolean from public.notification_prefs where user_id = uid), true)
$$;

create function public.incident_label(k text) returns text
language sql immutable set search_path = '' as $$
  select case k when 'hurt' then 'Someone''s hurt'
                when 'uncomfortable' then 'Someone is making them uncomfortable'
                when 'unsafe' then 'Unsafe spot or traffic'
                when 'lost' then 'Lost or needs a hand'
                else 'Something else' end
$$;

-- You can report from any game you've been in (even if you left or were removed),
-- from the lobby until 24 hours after it ends.
create function public.require_reporter(gid uuid) returns public.games
language plpgsql stable security definer set search_path = '' as $$
declare g public.games;
begin
  if (select auth.uid()) is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  select * into g from public.games where id = gid;
  if g.id is null or not exists(select 1 from public.game_players
                                 where game_id = gid and user_id = (select auth.uid())) then
    raise exception 'You''re not in this game' using errcode = '42501';
  end if;
  if g.status = 'DRAFT' or g.ended_at < now() - interval '24 hours' then
    raise exception 'Reports are only open around game time' using errcode = 'P0001';
  end if;
  return g;
end $$;

-- What the reporter sees about one of their incidents.
create function public.incident_status(iid uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', i.id, 'kind', i.kind, 'note', i.note, 'status', i.status,
           'created_at', i.created_at, 'alerted_at', i.alerted_at, 'has_location', i.lat is not null,
           'organizer', coalesce(o.display_name, 'The organizer'))
    from public.incidents i join public.games g on g.id = i.game_id join public.profiles o on o.id = g.organizer_id
   where i.id = iid
$$;

-- Sends a report. Safe to repeat: the same kind while one is still open updates that
-- report (location, note) and alerts the organizer again at most once a minute.
create function public.report_incident(gid uuid, p_kind text, p_note text default null,
                                       p_lat double precision default null, p_lng double precision default null,
                                       p_accuracy_m double precision default null,
                                       p_recorded_at timestamptz default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := (select auth.uid());
  g public.games;
  i public.incidents;
  who text;
  d double precision;
  place text;
  la double precision := p_lat;
  ln double precision := p_lng;
  acc double precision := p_accuracy_m;
  at_time timestamptz := least(coalesce(p_recorded_at, now()), now());
  clean text := left(nullif(btrim(p_note), ''), 300);
  alert boolean := true;
begin
  g := public.require_reporter(gid);
  if g.organizer_id = uid then raise exception 'You''re the organizer of this game' using errcode = 'P0001'; end if;
  if p_kind is null or p_kind not in ('hurt','uncomfortable','unsafe','lost','other') then
    raise exception 'Unknown report type' using errcode = '22023';
  end if;
  -- One report at a time per player, so a double tap can't create two.
  perform 1 from public.game_players where game_id = gid and user_id = uid for update;

  -- A bad reading never blocks a report. Without one, use the last position from the game.
  if la is null or ln is null or abs(la) > 90 or abs(ln) > 180 then
    la := null; ln := null; acc := null; at_time := null;
    select pp.lat, pp.lng, pp.accuracy_m, pp.recorded_at into la, ln, acc, at_time
      from public.player_positions pp where pp.game_id = gid and pp.user_id = uid;
  end if;

  select * into i from public.incidents
   where game_id = gid and reporter_id = uid and kind = p_kind and status in ('open','responding')
   order by created_at desc limit 1;
  if i.id is not null then
    alert := i.alerted_at <= now() - interval '1 minute';
    update public.incidents
       set note = coalesce(clean, note),
           lat = coalesce(la, lat), lng = coalesce(ln, lng),
           accuracy_m = case when la is null then accuracy_m else acc end,
           located_at = case when la is null then located_at else at_time end,
           alerted_at = case when alert then now() else alerted_at end
     where id = i.id returning * into i;
  else
    if (select count(*) from public.incidents where game_id = gid and reporter_id = uid
          and created_at > now() - interval '1 hour') >= 10 then
      raise exception 'The organizer already has your reports. If it''s urgent, call 911.' using errcode = 'P0001';
    end if;
    insert into public.incidents(game_id, reporter_id, kind, note, lat, lng, accuracy_m, located_at)
    values (gid, uid, p_kind, clean, la, ln, acc, at_time) returning * into i;
    perform public.log_action(gid, 'incident_reported', jsonb_build_object('incident', i.id, 'reason', public.incident_label(p_kind)));
  end if;

  if alert then
    select coalesce(display_name, 'A player') into who from public.profiles where id = uid;
    if i.lat is null then place := 'No location yet.';
    elsif g.start_lat is null then place := 'Tap to see where.';
    else
      d := public.dist_m(i.lat, i.lng, g.start_lat, g.start_lng) * 3.28084;
      place := case when d < 1000 then (round(d / 10) * 10)::int || ' ft from the start.'
                    else round((d / 5280)::numeric, 1) || ' mi from the start.' end;
    end if;
    -- Lock screens get read by people standing nearby, so this kind stays private until opened.
    perform public.queue_push(gid, 'incident', array[g.organizer_id], '🛡 ' || who || ' needs help',
      case when p_kind = 'uncomfortable' then 'Tap to see what''s wrong. ' else public.incident_label(p_kind) || '. ' end || place);
  end if;
  return public.incident_status(i.id);
end $$;

-- The caller's newest report in a game that's still being dealt with (null if none).
create function public.my_incident(gid uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select public.incident_status(id) from public.incidents
   where game_id = gid and reporter_id = (select auth.uid()) and status in ('open','responding')
   order by created_at desc limit 1
$$;

create function public.cancel_incident(iid uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare i public.incidents; who text;
begin
  update public.incidents set status = 'cancelled', closed_at = now()
   where id = iid and reporter_id = (select auth.uid()) and status in ('open','responding') returning * into i;
  if i.id is null then return; end if;
  select coalesce(display_name, 'A player') into who from public.profiles where id = i.reporter_id;
  perform public.log_action(i.game_id, 'incident_cancelled', jsonb_build_object('incident', i.id, 'reason', 'The player said they''re OK'));
  perform public.queue_push(i.game_id, 'incident', array[(select organizer_id from public.games where id = i.game_id)],
    '👍 ' || who || ' is OK', 'They cancelled their report.');
end $$;

-- ---------- organizer ----------
create function public.organizer_incidents() returns table(
  id uuid, game_id uuid, reporter_name text, kind text, note text, status text,
  lat double precision, lng double precision, accuracy_m double precision, located_at timestamptz,
  created_at timestamptz, responded_at timestamptz, closed_at timestamptz)
language sql stable security definer set search_path = '' as $$
  -- While a report is active, follow the reporter's newest position in case they move.
  select i.id, i.game_id, coalesce(p.display_name, 'A player'), i.kind, i.note, i.status,
         coalesce(pp.lat, i.lat), coalesce(pp.lng, i.lng),
         case when pp.lat is null then i.accuracy_m else pp.accuracy_m end,
         coalesce(pp.recorded_at, i.located_at), i.created_at, i.responded_at, i.closed_at
    from public.incidents i
    join public.games g on g.id = i.game_id
    join public.profiles p on p.id = i.reporter_id
    left join public.player_positions pp on pp.game_id = i.game_id and pp.user_id = i.reporter_id
         and i.status in ('open','responding') and (i.located_at is null or pp.recorded_at > i.located_at)
   where g.organizer_id = (select auth.uid())
   order by i.status in ('open','responding') desc, i.created_at desc
   limit 200
$$;

create function public.respond_incident(iid uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare i public.incidents; who text;
begin
  select * into i from public.incidents where id = iid;
  if i.id is null then raise exception 'Report not found' using errcode = 'P0002'; end if;
  perform public.require_organizer(i.game_id);
  update public.incidents set status = 'responding', responded_at = now()
   where id = iid and status = 'open' returning * into i;
  if i.id is null then return; end if;
  select coalesce(display_name, 'The organizer') into who from public.profiles where id = (select auth.uid());
  perform public.log_action(i.game_id, 'incident_response', jsonb_build_object('incident', iid, 'reason', 'On the way'));
  perform public.queue_push(i.game_id, 'incident_update', array[i.reporter_id],
    '🛡 ' || who || ' is on the way', 'Stay where you are if it''s safe. If it gets worse, call 911.');
end $$;

create function public.handle_incident(iid uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare i public.incidents;
begin
  select * into i from public.incidents where id = iid;
  if i.id is null then raise exception 'Report not found' using errcode = 'P0002'; end if;
  perform public.require_organizer(i.game_id);
  update public.incidents set status = 'handled', closed_at = now()
   where id = iid and status in ('open','responding') returning * into i;
  if i.id is null then return; end if;
  perform public.log_action(i.game_id, 'incident_handled', jsonb_build_object('incident', iid, 'reason', public.incident_label(i.kind)));
end $$;

-- ---------- reports about an organizer ----------
-- Admins who could take a report about this game's organizer (never the organizer).
create function public.organizer_report_admins(gid uuid) returns uuid[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(a.user_id), '{}') from public.push_admins a
   where a.user_id is distinct from (select organizer_id from public.games where id = gid)
$$;

-- False when the organizer is the only admin, so the app never promises an independent reader.
create function public.can_report_organizer(gid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.game_players where game_id = gid and user_id = (select auth.uid()))
     and cardinality(public.organizer_report_admins(gid)) > 0
     and (select organizer_id from public.games where id = gid) is distinct from (select auth.uid())
$$;

create function public.report_organizer(gid uuid, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare g public.games; oname text;
begin
  g := public.require_reporter(gid);
  if not public.can_report_organizer(gid) then
    raise exception 'Email support@airemedys.com about this organizer' using errcode = 'P0001';
  end if;
  if coalesce(btrim(p_note), '') = '' then raise exception 'Say what happened' using errcode = 'P0001'; end if;
  if (select count(*) from public.organizer_reports where reporter_id = (select auth.uid())
        and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'Game Nite already has your reports' using errcode = 'P0001';
  end if;
  select coalesce(display_name, 'Organizer') into oname from public.profiles where id = g.organizer_id;
  insert into public.organizer_reports(game_ref, game_title, organizer_id, organizer_name, reporter_id, note)
  values (gid, g.title, g.organizer_id, oname, (select auth.uid()), left(btrim(p_note), 500));
  -- No game id and no audit entry: nothing about this reaches the organizer.
  perform public.queue_push(null, 'organizer_report', public.organizer_report_admins(gid),
    '🛡 Report about an organizer', 'Open Organize to read it.');
end $$;

-- An admin never sees reports about themselves.
create function public.organizer_reports_open() returns table(
  id uuid, game_title text, organizer_name text, reporter_name text, note text, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select r.id, r.game_title, r.organizer_name, coalesce(p.display_name, 'A player'), r.note, r.created_at
    from public.organizer_reports r join public.profiles p on p.id = r.reporter_id
   where public.am_admin() and r.handled_at is null and r.organizer_id is distinct from (select auth.uid())
   order by r.created_at desc
$$;

create function public.close_organizer_report(rid uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.am_admin() then raise exception 'Admins only' using errcode = '42501'; end if;
  update public.organizer_reports set handled_at = now()
   where id = rid and handled_at is null and organizer_id is distinct from (select auth.uid());
end $$;

-- ---------- retention ----------
-- A report's location is dropped 30 days after it's closed (or 30 days after it was made if nobody closed it).
create or replace function public.push_cleanup() returns void
language sql security definer set search_path = '' as $$
  delete from public.push_outbox where created_at < now() - interval '7 days';
  update public.incidents set lat = null, lng = null, accuracy_m = null, located_at = null
   where lat is not null and coalesce(closed_at, created_at) < now() - interval '30 days';
$$;

revoke execute on function
  public.incident_label(text), public.require_reporter(uuid), public.incident_status(uuid), public.organizer_report_admins(uuid),
  public.report_incident(uuid, text, text, double precision, double precision, double precision, timestamptz),
  public.my_incident(uuid), public.cancel_incident(uuid), public.organizer_incidents(), public.respond_incident(uuid),
  public.handle_incident(uuid), public.can_report_organizer(uuid), public.report_organizer(uuid, text),
  public.organizer_reports_open(), public.close_organizer_report(uuid)
from public, anon, authenticated;
grant execute on function
  public.report_incident(uuid, text, text, double precision, double precision, double precision, timestamptz),
  public.my_incident(uuid), public.cancel_incident(uuid), public.organizer_incidents(), public.respond_incident(uuid),
  public.handle_incident(uuid), public.can_report_organizer(uuid), public.report_organizer(uuid, text),
  public.organizer_reports_open(), public.close_organizer_report(uuid)
to authenticated;
