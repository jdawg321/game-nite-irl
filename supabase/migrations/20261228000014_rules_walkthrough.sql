-- Who has seen the how-to-play walkthrough, so organizers know when a crowd is ready.
-- null = not opened (or an older app version).
alter table public.game_players
  add column rules text check (rules in ('watching', 'done', 'skipped'));

create function public.set_rules_seen(gid uuid, state text) returns void
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_variable
begin
  if state is null or state not in ('watching', 'done', 'skipped') then
    raise exception 'Unknown state' using errcode = '22023';
  end if;
  -- Only your own row, only before the game starts, and only when it changes
  -- (each change is sent to every phone in the lobby).
  update public.game_players set rules = state
   where game_id = gid and user_id = (select auth.uid()) and status = 'joined'
     and rules is distinct from state
     and not (state = 'watching' and rules is not null)
     and (select g.status from public.games g where g.id = gid) in ('DRAFT', 'LOBBY');
end $$;

revoke execute on function public.set_rules_seen(uuid, text) from public, anon, authenticated;
grant execute on function public.set_rules_seen(uuid, text) to authenticated;
