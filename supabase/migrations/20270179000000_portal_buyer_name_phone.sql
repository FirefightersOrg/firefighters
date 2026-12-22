-- SAN-200: a buyer created from the collector portal is stored like one created by the office.
-- 1) portal_sale_submit takes the new buyer's first and last name separately (p_new_buyer keys first_name and
--    last_name; the old single "name" key is gone). Both are required (Santi, review of #270): collectors load
--    people, and a buyer with only a first name is hard to find later. The office form keeps the last name
--    optional, to load institutions. Body copied from 20270170; only the name handling changes.
-- 2) portal_buyer_duplicate_warning compares phones with campaign_search_phone on both sides, the rule the
--    campaign search uses, so '011 15 2345-6789' and '+54 9 11 2345 6789' are the same phone. Stored phones
--    keep what was typed: no backfill is needed because the comparison normalizes both ends. Body copied from
--    20270137; only the phone comparison changes.
-- Buyers created before this migration keep the full name in first_name; nothing is split automatically.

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

create or replace function public.portal_buyer_duplicate_warning(p_phone text, p_document text default null)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  v_phone text := nullif(public.campaign_search_phone(p_phone), '');
begin
  perform public.portal_require_sale_view_own();
  if not public.has_permission('sale.create_own') then
    raise exception 'permission denied: sale.create_own is required' using errcode='insufficient_privilege';
  end if;
  if not exists (select 1 from public.collectors c where public.is_own_collector(c.id) and c.status='active') then
    raise exception 'no active collector' using errcode='insufficient_privilege';
  end if;
  return exists (select 1 from public.buyers b where
    (v_phone is not null and public.campaign_search_phone(b.phone) = v_phone)
    or (public.normalize_identification(p_document) is not null
      and b.document_number = public.normalize_identification(p_document)));
end $$;

revoke all on function public.portal_sale_submit(uuid, uuid, uuid, text, date, date, text, jsonb, boolean, text) from public, anon, authenticated, service_role;
grant execute on function public.portal_sale_submit(uuid, uuid, uuid, text, date, date, text, jsonb, boolean, text) to authenticated;
revoke all on function public.portal_buyer_duplicate_warning(text, text) from public, anon, authenticated, service_role;
grant execute on function public.portal_buyer_duplicate_warning(text, text) to authenticated;
