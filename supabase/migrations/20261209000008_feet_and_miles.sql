-- The app shows distances in feet and miles. The Here check's refusal message
-- now does too (distances are still stored and compared in meters).
create or replace function public.set_ready(gid uuid, is_ready boolean,
                                 lat double precision default null,
                                 lng double precision default null,
                                 accuracy_m double precision default null) returns void
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_variable
declare
  g public.games;
  d double precision;
  ft double precision;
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
        ft := d * 3.28084;
        if ft < 1000 then
          raise exception 'You''re about % ft from the start point', (round(ft / 10) * 10)::int using errcode = 'P0001';
        else
          raise exception 'You''re about % mi from the start point', round((ft / 5280)::numeric, 1) using errcode = 'P0001';
        end if;
      end if;
    end if;
  end if;
  update public.game_players set ready = is_ready
   where game_id = gid and user_id = (select auth.uid()) and status = 'joined';
end $$;
