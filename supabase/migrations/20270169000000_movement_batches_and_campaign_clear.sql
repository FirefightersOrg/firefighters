-- SAN-221 (part 4).
--  1. Design 5.8 (Juan, confirmed by Santi on #50): one payment per confirmation batch. The rule of a single live
--     payment per movement and sale goes away (index, movement_confirm, reassociation), so the remainder of a
--     movement can be applied later to another installment of a sale it already paid.
--  2. From the review of #234: a movement's campaign is fixed by its first allocation. When that allocation is
--     released (a wrong claim or manual allocation), movement_campaign_clear gives the movement back to the inbox
--     of every campaign, audited, while it has no live allocation, no live payment and no matched or conflicting claim.

-- 1.
drop index public.payments_movement_sale_live_key;

-- (latest: 20270155000000)
create or replace function public.movement_confirm(p_movement_id uuid, p_request_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  m public.received_movements; s public.sales; r record; v_actor uuid := public.current_profile_id();
  v_payment uuid; v_ids jsonb := '[]'::jsonb; v_result jsonb; v_flag text;
  v_date date; v_counts date; v_amount numeric;
begin
  if not coalesce(public.has_permission('movement.confirm'),false) then
    raise exception 'permission denied: movement.confirm is required' using errcode='42501';
  end if;
  if nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id)>1000 then
    raise exception 'invalid request id' using errcode='22023';
  end if;
  select * into m from public.received_movements where id=p_movement_id for update;
  if not found then raise exception 'movement not found' using errcode='P0002'; end if;
  select new_value into v_result from public.audit_log where action='movement.confirm'
    and entity_type='received_movement' and entity_id=p_movement_id::text and request_id=p_request_id
    order by created_at,id limit 1;
  if found then return v_result; end if;
  if m.needs_review or m.status not in ('identified','partially_applied') or not exists (
    select 1 from public.movement_allocations where movement_id=m.id and kind='installment' and status='proposed'
  ) then raise exception 'movement cannot be confirmed' using errcode='22023'; end if;
  -- Same order as sale_review_internal (campaign share -> bond -> sale), so confirming a pending
  -- sale never deadlocks against sale_confirm/reject_collector_submission.
  perform 1 from public.campaigns where id in (select sl.campaign_id from public.sales sl where sl.id in (
    select sale_id from public.movement_allocations where movement_id=m.id and kind='installment' and status='proposed'))
    order by id for share;
  perform 1 from public.bonds where id in (select sl.bond_id from public.sales sl where sl.id in (
    select sale_id from public.movement_allocations where movement_id=m.id and kind='installment' and status='proposed'))
    order by id for update;
  perform 1 from public.sales where id in (select sale_id from public.movement_allocations
    where movement_id=m.id and kind='installment' and status='proposed') order by id for update;
  perform 1 from public.installments where id in (select installment_id from public.movement_allocations
    where movement_id=m.id and kind='installment' and status='proposed') order by id for update;
  for r in select installment_id, sum(amount) amount from public.movement_allocations
    where movement_id=m.id and kind='installment' and status='proposed' group by installment_id order by installment_id loop
    if public.movement_installment_open(r.installment_id) < 0 then
      raise exception 'installment balance is insufficient' using errcode='22023';
    end if;
  end loop;
  -- SAN-221 (design 5.8): every confirmation batch creates its own payment per sale, so the remainder of a movement
  -- can later be applied to another installment of a sale it already paid.
  v_date := (m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date;
  v_counts := case when m.method='cash' then greatest(v_date,(m.registered_at at time zone 'America/Argentina/Buenos_Aires')::date) else v_date end;
  v_flag := current_setting('app.movement_confirm',true);
  perform set_config('app.movement_confirm','on',true);
  for s in select * from public.sales where id in (select sale_id from public.movement_allocations
    where movement_id=m.id and kind='installment' and status='proposed') order by id loop
    if s.status='pending' then
      if not coalesce(public.has_permission('sale.create'),false) then
        raise exception 'permission denied: sale.create is required' using errcode='42501';
      end if;
      perform public.sale_review_internal(s.id,false,null,p_request_id);
    elsif s.status <> 'active' then
      raise exception 'sale must be active' using errcode='22023';
    end if;
    select sum(amount) into v_amount from public.movement_allocations where movement_id=m.id and sale_id=s.id and kind='installment' and status='proposed';
    insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by,received_movement_id,paid_at,confirmed_at,confirmed_by,counts_from_date)
    values(s.campaign_id,s.id,s.collector_id,s.buyer_id,null,v_amount,m.method,v_date,'confirmed',v_actor,m.id,m.paid_at,now(),v_actor,v_counts) returning id into v_payment;
    for r in select installment_id,sum(amount) amount from public.movement_allocations where movement_id=m.id and sale_id=s.id and kind='installment' and status='proposed' group by installment_id order by installment_id loop
      insert into public.payment_installments(payment_id,installment_id,amount_applied) values(v_payment,r.installment_id,r.amount);
    end loop;
    update public.movement_allocations set status='applied',payment_id=v_payment where movement_id=m.id and sale_id=s.id and kind='installment' and status='proposed';
    insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,request_id)
    values(v_actor,'payment.create','payment',v_payment::text,jsonb_build_object('movement_id',m.id,'sale_id',s.id,'campaign_id',s.campaign_id,'amount',v_amount,'payment_date',v_date,'counts_from_date',v_counts),p_request_id);
    v_ids := v_ids || jsonb_build_array(v_payment);
  end loop;
  perform set_config('app.movement_confirm',coalesce(v_flag,''),true);
  for r in select distinct installment_id from public.movement_allocations where movement_id=m.id and status='applied' and payment_id in (select value::text::uuid from jsonb_array_elements_text(v_ids)) order by installment_id loop
    perform public.installment_recompute_status(r.installment_id);
  end loop;
  update public.bonds b set financial_status_snapshot=public.bond_financial_status_from_installments(b.id)
    where b.id in (select bond_id from public.sales where id in (select sale_id from public.movement_allocations where movement_id=m.id and payment_id in (select value::text::uuid from jsonb_array_elements_text(v_ids))));
  perform public.payer_learn_links(m.id,v_actor,coalesce((select array_agg(value::uuid) from jsonb_array_elements_text(v_ids)),'{}'::uuid[]));
  v_result := jsonb_build_object('movement_id',m.id,'status',public.movement_recompute_status(m.id),'payment_ids',v_ids);
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
    values(v_actor,'movement.confirm','received_movement',m.id::text,to_jsonb(m),v_result,p_request_id);
  return v_result;
end $function$;

-- (latest: 20270168000000)
create or replace function public.payment_apply_correction(p_type text, p_payment_id uuid, p_new_method text, p_new_sale_id uuid, p_applications jsonb, p_reason text, p_request_id text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := public.settlement_require_actor('payment.annul');
  v_reason text := nullif(btrim(p_reason),'');
  v_old public.payments; v_new public.payments; v_set public.settlements; v_sale public.sales;
  v_apps jsonb; v_ids uuid[]; v_id uuid; v_result uuid; v_sum numeric:=0; v_amount numeric;
  v_old_comm numeric; v_movements jsonb:='[]';
  v_flag text := current_setting('app.payment_correction',true);
  x jsonb; r record; v_previous jsonb; v_memo text; v_target uuid; v_allocs jsonb:='[]';
begin
  if v_reason is null or char_length(v_reason)>1000 then
    raise exception 'a trimmed reason of at most 1000 characters is required' using errcode='invalid_parameter_value';
  end if;
  if p_type not in ('annul','correct_method','reassociate_transfer') or p_type is null then
    raise exception 'invalid correction type' using errcode='invalid_parameter_value';
  end if;
  select * into v_old from public.payments where id=p_payment_id;
  if not found then raise exception 'payment not found' using errcode='no_data_found'; end if;
  -- Settlement -> payment -> ALL old/new installments ordered by id -> ledger lock.
  select * into v_set from public.settlements where id=v_old.settlement_id for update;
  -- SAN-211: settlement -> movement -> payment, the attach order (S1-7). The movement is locked before the
  -- installments, like movement_confirm, because releasing or re-pointing its allocation recomputes its status.
  if v_old.received_movement_id is not null then
    perform 1 from public.received_movements where id=v_old.received_movement_id for update;
  end if;
  select * into v_old from public.payments where id=p_payment_id for update;
  -- SAN-221: bond before sale and installments, the order of movement_confirm. The bonds of the old and the new sale
  -- get their snapshot updated at the end; a sale's bond never changes, so the unlocked read of bond_id is safe.
  perform 1 from public.bonds where id in (select s.bond_id from public.sales s where s.id in (v_old.sale_id, p_new_sale_id))
    order by id for no key update;
  -- SAN-208: a confirmed movement payment attached to an open settlement has no commission in the ledger yet;
  -- correcting it would compensate commission never generated. Detach it first (design 5.7). A payment
  -- attached between the unlocked read and its lock is refused as well, so the caller retries.
  if v_old.status='confirmed' and v_old.received_movement_id is not null and v_old.settlement_id is not null
    and (v_set.id is distinct from v_old.settlement_id or v_set.status='open') then
    raise exception 'detach the payment from the open settlement before correcting it' using errcode='object_not_in_prerequisite_state';
  end if;
  if not (v_old.status='confirmed' or
    (p_type='annul' and v_old.status='pending_in_settlement' and v_set.status='open')) then
    raise exception 'payment is not eligible for this correction' using errcode='object_not_in_prerequisite_state';
  end if;
  -- SAN-211: a movement payment's method is the movement's, and movement facts are immutable. A cash/transfer
  -- mix-up is a wrong movement: annul (or revert) it and register the right one.
  if p_type='correct_method' and v_old.received_movement_id is not null then
    raise exception 'a movement payment keeps the movement method: annul or revert it and register the right movement'
      using errcode='invalid_parameter_value';
  end if;
  if p_type='correct_method' and (p_new_method is null or p_new_method not in ('cash','transfer') or p_new_method=v_old.payment_method) then
    raise exception 'a different valid payment method is required' using errcode='invalid_parameter_value';
  end if;
  if p_type='reassociate_transfer' then
    -- A movement payment (cash included) can be re-pointed to the right sale; it keeps its method (3.6, 5.11).
    if (v_old.payment_method<>'transfer' and v_old.received_movement_id is null) or p_new_sale_id is null or p_new_sale_id=v_old.sale_id then
      raise exception 'reassociation requires a transfer and a different sale' using errcode='invalid_parameter_value';
    end if;
    select * into v_sale from public.sales where id=p_new_sale_id for share;
    if not found then raise exception 'sale not found' using errcode='no_data_found'; end if;
    if v_sale.status<>'active' or (v_sale.campaign_id,v_sale.collector_id) is distinct from (v_old.campaign_id,v_old.collector_id) then
      raise exception 'sale must be active and have the same campaign and collector' using errcode='invalid_parameter_value';
    end if;
    -- Settled cash also carries the retained commission (commission_settled); re-pointing it would leave that
    -- retention uncompensated. Annul it (or revert the movement) and register the right one instead.
    if v_old.received_movement_id is not null and v_old.payment_method='cash' and v_old.settlement_id is not null then
      raise exception 'settled cash cannot be reassociated: annul it and register the right movement' using errcode='invalid_parameter_value';
    end if;
    v_apps:=p_applications;
  else
    select * into v_sale from public.sales where id=v_old.sale_id;
    select jsonb_agg(jsonb_build_object('installment_id',installment_id,'amount_applied',amount_applied))
      into v_apps from public.payment_installments where payment_id=p_payment_id;
  end if;
  if v_apps is null or jsonb_typeof(v_apps)<>'array' then
    raise exception 'applications must be a nonempty array' using errcode='invalid_parameter_value';
  end if;
  if jsonb_array_length(v_apps)=0 then
    raise exception 'applications must be a nonempty array' using errcode='invalid_parameter_value';
  end if;
  for x in select value from jsonb_array_elements(v_apps) loop
    begin v_id:=(x->>'installment_id')::uuid; v_amount:=(x->>'amount_applied')::numeric;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'invalid payment application' using errcode='invalid_parameter_value';
    end;
    if v_id is null or v_amount is null or v_amount<=0 or v_amount='NaN'
      or v_amount>=10000000000 or v_amount<>round(v_amount,2) or v_id=any(coalesce(v_ids,'{}')) then
      raise exception 'invalid or duplicate payment application' using errcode='invalid_parameter_value';
    end if;
    v_ids:=array_append(v_ids,v_id); v_sum:=v_sum+v_amount;
  end loop;
  if v_sum<>v_old.amount then
    raise exception 'applications must equal payment amount' using errcode='invalid_parameter_value';
  end if;
  perform i.id from public.installments i where i.id=any(v_ids) or i.id in (
    select installment_id from public.payment_installments where payment_id=p_payment_id
  ) order by i.id for update;
  -- Validate destination against ALL live reservations, not just confirmed coverage.
  if p_type='reassociate_transfer' then
    for x in select value from jsonb_array_elements(v_apps) loop
      if not exists (
        select 1 from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
        where i.id=(x->>'installment_id')::uuid and pp.sale_id=v_sale.id and pp.status='active'
          -- Live payments and unpaid proposed allocations both reserve the destination (3.2). Unlike
          -- payment_installments_guard_insert, this counts the payment's own movement proposals too: they are
          -- money still to be confirmed onto that installment, and movement_confirm would refuse them later.
          and i.status<>'annulled' and (x->>'amount_applied')::numeric<=public.movement_installment_open(i.id)
      ) then raise exception 'invalid destination installment or insufficient remaining amount' using errcode='invalid_parameter_value'; end if;
    end loop;
  end if;
  perform pg_advisory_xact_lock(hashtextextended(v_old.campaign_id::text||v_old.collector_id::text,68));
  v_old_comm:=public.payment_correction_commission(p_payment_id);
  v_previous:=jsonb_build_object('payment',to_jsonb(v_old),'applications',(
    select jsonb_agg(to_jsonb(pi)) from public.payment_installments pi where payment_id=p_payment_id));
  perform set_config('app.payment_correction',p_payment_id::text,true);
  if p_type='annul' then
    update public.payments set status='annulled',annulled_by=v_actor,annulled_at=now(),annulment_reason=v_reason
      where id=p_payment_id returning * into v_new;
    v_result:=p_payment_id;
  else
    update public.payments set status='adjusted' where id=p_payment_id;
    -- SAN-211: the replacement copies the movement facts and the draw date (3.6); reassociation keeps the method.
    insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by,replaces_payment_id,
      received_movement_id,paid_at,confirmed_at,confirmed_by,rendered_at,counts_from_date,counts_from_date_overridden)
      values(v_old.campaign_id,v_sale.id,v_old.collector_id,
        case when p_type='correct_method' then v_old.buyer_id else v_sale.buyer_id end,v_old.settlement_id,v_old.amount,
        case when p_type='correct_method' then p_new_method else v_old.payment_method end,
        v_old.payment_date,'confirmed',v_actor,p_payment_id,
        v_old.received_movement_id,v_old.paid_at,v_old.confirmed_at,v_old.confirmed_by,v_old.rendered_at,v_old.counts_from_date,v_old.counts_from_date_overridden)
      returning * into v_new;
    v_result:=v_new.id;
    insert into public.payment_installments(payment_id,installment_id,amount_applied)
      select v_result,(value->>'installment_id')::uuid,(value->>'amount_applied')::numeric
      from jsonb_array_elements(v_apps) order by value->>'installment_id';
  end if;
  -- Method changes preserve coverage and installment statuses exactly.
  if p_type<>'correct_method' and v_old.status='confirmed' then
    for r in select i.id from public.installments i where i.id=any(v_ids) or i.id in (
      select installment_id from public.payment_installments where payment_id=p_payment_id
    ) order by i.id loop
      -- SAN-194: the one helper decides pending/paid from the confirmed applications (the correction flag lets paid go back).
      perform public.installment_recompute_status(r.id);
    end loop;
    update public.bonds b set financial_status_snapshot=public.bond_financial_status_from_installments(b.id)
      where b.id in (select bond_id from public.sales where id in (v_old.sale_id,v_sale.id));
  end if;
  perform set_config('app.payment_correction',coalesce(v_flag,''),true);
  -- SAN-211: the movement allocation follows the payment. Annul releases it (the money goes back to the inbox);
  -- reassociation re-points it to the replacement. The allocation trigger recomputes the movement status.
  if v_old.received_movement_id is not null then
    with released as (
      update public.movement_allocations set status='released',released_by=v_actor,released_at=now(),release_reason=v_reason
        where payment_id=p_payment_id and status='applied' returning id
    ) select coalesce(jsonb_agg(id order by id),'[]') into v_allocs from released;
    if p_type='reassociate_transfer' then
      insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by,reason,payment_id)
      select v_old.received_movement_id,'installment',v_sale.id,i.id,i.payment_plan_id,(x.value->>'amount_applied')::numeric,'applied','manual',v_actor,v_reason,v_result
        from jsonb_array_elements(v_apps) x join public.installments i on i.id=(x.value->>'installment_id')::uuid order by i.id;
    end if;
  end if;
  -- Every compensating row uses annulment, including replacement commission credits.
  -- No principal cash/transfer ledger entries (SAN-68); zero commission writes no row.
  -- SAN-211: an unsettled confirmed payment never generated commission, so nothing is compensated (3.6).
  for r in
    select * from (
    select p_payment_id payment_id,'collector_debit' direction,v_old_comm amount,'commission_generated' original_type
      where v_old.status='confirmed' and p_type in ('annul','reassociate_transfer')
    union all select p_payment_id,'collector_credit',v_old_comm,'commission_settled'
      where v_old.status='confirmed' and v_old.payment_method='cash' and p_type in ('annul','correct_method')
    union all select v_result,'collector_debit',v_old_comm,null::text
      where p_type='correct_method' and p_new_method='cash'
    union all select v_result,'collector_credit',public.payment_correction_commission(v_result),null::text
      where p_type='reassociate_transfer'
    ) q where v_old.settlement_id is not null
  loop
    if r.amount>0 then
      v_id := public.ledger_insert_entry(
        p_campaign_id => v_old.campaign_id, p_collector_id => v_old.collector_id, p_entry_type => 'annulment',
        p_direction => r.direction, p_amount => r.amount, p_created_by => v_actor,
        p_settlement_id => v_old.settlement_id, p_payment_id => r.payment_id, p_reason => v_reason,
        p_original_entry_id => public.ledger_compensation_target(v_old.settlement_id,v_old.collector_id,r.original_type,r.amount));
      v_movements:=v_movements||jsonb_build_array(v_id);
    end if;
  end loop;
  -- SAN-107: a method change on a closed settlement moves the amount between its reference entries,
  -- so they keep adding up to total_cash / total_transfer.
  if p_type='correct_method' and v_set.status in ('closed','corrected') then
    v_memo:=case when v_old.payment_method='cash' then 'cash_settled' else 'transfer_received_by_firefighters' end;
    -- The helper derives affects_balance from the entry this annulment offsets, so a reference annulment
    -- must name its memo: without it the entry would count in the balance.
    v_target:=public.ledger_compensation_target(v_old.settlement_id,v_old.collector_id,v_memo,v_old.amount);
    if v_target is null then
      raise exception 'a reference annulment must name the reference entry it compensates' using errcode='check_violation';
    end if;
    v_id := public.ledger_insert_entry(
      p_campaign_id => v_old.campaign_id, p_collector_id => v_old.collector_id, p_entry_type => 'annulment',
      p_direction => 'collector_debit', p_amount => v_old.amount, p_created_by => v_actor,
      p_settlement_id => v_old.settlement_id, p_payment_id => p_payment_id, p_reason => v_reason,
      p_original_entry_id => v_target);
    v_movements:=v_movements||jsonb_build_array(v_id);
    v_id := public.ledger_insert_entry(
      p_campaign_id => v_old.campaign_id, p_collector_id => v_old.collector_id,
      p_entry_type => case when p_new_method='cash' then 'cash_settled' else 'transfer_received_by_firefighters' end,
      p_direction => 'collector_credit', p_amount => v_old.amount, p_created_by => v_actor,
      p_settlement_id => v_old.settlement_id, p_payment_id => v_result, p_reason => v_reason);
    v_movements:=v_movements||jsonb_build_array(v_id);
  end if;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
    values(v_actor,'payment.'||p_type,'payment',p_payment_id::text,v_previous,
      jsonb_build_object('correction_type',p_type,'affected_entity',jsonb_build_object('type','payment','id',p_payment_id),
        'related_entity',jsonb_build_object('type',case when p_type='annul' then 'settlement' else 'payment' end,
          'id',case when p_type='annul' then v_old.settlement_id else v_result end),
        'reason',v_reason,'user',v_actor,'date',now(),'previous_value',v_previous,
        'new_value',jsonb_build_object('original_status',case when p_type='annul' then 'annulled' else 'adjusted' end,
          'payment',to_jsonb(v_new),'applications',v_apps,'released_allocations',v_allocs),'generated_compensatory_movements',v_movements),
      v_reason,p_request_id);
  return v_result;
end $function$;

-- 2. (latest: 20270147000000) the campaign can go back to null only through movement_campaign_clear.
create or replace function public.received_movements_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'unidentified' then raise exception 'status is derived' using errcode = '23514'; end if;
  else
    if (new.id,new.source,new.source_ref,new.gross_amount,new.method,new.paid_at,new.operation_number,new.receiving_account,new.direction,new.registered_at)
       is distinct from (old.id,old.source,old.source_ref,old.gross_amount,old.method,old.paid_at,old.operation_number,old.receiving_account,old.direction,old.registered_at) then
      raise exception 'movement facts are immutable' using errcode = '23001';
    end if;
    if new.status is distinct from old.status and current_setting('app.movement_status', true) is distinct from new.id::text then
      raise exception 'status is derived' using errcode = '23001';
    end if;
    if array_position(array['unverified','declared','authenticated','provider_confirmed','statement_confirmed'], new.verification)
       < array_position(array['unverified','declared','authenticated','provider_confirmed','statement_confirmed'], old.verification) then
      raise exception 'verification cannot be lowered' using errcode = '23514';
    end if;
    if old.reversed_at is not null and (new.reversed_at,new.reversed_by,new.reversal_reason) is distinct from
       (old.reversed_at,old.reversed_by,old.reversal_reason) then
      raise exception 'reversal is immutable' using errcode = '23001';
    end if;
    if old.campaign_id is not null and new.campaign_id is distinct from old.campaign_id
      and not (new.campaign_id is null and current_setting('app.movement_campaign',true) is not distinct from old.id::text) then
      raise exception 'movement campaign is immutable' using errcode = '23001';
    end if;
  end if;
  return new;
end $function$;

create function public.movement_campaign_clear(p_movement_id uuid, p_reason text, p_request_id text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := public.current_profile_id(); m public.received_movements; v_reason text := nullif(btrim(p_reason),'');
  v_result jsonb; v_flag text;
begin
  if not coalesce(public.has_permission('movement.identify'),false) then
    raise exception 'permission denied: movement.identify is required' using errcode='42501';
  end if;
  if v_reason is null or char_length(v_reason) > 1000 or nullif(btrim(p_request_id),'') is null or char_length(p_request_id) > 1000 then
    raise exception 'invalid reason or request id' using errcode='22023';
  end if;
  select * into m from public.received_movements where id=p_movement_id for update;
  if not found then raise exception 'movement not found' using errcode='P0002'; end if;
  select new_value into v_result from public.audit_log where action='movement.campaign_clear' and entity_id=p_movement_id::text
    and request_id=p_request_id order by created_at,id limit 1;
  if found then return v_result; end if;
  if m.campaign_id is null then raise exception 'movement has no campaign' using errcode='55000'; end if;
  if m.reversed_at is not null
    or exists (select 1 from public.movement_allocations where movement_id=m.id and status in ('proposed','applied'))
    or exists (select 1 from public.payments where received_movement_id=m.id and status not in ('annulled','adjusted')) then
    raise exception 'movement campaign is in use' using errcode='55000';
  end if;
  -- A matched or conflicting claim points at a sale of this campaign: it is resolved or withdrawn first. The claim
  -- flows lock the movement before the claim, so none can match while this one holds it.
  if exists (select 1 from public.movement_claims where movement_id=m.id and status in ('matched','conflict')) then
    raise exception 'movement has open claims' using errcode='55000';
  end if;
  v_flag := current_setting('app.movement_campaign',true);
  perform set_config('app.movement_campaign',m.id::text,true);
  update public.received_movements set campaign_id=null where id=m.id;
  perform set_config('app.movement_campaign',coalesce(v_flag,''),true);
  v_result := jsonb_build_object('movement_id',m.id,'campaign_id',null);
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
    values(v_actor,'movement.campaign_clear','received_movement',m.id::text,jsonb_build_object('campaign_id',m.campaign_id),
      v_result,v_reason,p_request_id);
  return v_result;
end $$;
revoke all on function public.movement_campaign_clear(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.movement_campaign_clear(uuid,text,text) to authenticated;
