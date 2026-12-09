-- Push broadcasts.
-- 1. push_devices: each phone's push token, registered by the signed-in user.
-- 2. push_admins: who may broadcast to everyone (just Jordan). Nobody can read or write it from the app.
-- 3. push_broadcasts: every message sent. Inserting one (send_broadcast, or SQL by an operator)
--    queues it; a trigger calls the `broadcast` edge function, which sends it through Apple
--    and records how many phones it reached.

create extension if not exists pg_net with schema extensions;

create table public.push_devices (
  token text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  env text not null check (env in ('sandbox','production')),
  updated_at timestamptz not null default now()
);
create index push_devices_user_idx on public.push_devices(user_id);
alter table public.push_devices enable row level security;
revoke all on public.push_devices from anon, authenticated;

create table public.push_admins (user_id uuid primary key references auth.users(id) on delete cascade);
alter table public.push_admins enable row level security;
revoke all on public.push_admins from anon, authenticated;
insert into public.push_admins values ('90252511-d70f-43e8-8faf-b9eaf188d720');

create table public.push_broadcasts (
  id uuid primary key default gen_random_uuid(),
  sender uuid references auth.users(id) on delete set null,
  title text not null check (char_length(title) between 1 and 50),
  body text not null check (char_length(body) between 1 and 180),
  audience text not null check (audience in ('everyone','played','game')),
  game_id uuid references public.games(id) on delete set null,
  status text not null default 'queued' check (status in ('queued','sending','sent','failed')),
  target_count int,
  sent_count int,
  failed_count int,
  error text,
  created_at timestamptz not null default now(),
  sent_at timestamptz
);
alter table public.push_broadcasts enable row level security;
revoke all on public.push_broadcasts from anon, authenticated;

-- Phones that a broadcast would reach.
create function public.broadcast_targets(aud text, gid uuid)
returns table(token text, env text)
language sql stable security definer set search_path = '' as $$
  select d.token, d.env from public.push_devices d
   where aud = 'everyone'
      or (aud = 'played' and exists (
            select 1 from public.game_players gp join public.games g on g.id = gp.game_id
             where gp.user_id = d.user_id and g.started_at is not null))
      or (aud = 'game' and exists (
            select 1 from public.game_players gp
             where gp.user_id = d.user_id and gp.game_id = gid and gp.status = 'joined'))
$$;
revoke execute on function public.broadcast_targets(text, uuid) from public, anon, authenticated;

create function public.am_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.push_admins where user_id = (select auth.uid()))
$$;

create function public.register_device(device_token text, device_env text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if device_token !~ '^[0-9a-f]{64,200}$' then raise exception 'Bad device token' using errcode = '22023'; end if;
  insert into public.push_devices(token, user_id, env, updated_at)
  values (device_token, (select auth.uid()), device_env, now())
  on conflict (token) do update set user_id = excluded.user_id, env = excluded.env, updated_at = now();
end $$;

-- Signing out on a phone stops broadcasts to it.
create function public.unregister_device(device_token text) returns void
language sql security definer set search_path = '' as $$
  delete from public.push_devices where token = device_token and user_id = (select auth.uid())
$$;

-- How many phones each audience reaches right now (admin only).
create function public.broadcast_counts(gid uuid default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.am_admin() then raise exception 'Only the Game Nite admin can broadcast' using errcode = '42501'; end if;
  return jsonb_build_object(
    'everyone', (select count(*) from public.broadcast_targets('everyone', null)),
    'played',   (select count(*) from public.broadcast_targets('played', null)),
    'game',     case when gid is null then 0 else (select count(*) from public.broadcast_targets('game', gid)) end);
end $$;

create function public.send_broadcast(title text, body text, audience text, gid uuid default null) returns uuid
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_variable
declare bid uuid;
begin
  if not public.am_admin() then raise exception 'Only the Game Nite admin can broadcast' using errcode = '42501'; end if;
  if audience = 'game' and gid is null then raise exception 'Pick a game' using errcode = '22023'; end if;
  insert into public.push_broadcasts(sender, title, body, audience, game_id)
  values ((select auth.uid()), btrim(title), btrim(body), audience, case when audience = 'game' then gid end)
  returning id into bid;
  return bid;
end $$;

-- What happened to a broadcast (admin only), for the "Sent to N phones" screen.
create function public.broadcast_status(bid uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.am_admin() then raise exception 'Only the Game Nite admin can broadcast' using errcode = '42501'; end if;
  return (select jsonb_build_object('status', status, 'target_count', target_count, 'sent_count', sent_count,
                                    'failed_count', failed_count, 'error', error)
            from public.push_broadcasts where id = bid);
end $$;

-- Every queued broadcast is handed to the edge function. The function only acts on a
-- broadcast that is still queued, so calling it again can never send twice.
create function public.broadcasts_dispatch() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform net.http_post(
    url := 'https://bfilcrkwmkvrdnrbllbd.supabase.co/functions/v1/broadcast',
    body := jsonb_build_object('id', new.id),
    headers := '{"Content-Type":"application/json"}'::jsonb);
  return new;
end $$;
create trigger broadcasts_dispatch after insert on public.push_broadcasts
  for each row execute function public.broadcasts_dispatch();

revoke execute on function public.am_admin(), public.register_device(text, text), public.unregister_device(text),
  public.broadcast_counts(uuid), public.send_broadcast(text, text, text, uuid), public.broadcast_status(uuid),
  public.broadcasts_dispatch() from public, anon;
grant execute on function public.am_admin(), public.register_device(text, text), public.unregister_device(text),
  public.broadcast_counts(uuid), public.send_broadcast(text, text, text, uuid), public.broadcast_status(uuid)
  to authenticated;
