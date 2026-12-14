-- SAN-224: «Nueva venta» registers its optional initial collection as cash only (Santi, 2026-12-14), consistent
-- with SAN-223 (20270162). A transfer is notified with portal_transfer_claim_submit once the sale is approved.
-- 1) portal_sale_submit rejects p_payment_method='transfer' for the initial collection (22023) before any lock or
--    write, so the whole call leaves nothing behind. Body copied from 20270137, only the guard is new.
-- 2) portal_payment_submit_internal loses its transfer branch (movement_claim_submit, transfer-only audit values).
--    Its only callers are portal_payment_submit (rejects transfer since 20270162) and portal_sale_submit (above).
--    Body copied from 20270156; lock order unchanged (reserve advisory -> campaign -> bond -> sale -> installments).
-- Claims already created by the old path stay as they are; sale_review_internal still closes them.

create or replace function public.portal_sale_submit(
  p_campaign_id uuid, p_bond_id uuid, p_buyer_id uuid, p_payment_mode text,
  p_first_due_date date default null, p_sale_date date default null, p_request_id text default null,
  p_new_buyer jsonb default null, p_collect_initial boolean default false, p_payment_method text default 'cash'
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.current_profile_id();
  v_collector uuid;
  v_buyer uuid := p_buyer_id;
  v_sale uuid;
  v_existing uuid;
  v_installment public.installments;
  v_bond public.bonds;
  v_name text := nullif(btrim(p_new_buyer->>'name'),'');
  v_phone text := nullif(btrim(p_new_buyer->>'phone'),'');
  v_address text := nullif(btrim(p_new_buyer->>'address'),'');
  v_document text := public.normalize_identification(p_new_buyer->>'document');
begin
  perform public.portal_require_sale_view_own();
  if not public.has_permission('sale.create_own') then
    raise exception 'permission denied: sale.create_own is required' using errcode='insufficient_privilege';
  end if;
  select c.id into v_collector from public.collectors c where c.user_profile_id=v_actor and c.status='active';
  if v_collector is null then raise exception 'no active collector' using errcode='insufficient_privilege'; end if;
  if nullif(btrim(p_request_id),'') is null or char_length(p_request_id)>200 then
    raise exception 'request id is required (up to 200 characters)' using errcode='invalid_parameter_value';
  end if;
  -- SAN-224: the initial collection of a new sale is cash only. A transfer is notified with
  -- portal_transfer_claim_submit once the sale is approved. Rejected before any lock or write.
  if coalesce(p_collect_initial,false) and p_payment_method = 'transfer' then
    raise exception 'initial collection must be cash; notify transfers with portal_transfer_claim_submit once the sale is approved'
      using errcode='invalid_parameter_value';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('portal_sale_submit:' || v_actor::text || ':' || p_request_id,0));
  select a.entity_id::uuid into v_existing from public.audit_log a
    where a.actor_user_id=v_actor and a.action='sale.collector_submit' and a.entity_type='sale' and a.request_id=p_request_id
    order by a.created_at,a.id limit 1;
  if v_existing is not null then return v_existing; end if;
  -- Match sale_register's campaign -> bond order, before inspecting ownership or creating a buyer.
  perform 1 from public.campaigns where id=p_campaign_id for share;
  select * into v_bond from public.bonds where id=p_bond_id and campaign_id=p_campaign_id
    and current_collector_id=v_collector for update;
  if not found then raise exception 'bond not found' using errcode='no_data_found'; end if;
  if v_bond.commercial_status <> 'delivered_to_collector'
    or exists (select 1 from public.sales s where s.bond_id=p_bond_id and s.status in ('active','pending')) then
    raise exception 'bond is unavailable or reserved' using errcode='object_not_in_prerequisite_state';
  end if;
  if p_new_buyer is not null then
    if p_buyer_id is not null or jsonb_typeof(p_new_buyer)<>'object' or v_name is null or v_phone is null
      or char_length(v_name)>100 or char_length(v_phone)>50 or char_length(coalesce(v_address,''))>500
      or char_length(coalesce(btrim(p_new_buyer->>'document'),''))>30 then
      raise exception 'invalid new buyer (name and phone required)' using errcode='invalid_parameter_value';
    end if;
    insert into public.buyers(type,first_name,phone,address,document_number,created_by,created_by_collector)
      values ('individual',v_name,v_phone,v_address,v_document,v_actor,v_collector) returning id into v_buyer;
    insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,request_id)
      values(v_actor,'buyer.collector_create','buyer',v_buyer::text,
        jsonb_build_object('first_name',v_name,'phone',v_phone,'address',v_address,'document_number',v_document,
          'created_by_collector',v_collector,'campaign_id',p_campaign_id),p_request_id);
  elsif not exists (select 1 from public.buyers b where b.id=v_buyer and
    (exists (select 1 from public.sales s where s.buyer_id=b.id and s.collector_id=v_collector
      and s.status in ('active','pending','rejected'))
     or (b.created_by_collector=v_collector and not exists (select 1 from public.sales s where s.buyer_id=b.id)))) then
    raise exception 'buyer not found' using errcode='no_data_found';
  end if;
  v_sale := public.sale_register_internal(p_campaign_id,p_bond_id,v_buyer,p_payment_mode,
    p_first_due_date,p_request_id,p_sale_date,true);
  if coalesce(p_collect_initial,false) then
    select i.* into v_installment from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
      where pp.sale_id=v_sale and pp.status='active' and i.installment_number=1;
    perform public.portal_payment_submit_internal(v_sale,v_installment.amount,p_payment_method,
      jsonb_build_array(jsonb_build_object('installment_id',v_installment.id,'amount_applied',v_installment.amount)),
      (now() at time zone 'America/Argentina/Buenos_Aires')::date,p_request_id,null,true);
  end if;
  return v_sale;
end $$;

CREATE OR REPLACE FUNCTION public.portal_payment_submit_internal(p_sale_id uuid, p_amount numeric, p_payment_method text, p_applications jsonb, p_payment_date date DEFAULT NULL::date, p_request_id text DEFAULT NULL::text, p_note text DEFAULT NULL::text, p_allow_pending boolean DEFAULT false)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := public.current_profile_id();
  v_collector uuid;
  v_sale public.sales;
  v_campaign_status text;
  v_id uuid;
  v_sum numeric := 0;
  v_today date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
  v_installment uuid;
  v_applied numeric;
  v_existing uuid;
  v_note text := nullif(btrim(p_note), '');
  x jsonb;
  v_result jsonb;
begin
  if v_actor is null or not public.has_permission('payment.create_own') then
    raise exception 'permission denied: payment.create_own is required' using errcode = 'insufficient_privilege';
  end if;
  select c.id into v_collector from public.collectors c
    where c.user_profile_id = v_actor and c.status = 'active';
  if v_collector is null then
    raise exception 'permission denied: no active collector for this profile' using errcode = 'insufficient_privilege';
  end if;
  -- Idempotency by request id: a double click returns the payment already created (serialized per request id).
  if p_request_id is not null then
    perform pg_advisory_xact_lock(hashtextextended('portal_payment_submit:' || p_request_id, 0));
    select a.entity_id::uuid into v_existing from public.audit_log a
      where a.action = 'payment.collector_submit' and a.request_id = p_request_id and a.actor_user_id = v_actor
      order by a.created_at limit 1;
    if v_existing is not null then return v_existing; end if;
  end if;
  -- Portal reservations of one sale are serialized (every submission), so the remaining-balance check below
  -- sees every committed claim and proposal. Taken before any row lock; nobody takes it while holding rows.
  -- Direct movement_claim_submit callers outside the portal are not covered here (follow-up for the S1-9 owner).
  perform pg_advisory_xact_lock(hashtextextended('portal_sale_reserve:' || p_sale_id::text, 0));
  if p_amount is null or p_amount <= 0 or p_amount = 'NaN' or p_amount <> round(p_amount, 2)
    or p_amount >= 10000000000 or p_payment_method is null or p_payment_method <> 'cash' then
    raise exception 'invalid payment amount or method' using errcode = 'invalid_parameter_value';
  end if;
  -- Own sale only; a foreign or unknown sale answers exactly the same (not found).
  select * into v_sale from public.sales where id=p_sale_id and collector_id=v_collector;
  if found then
    perform 1 from public.campaigns where id=v_sale.campaign_id for share;
    -- KEY SHARE still waits for movement_confirm/sale review (FOR UPDATE), but not for the no-key snapshot
    -- update in settlement_close, which already holds the installments this submission locks next.
    perform 1 from public.bonds where id=v_sale.bond_id for key share;
  end if;
  select * into v_sale from public.sales where id=p_sale_id and collector_id=v_collector for share;
  if v_sale.id is null then
    raise exception 'sale % not found', p_sale_id using errcode = 'no_data_found';
  end if;
  if v_sale.status <> 'active' and not (p_allow_pending and v_sale.status = 'pending') then
    raise exception 'sale must be active' using errcode = 'invalid_parameter_value';
  end if;
  select status into v_campaign_status from public.campaigns where id = v_sale.campaign_id;
  if v_campaign_status is distinct from 'active' then
    raise exception 'campaign must be active' using errcode = 'invalid_parameter_value';
  end if;
  if jsonb_typeof(p_applications) is distinct from 'array' or jsonb_array_length(p_applications) = 0 then
    raise exception 'applications are required' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) <> count(distinct value->>'installment_id') from jsonb_array_elements(p_applications)) then
    raise exception 'duplicate installment' using errcode='22023';
  end if;
  if char_length(coalesce(v_note, '')) > 500 then
    raise exception 'note is too long' using errcode = 'invalid_parameter_value';
  end if;
  if p_payment_date > v_today then
    raise exception 'payment date cannot be in the future' using errcode = 'invalid_parameter_value';
  end if;
  if p_payment_date < (v_sale.sold_at at time zone 'America/Argentina/Buenos_Aires')::date then
    raise exception 'payment date cannot be before the sale date' using errcode = 'invalid_parameter_value';
  end if;
  -- Cash uses the common internal ingest (155), retaining its event and audit trail.
  v_result := public.movement_ingest('collector_cash',gen_random_uuid()::text,p_amount,'ARS',
    coalesce(p_payment_date,v_today)::timestamp at time zone 'America/Argentina/Buenos_Aires',
    'date_only','in',null,null,null,null,
    jsonb_build_object('sale_id',p_sale_id,'applications',p_applications),
    '{}'::jsonb,'declared','cash',v_collector,v_actor,p_request_id);
  v_id := (v_result->>'movement_id')::uuid;
  update public.received_movements set collector_note=v_note where id=v_id;
  -- Stable installment order so concurrent submissions cannot deadlock; the guard locks each installment and
  -- counts every non-annulled payment (drafts included), so the remaining balance is never exceeded.
  for x in select value from jsonb_array_elements(p_applications) order by value ->> 'installment_id' loop
    begin
      v_installment := (x ->> 'installment_id')::uuid;
      v_applied := (x ->> 'amount_applied')::numeric;
    exception when others then
      raise exception 'invalid payment application' using errcode = 'invalid_parameter_value';
    end;
    if v_applied is null or v_applied <= 0 or v_applied <> round(v_applied, 2) then
      raise exception 'application amount must be positive' using errcode = 'invalid_parameter_value';
    end if;
    if not exists (select 1 from public.installments where id = v_installment and status = 'pending') then
      raise exception 'installment is not collectable' using errcode = 'invalid_parameter_value';
    end if;
    -- Confirm locks campaign -> bond -> sale -> installments. Take KEY SHARE on the bond
    -- before the sale above, so submit never holds sale SHARE while confirm waits on it.
    perform 1 from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
      where i.id=v_installment and pp.sale_id=p_sale_id and pp.status='active' for update of i;
    if not found then raise exception 'installment must belong to the payment sale active plan' using errcode='23514'; end if;
    if v_applied > public.movement_installment_open(v_installment) - public.portal_installment_claimed(v_installment) then
      raise exception 'payment applications exceed installment amount' using errcode='23514';
    end if;
    insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by)
    select v_id,'installment',p_sale_id,i.id,i.payment_plan_id,v_applied,'proposed','manual',v_actor
    from public.installments i where i.id=v_installment;
    v_sum := v_sum + v_applied;
  end loop;
  if v_sum <> p_amount then
    raise exception 'payment applications must equal the payment amount' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value, request_id)
  values (v_actor, 'payment.collector_submit', 'received_movement', v_id::text,
    jsonb_build_object('sale_id', p_sale_id, 'collector_id', v_collector, 'amount', p_amount,
                       'collector_note', v_note, 'method', p_payment_method, 'status', 'identified', 'payment_date', coalesce(p_payment_date, v_today)), p_request_id);
  return v_id;
end $function$
;

revoke all on function public.portal_sale_submit(uuid, uuid, uuid, text, date, date, text, jsonb, boolean, text) from public, anon, authenticated, service_role;
grant execute on function public.portal_sale_submit(uuid, uuid, uuid, text, date, date, text, jsonb, boolean, text) to authenticated;
revoke all on function public.portal_payment_submit_internal(uuid,numeric,text,jsonb,date,text,text,boolean) from public, anon, authenticated, service_role;
