-- Minimum age drops from 18 to 13.
-- `age_ok` = the player confirmed they're 13 or older. `is_adult` keeps its original
-- meaning (confirmed 18+): builds up to 6 still write it, so either one lets you join.
alter table public.profiles add column age_ok boolean not null default false;
update public.profiles set age_ok = true where is_adult;
grant update (age_ok) on public.profiles to authenticated;

create or replace function public.join_game(code text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := (select auth.uid());
  p public.profiles;
  g public.games;
  n int;
begin
  if uid is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  select * into p from public.profiles where id = uid;
  if not (p.age_ok or p.is_adult) or p.rules_ack_at is null or p.display_name is null then
    raise exception 'Finish your profile before joining' using errcode = 'P0001';
  end if;
  select * into g from public.games where join_code = upper(trim(code)) for update;
  if g.id is null then raise exception 'No game uses that code' using errcode = 'P0002'; end if;
  if g.status not in ('DRAFT','LOBBY') then
    raise exception 'This game has already started' using errcode = 'P0001';
  end if;
  if exists(select 1 from public.game_players where game_id = g.id and user_id = uid and status = 'removed') then
    raise exception 'The organizer removed you from this game' using errcode = 'P0001';
  end if;
  select count(*) into n from public.game_players where game_id = g.id and status = 'joined' and user_id <> uid;
  if n >= (g.config->>'capacity')::int then
    raise exception 'This game is full' using errcode = 'P0001';
  end if;
  insert into public.game_players(game_id, user_id) values (g.id, uid)
    on conflict (game_id, user_id) do update set status = 'joined', ready = false, joined_at = now();
  insert into public.game_roles(game_id, user_id) values (g.id, uid)
    on conflict (game_id, user_id) do update set role = 'pending';
  return g.id;
end $$;
