-- SAN-179 follow-up (review of #287): sale_expire_internal locked the sale before calling sale_review_internal,
-- which takes campaign (share) -> bond -> sale. Confirming a sale takes the same campaign -> bond -> sale order, so
-- expiring a sale while someone confirmed it could deadlock (sale before bond against bond before sale).
-- The sale is now read without a lock, like sale_reject_collector_submission: sale_review_internal locks it in order
-- and requires `pending` again. created_at is immutable, so the deadline check needs no lock.
-- Latest definition: 20270181000000_pending_sale_expiry.sql.
create or replace function public.sale_expire_internal(p_sale_id uuid, p_request_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_sale public.sales; v_days integer; v_flag text;
begin
  select * into v_sale from public.sales where id = p_sale_id;
  if not found then raise exception 'sale not found' using errcode = 'no_data_found'; end if;
  select pending_sale_expiry_days into v_days from public.campaigns where id = v_sale.campaign_id;
  perform 1 from public.received_movements m where (m.source='collector_cash' and exists (
    select 1 from public.movement_allocations a where a.movement_id=m.id and a.sale_id=p_sale_id
      and a.kind='installment' and a.status='proposed'))
    or m.id in (select c.movement_id from public.movement_claims c where c.sale_id=p_sale_id and c.status in ('matched','conflict'))
    order by m.id for update;
  perform id from public.payments where sale_id=p_sale_id order by id for update;
  if v_sale.status <> 'pending' then
    raise exception 'sale must be pending' using errcode = 'object_not_in_prerequisite_state';
  end if;
  if v_sale.created_at + make_interval(days => v_days) > now() then
    raise exception 'pending sale has not expired yet' using errcode = 'object_not_in_prerequisite_state';
  end if;
  v_flag := current_setting('app.sale_expire', true);
  perform set_config('app.sale_expire', p_sale_id::text, true);
  perform public.sale_review_internal(p_sale_id, true,
    format('Venció sin confirmar: pasaron %s días desde que se envió.', v_days), p_request_id);
  perform set_config('app.sale_expire', coalesce(v_flag, ''), true);
end $$;
revoke all on function public.sale_expire_internal(uuid,text) from public,anon,authenticated,service_role;
