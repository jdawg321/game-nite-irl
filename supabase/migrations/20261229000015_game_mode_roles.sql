-- Roles for the new game modes: Curfew (runner, hunter) and Hot Zone (blue, gold).
-- On their own because Postgres can't use a new enum value in the transaction that adds it.
alter type public.player_role add value if not exists 'runner';
alter type public.player_role add value if not exists 'hunter';
alter type public.player_role add value if not exists 'blue';
alter type public.player_role add value if not exists 'gold';
