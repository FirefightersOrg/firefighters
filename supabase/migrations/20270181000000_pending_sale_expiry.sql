-- SAN-179: a portal sale left pending expires (Juan, 2026-12-22). Per campaign: it expires after
-- pending_sale_expiry_days (default 14) counted from when the collector sent it, and the office is warned
-- pending_sale_warning_days (default 3) before. An expired sale is `expired`, not `rejected`: the system expired
-- it, not a person. Expiring works like rejecting (the bond is freed, the plan annulled, the collector's cash
-- disposed and open transfer claims closed), with a system reason the collector reads in the portal.
-- No scheduler until SAN-199: the office runs sale_expire_overdue from «Ventas por confirmar»; a future job calls
-- the same function.
-- 1) campaigns.pending_sale_expiry_days / pending_sale_warning_days, editable while draft or active
--    (campaign_update_pending_sale_expiry). They are not campaign rules: activation does not freeze them.
-- 2) sales.status gains `expired`; the review check and the update guard treat it like `rejected`.
-- 3) sale_review_internal: same signature and body as 20270156, except that with app.sale_expire set to the sale
--    a rejection leaves it `expired` and audits `sale.collector_expire`. Every caller stays as it is.
-- 4) sale_expire_internal / sale_expire_overdue (sale.create, like rejecting).
-- 5) The collector keeps seeing a buyer of an expired sale, like one of a rejected sale: portal_sale_buyer_choices
--    and portal_sale_submit include `expired` (bodies copied from 20270134 and 20270179).

-- 1) Settings.
alter table public.campaigns
  add column pending_sale_expiry_days integer not null default 14
    check (pending_sale_expiry_days between 1 and 365),
  add column pending_sale_warning_days integer not null default 3
    check (pending_sale_warning_days between 0 and 364);
alter table public.campaigns add constraint campaigns_pending_sale_warning_before_expiry
  check (pending_sale_warning_days < pending_sale_expiry_days);

create function public.campaign_update_pending_sale_expiry(
  p_id uuid, p_expiry_days integer, p_warning_days integer, p_request_id text default null
) returns boolean language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.campaign_require_actor('campaign.update');
  v_old public.campaigns;
begin
  if p_expiry_days is null or p_warning_days is null or p_expiry_days not between 1 and 365
    or p_warning_days not between 0 and 364 or p_warning_days >= p_expiry_days then
    raise exception 'pending sale expiry must be 1 to 365 days and the warning shorter than it'
      using errcode = 'invalid_parameter_value';
  end if;
  select * into v_old from public.campaigns where id = p_id for update;
  if not found then raise exception 'campaign % not found', p_id using errcode = 'no_data_found'; end if;
  if v_old.status not in ('draft','active') then
    raise exception 'campaign must be draft or active' using errcode = 'object_not_in_prerequisite_state';
  end if;
  if (v_old.pending_sale_expiry_days, v_old.pending_sale_warning_days) = (p_expiry_days, p_warning_days) then
    return false;
  end if;
  update public.campaigns
    set pending_sale_expiry_days = p_expiry_days, pending_sale_warning_days = p_warning_days
    where id = p_id;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
    values(v_actor,'campaign.update_pending_sale_expiry','campaign',p_id::text,
      jsonb_build_object('pending_sale_expiry_days',v_old.pending_sale_expiry_days,
        'pending_sale_warning_days',v_old.pending_sale_warning_days),
      jsonb_build_object('pending_sale_expiry_days',p_expiry_days,'pending_sale_warning_days',p_warning_days),
      p_request_id);
  return true;
end $$;
revoke all on function public.campaign_update_pending_sale_expiry(uuid,integer,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.campaign_update_pending_sale_expiry(uuid,integer,integer,text) to authenticated;

-- 2) The status.
alter table public.sales drop constraint sales_status_check;
alter table public.sales add constraint sales_status_check
  check (status in ('active', 'annulled', 'pending', 'rejected', 'expired'));
alter table public.sales drop constraint sales_review_check;
alter table public.sales add constraint sales_review_check check (
  (reviewed_by is null) = (reviewed_at is null)
  and (status not in ('rejected','expired') or (reviewed_by is not null and rejection_reason is not null))
  and (rejection_reason is null or (status in ('rejected','expired') and rejection_reason = btrim(rejection_reason)
    and rejection_reason <> '' and char_length(rejection_reason) <= 1000)));

-- Latest definition: 20270144000000_timestamps_convention.sql. Only `expired` is new.
CREATE OR REPLACE FUNCTION public.sales_guard_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_correction boolean := current_setting('app.sale_correction',true) is not distinct from old.id::text;
  v_revert boolean := current_setting('app.uncollectible_revert',true) is not distinct from old.id::text;
begin
  if (to_jsonb(new)-array['buyer_id','collector_id','updated_at','status',
        'uncollectible_at','uncollectible_by','uncollectible_reason','rejection_reason','reviewed_by','reviewed_at'])
    is distinct from (to_jsonb(old)-array['buyer_id','collector_id','updated_at','status',
        'uncollectible_at','uncollectible_by','uncollectible_reason','rejection_reason','reviewed_by','reviewed_at']) then
    raise exception 'sale identity is immutable' using errcode='restrict_violation';
  end if;
  if (new.buyer_id,new.collector_id) is distinct from (old.buyer_id,old.collector_id)
    and not (v_correction and old.status='active' and new.status='active') then
    raise exception 'sale parties require an audited correction' using errcode='restrict_violation';
  end if;
  if new.status is distinct from old.status
    and not ((old.status='active' and new.status = 'annulled')
      or (old.status='pending' and new.status in ('active','rejected','expired')
        and current_setting('app.sale_review',true) is not distinct from old.id::text)) then
    raise exception 'invalid sale transition' using errcode='check_violation';
  end if;
  if (new.uncollectible_at,new.uncollectible_by,new.uncollectible_reason)
    is distinct from (old.uncollectible_at,old.uncollectible_by,old.uncollectible_reason)
    and not (old.uncollectible_at is null and old.status='active' and new.status='active')
    and not (v_revert and old.uncollectible_at is not null and old.status='active' and new.status='active'
             and new.uncollectible_at is null and new.uncollectible_by is null and new.uncollectible_reason is null) then
    raise exception 'an uncollectible mark is set once, on an active sale, and only cleared by an audited revert'
      using errcode='restrict_violation';
  end if;
  if (new.rejection_reason,new.reviewed_by,new.reviewed_at)
    is distinct from (old.rejection_reason,old.reviewed_by,old.reviewed_at)
    and not (old.status='pending' and new.status in ('active','rejected','expired')
      and current_setting('app.sale_review',true) is not distinct from old.id::text) then
    raise exception 'sale review is immutable' using errcode='restrict_violation';
  end if;
  return new;
end $function$;

-- 3) Review. Latest definition: 20270156000000_cash_movements.sql.
CREATE OR REPLACE FUNCTION public.sale_review_internal(p_sale_id uuid, p_reject boolean, p_reason text, p_request_id text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := public.bond_require_actor('sale.create');
  v_sale public.sales;
  v_bond public.bonds;
  v_movement uuid;
  v_claim public.movement_claims;
  v_reason text := nullif(btrim(p_reason),'');
  -- SAN-179: sale_expire_internal sets this flag for the sale it expires: a rejection then leaves it `expired`.
  v_expire boolean := p_reject and current_setting('app.sale_expire',true) is not distinct from p_sale_id::text;
  v_status text;
begin
  select * into v_sale from public.sales where id=p_sale_id;
  if not found then raise exception 'sale not found' using errcode='no_data_found'; end if;
  if p_reject then
    -- Match movement_confirm's movement -> campaign -> bond -> sale order, and the claim flows' movement -> claim
    -- order: lock the cash movements and the movements of matched/conflict claims first, then the sale's claims.
    perform 1 from public.received_movements m where (m.source='collector_cash' and exists (
      select 1 from public.movement_allocations a where a.movement_id=m.id and a.sale_id=p_sale_id
        and a.kind='installment' and a.status='proposed'))
      or m.id in (select c.movement_id from public.movement_claims c where c.sale_id=p_sale_id and c.status in ('matched','conflict'))
      order by m.id for update;
    perform 1 from public.movement_claims c where c.sale_id=p_sale_id and c.status in ('open','matched','conflict') order by c.id for update;
    -- A claim matched between the read above and its lock: its movement is locked now (claims can no longer change).
    perform 1 from public.received_movements m
      where m.id in (select c.movement_id from public.movement_claims c where c.sale_id=p_sale_id and c.status in ('matched','conflict'))
      order by m.id for update;
  end if;
  perform 1 from public.campaigns where id=v_sale.campaign_id for share;
  select * into v_bond from public.bonds where id=v_sale.bond_id for update;
  select * into v_sale from public.sales where id=p_sale_id for update;
  if v_sale.status <> 'pending' then raise exception 'sale must be pending' using errcode='object_not_in_prerequisite_state'; end if;
  if p_reject and (v_reason is null or char_length(v_reason)>1000) then
    raise exception 'a rejection reason (up to 1000 characters) is required' using errcode='invalid_parameter_value';
  end if;
  if not p_reject and not exists (select 1 from public.campaigns where id=v_sale.campaign_id and status='active') then
    raise exception 'campaign must be active' using errcode='object_not_in_prerequisite_state';
  end if;
  if v_bond.commercial_status<>'delivered_to_collector' or v_bond.current_collector_id<>v_sale.collector_id then
    raise exception 'bond reservation is inconsistent' using errcode='object_not_in_prerequisite_state';
  end if;
  v_status := case when v_expire then 'expired' when p_reject then 'rejected' else 'active' end;
  perform set_config('app.sale_review',p_sale_id::text,true);
  update public.sales set status=v_status,
    rejection_reason=case when p_reject then v_reason else null end, reviewed_by=v_actor,reviewed_at=now()
    where id=p_sale_id;
  if p_reject then
    -- No collection may have left draft while the sale was pending: attach confirms atomically.
    if exists (select 1 from public.payments where sale_id=p_sale_id and status not in ('draft','annulled')) then
      raise exception 'pending sale has a non-draft payment' using errcode='object_not_in_prerequisite_state';
    end if;
    with rejected as (
      update public.payments set status='annulled',annulled_by=v_actor,annulled_at=now(),annulment_reason=v_reason
      where sale_id=p_sale_id and status='draft' and submitted_by_collector returning *
    ) insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
      select v_actor,'payment.collector_reject','payment',id::text,jsonb_build_object('status','draft'),
        jsonb_build_object('status','annulled','sale_id',p_sale_id,'campaign_id',campaign_id),v_reason,p_request_id from rejected;
    for v_movement in select m.id from public.received_movements m where m.source='collector_cash'
      and exists (select 1 from public.movement_allocations a where a.movement_id=m.id and a.sale_id=p_sale_id
        and a.kind='installment' and a.status='proposed') order by m.id loop
      perform public.movement_dispose_internal(v_movement,'not_applicable',null,v_reason,null,p_request_id);
    end loop;
    -- Initial transfer claims close with the rejected sale; they never create a payment here.
    for v_movement in select c.id from public.movement_claims c where c.sale_id=p_sale_id and c.status='open' order by c.id loop
      perform public.movement_claim_expire(v_movement,v_reason,p_request_id);
    end loop;
    -- A claim already matched (or in conflict) is withdrawn like movement_claim_withdraw does: its proposals are released
    -- and the bank movement goes back to unidentified for re-identification. The money is real; it is never disposed.
    for v_claim in select * from public.movement_claims c where c.sale_id=p_sale_id and c.status in ('matched','conflict') order by c.id loop
      update public.movement_allocations set status='released',released_by=v_actor,released_at=now(),release_reason=v_reason
        where movement_id=v_claim.movement_id and sale_id=p_sale_id and status='proposed' and payment_id is null
          and method in ('collector_claim','collector_claim_window');
      update public.movement_claims set status='withdrawn',status_reason=v_reason,closed_by=v_actor,closed_at=now() where id=v_claim.id;
      insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
        values(v_actor,'movement_claim.withdraw','movement_claim',v_claim.id::text,to_jsonb(v_claim),
          (select to_jsonb(x) from public.movement_claims x where x.id=v_claim.id),v_reason,p_request_id);
    end loop;
    -- Keeping the immutable schedule as history is safe: every debt report requires an active sale.
    update public.payment_plans set status='annulled' where sale_id=p_sale_id and status='active';
  else
    update public.bonds set commercial_status='sold',current_buyer_id=v_sale.buyer_id,financial_status_snapshot='no_payments'
      where id=v_sale.bond_id;
    insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
      values(v_actor,'sale.collector_confirm','bond',v_sale.bond_id::text,to_jsonb(v_bond),
        jsonb_build_object('commercial_status','sold','current_buyer_id',v_sale.buyer_id,'campaign_id',v_sale.campaign_id),p_request_id);
  end if;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
    values(v_actor,case when v_expire then 'sale.collector_expire' when p_reject then 'sale.collector_reject' else 'sale.collector_confirm' end,'sale',p_sale_id::text,
      to_jsonb(v_sale),jsonb_build_object('status',v_status,
        'campaign_id',v_sale.campaign_id,'reviewed_by',v_actor),case when p_reject then v_reason else null end,p_request_id);
end $function$
;

-- 4) Expiring. The lock order of sale_reject_collector_submission: the sale's cash movements and claim movements,
-- then its payments, then sale_review_internal (campaign share -> bond -> sale).
create function public.sale_expire_internal(p_sale_id uuid, p_request_id text)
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
  select * into v_sale from public.sales where id = p_sale_id for update;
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

-- What the office runs from «Ventas por confirmar» (and a scheduled job later, SAN-199): expires every pending
-- sale of the campaign past its deadline. Same permission as rejecting. Returns how many it expired.
create function public.sale_expire_overdue(p_campaign_id uuid, p_request_id text default null)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_sale uuid; v_count integer := 0;
begin
  perform public.bond_require_actor('sale.create');
  if p_campaign_id is null then raise exception 'campaign id is required' using errcode = '22023'; end if;
  if not exists (select 1 from public.campaigns where id = p_campaign_id) then
    raise exception 'campaign not found' using errcode = 'P0002';
  end if;
  for v_sale in select s.id from public.sales s join public.campaigns c on c.id = s.campaign_id
      where s.campaign_id = p_campaign_id and s.status = 'pending'
        and s.created_at + make_interval(days => c.pending_sale_expiry_days) <= now()
      order by s.id loop
    perform public.sale_expire_internal(v_sale, p_request_id);
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;
revoke all on function public.sale_expire_overdue(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.sale_expire_overdue(uuid,text) to authenticated;

-- 5) Buyers of an expired sale stay with the collector. Latest definitions: 20270134 (choices) and 20270179 (submit).
create or replace function public.portal_sale_buyer_choices(p_search text default '', p_offset integer default 0)
returns table(buyer_id uuid, display_name text, phone text, total_count bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.portal_require_sale_view_own();
  return query select b.id,
    coalesce(b.business_name, nullif(btrim(coalesce(b.first_name,'') || ' ' || coalesce(b.last_name,'')),'')),
    b.phone, count(*) over ()
  from public.buyers b
  where (exists (select 1 from public.sales s where s.buyer_id=b.id and public.is_own_collector(s.collector_id)
      and s.status in ('active','pending','rejected','expired'))
    or (public.is_own_collector(b.created_by_collector) and not exists (select 1 from public.sales s where s.buyer_id=b.id)))
    and (strpos(lower(coalesce(b.business_name,'') || ' ' || coalesce(b.first_name,'') || ' ' || coalesce(b.last_name,'') || ' ' || coalesce(b.phone,'')), lower(coalesce(p_search,''))) > 0)
  order by coalesce(b.business_name,b.first_name,b.last_name), b.id
  limit 100 offset greatest(coalesce(p_offset,0),0);
end $$;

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
  v_first text := nullif(btrim(p_new_buyer->>'first_name'),'');
  v_last text := nullif(btrim(p_new_buyer->>'last_name'),'');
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
    if p_buyer_id is not null or jsonb_typeof(p_new_buyer)<>'object' or v_first is null or v_last is null or v_phone is null
      or char_length(v_first)>100 or char_length(v_last)>100 or char_length(v_phone)>50 or char_length(coalesce(v_address,''))>500
      or char_length(coalesce(btrim(p_new_buyer->>'document'),''))>30 then
      raise exception 'invalid new buyer (first name, last name and phone required)' using errcode='invalid_parameter_value';
    end if;
    insert into public.buyers(type,first_name,last_name,phone,address,document_number,created_by,created_by_collector)
      values ('individual',v_first,v_last,v_phone,v_address,v_document,v_actor,v_collector) returning id into v_buyer;
    insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,request_id)
      values(v_actor,'buyer.collector_create','buyer',v_buyer::text,
        jsonb_build_object('first_name',v_first,'last_name',v_last,'phone',v_phone,'address',v_address,'document_number',v_document,
          'created_by_collector',v_collector,'campaign_id',p_campaign_id),p_request_id);
  elsif not exists (select 1 from public.buyers b where b.id=v_buyer and
    (exists (select 1 from public.sales s where s.buyer_id=b.id and s.collector_id=v_collector
      and s.status in ('active','pending','rejected','expired'))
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

-- Replacements retain their exact previous ACLs.
revoke all on function public.sale_review_internal(uuid,boolean,text,text), public.sales_guard_update()
  from public,anon,authenticated,service_role;
revoke all on function public.portal_sale_buyer_choices(text, integer) from public, anon, authenticated, service_role;
grant execute on function public.portal_sale_buyer_choices(text, integer) to authenticated;
revoke all on function public.portal_sale_submit(uuid, uuid, uuid, text, date, date, text, jsonb, boolean, text) from public, anon, authenticated, service_role;
grant execute on function public.portal_sale_submit(uuid, uuid, uuid, text, date, date, text, jsonb, boolean, text) to authenticated;
