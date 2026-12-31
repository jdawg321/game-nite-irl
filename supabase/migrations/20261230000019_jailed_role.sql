-- A tagged runner's role in Curfew games with a jail.
-- On its own because Postgres can't use a new enum value in the transaction that adds it.
alter type public.player_role add value if not exists 'jailed';
