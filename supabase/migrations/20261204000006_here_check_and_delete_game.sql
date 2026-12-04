-- 1. "Here": readying up in the lobby now carries a GPS reading, and the server
--    refuses it when the player is more than 100 m from the start point
--    (plus up to 30 m of GPS uncertainty). Same rule as the app's HereCheck.
-- 2. delete_game: organizers can delete a game that isn't live.

drop function public.set_ready(uuid, boolean);

create function public.set_ready(gid uuid, is_ready boolean,
                                 lat double precision default null,
                                 lng double precision default null,
                                 accuracy_m double precision default null) returns void
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_variable
declare
  g public.games;
  d double precision;
begin
  select * into g from public.games where id = gid;
  if g.id is null then raise exception 'Game not found' using errcode = 'P0002'; end if;
  if not public.is_game_member(gid) then raise exception 'You''re not in this game' using errcode = '42501'; end if;
  if is_ready then
    if g.status <> 'LOBBY' then raise exception 'The lobby isn''t open yet' using errcode = 'P0001'; end if;
    if g.start_lat is not null then
      if lat is null or lng is null then
        raise exception 'Turn on location so Game Nite can check you''re at the start point' using errcode = 'P0001';
      end if;
      d := public.dist_m(lat, lng, g.start_lat, g.start_lng);
      if d > 100 + least(greatest(coalesce(accuracy_m, 0), 0), 30) then
        raise exception 'You''re about % m from the start point', (round(d / 10) * 10)::int using errcode = 'P0001';
      end if;
    end if;
  end if;
  update public.game_players set ready = is_ready
   where game_id = gid and user_id = (select auth.uid()) and status = 'joined';
end $$;

create function public.delete_game(gid uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare g public.games;
begin
  g := public.require_organizer(gid);
  if g.status not in ('DRAFT','LOBBY','FINISHED','TERMINATED') then
    raise exception 'You can''t delete a game while it''s running. Terminate it first.' using errcode = 'P0001';
  end if;
  -- Players, roles, positions, samples, finds and the audit log go with it (on delete cascade).
  delete from public.games where id = gid;
end $$;

revoke execute on function
  public.set_ready(uuid, boolean, double precision, double precision, double precision),
  public.delete_game(uuid)
from public, anon;
grant execute on function
  public.set_ready(uuid, boolean, double precision, double precision, double precision),
  public.delete_game(uuid)
to authenticated;
