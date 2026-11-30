-- Fix: review_find's `reason` parameter clashed with finds.reason, so rejecting a
-- find failed with "column reference reason is ambiguous". Caught by full_game_test.sql.
create or replace function public.review_find(fid uuid, approve boolean, reason text) returns void
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_variable
declare f public.finds;
begin
  select * into f from public.finds where id = fid for update;
  if f.id is null then raise exception 'Find not found' using errcode = 'P0002'; end if;
  perform public.require_organizer(f.game_id);
  if f.status <> 'review' then raise exception 'This find isn''t waiting for review' using errcode = 'P0001'; end if;
  if approve and coalesce(trim(reason),'') = '' then raise exception 'A reason is required to approve' using errcode = 'P0001'; end if;
  if approve then
    perform public.verify_find(fid, (select auth.uid()), 'Approved by organizer: ' || reason);
  else
    update public.finds set status = 'rejected', decided_at = now(), decided_by = (select auth.uid()),
           reason = coalesce(nullif(trim(reason),''), 'Rejected by organizer') where id = fid;
  end if;
  perform public.log_action(f.game_id, case when approve then 'approve_find' else 'reject_find' end,
                            jsonb_build_object('find', fid, 'seeker', f.seeker_id, 'reason', reason));
end $$;
