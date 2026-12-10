-- SAN-208: settlement totals and close include attached confirmed movement payments.
CREATE OR REPLACE FUNCTION public.settlement_totals(p_settlement_id uuid)
 RETURNS TABLE(total_cash numeric, total_transfer numeric, total_amount numeric, commission_amount numeric, commission_paid_amount numeric, net_to_firefighters numeric, collector_credit_balance numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_collector_id uuid;
  v_campaign_id uuid;
  v_open boolean;
begin
  select collector_id, campaign_id, status = 'open' into v_collector_id, v_campaign_id, v_open from public.settlements where id = p_settlement_id;
  if v_collector_id is null
    or not (public.settlement_can_read() or public.payment_settlement_is_own_collector(v_collector_id)) then
    raise exception 'permission denied: settlement.view is required' using errcode = 'insufficient_privilege';
  end if;
  return query
  with payments as (
    -- Attached confirmed (movement) payments count only while the settlement is open. Once it is closed every
    -- payment is confirmed and its commission is already in the ledger, so a closed settlement keeps the
    -- historical result (no live amounts, balance = ledger) instead of counting its commission twice.
    select * from public.payments where settlement_id = p_settlement_id
      and (status = 'pending_in_settlement' or (status = 'confirmed' and v_open))
  ), applications as (
    select p.*, pi.installment_id, pi.amount_applied, i.installment_number, i.amount installment_amount,
      s.payment_mode, pp.installment_count
    from payments p join public.payment_installments pi on pi.payment_id = p.id
    join public.installments i on i.id = pi.installment_id join public.sales s on s.id = p.sale_id
    join public.payment_plans pp on pp.id = i.payment_plan_id
  ), commissions as (
    select a.*, public.settlement_application_commission(a.campaign_id, a.collector_id, a.payment_date,
      a.payment_mode, a.installment_number, a.installment_count, a.amount_applied, a.installment_amount) commission
    from applications a
  ), amounts as (
    select coalesce(sum(amount) filter (where payment_method = 'cash'), 0) cash,
      coalesce(sum(amount) filter (where payment_method = 'transfer'), 0) transfer,
      coalesce(sum(amount), 0) total from payments
  ), commission_totals as (
    select coalesce(sum(commission), 0) generated,
      coalesce(sum(commission) filter (where payment_method = 'cash'), 0) paid from commissions
  )
  select a.cash, a.transfer, a.total, c.generated, c.paid, a.total - c.paid,
    coalesce((
      select sum(public.ledger_signed_amount(status, direction, amount, affects_balance))
      from public.collector_ledger_entries
      where campaign_id = v_campaign_id and collector_id = v_collector_id
    ), 0) + c.generated - c.paid
  from amounts a cross join commission_totals c;
end $function$;

CREATE OR REPLACE FUNCTION public.settlement_close(p_settlement_id uuid, p_request_id text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := public.settlement_require_actor('settlement.close');
  v_set public.settlements;
  v_tot record;
  r record;
  v_unprocessed bigint;
begin
  select * into v_set from public.settlements where id = p_settlement_id for update;
  if not found then raise exception 'settlement % not found', p_settlement_id using errcode = 'no_data_found'; end if;
  if v_set.status <> 'open' then raise exception 'settlement must be open' using errcode = 'object_not_in_prerequisite_state'; end if;
  if not exists (select 1 from public.payments where settlement_id = p_settlement_id and status in ('pending_in_settlement', 'confirmed')) then
    raise exception 'settlement has no attached payments' using errcode = 'object_not_in_prerequisite_state';
  end if;
  perform p.id from public.payments p
    where p.settlement_id = p_settlement_id and p.status in ('pending_in_settlement', 'confirmed')
    order by p.id for update;
  perform i.id from public.installments i
    join public.payment_installments pi on pi.installment_id = i.id
    join public.payments p on p.id = pi.payment_id
    where p.settlement_id = p_settlement_id order by i.id for update of i;
  perform pg_advisory_xact_lock(hashtextextended(v_set.campaign_id::text || v_set.collector_id::text, 68));
  -- SAN-156: a collector-submitted draft of THIS collector in THIS campaign blocks the close until the operator
  -- includes it in a settlement or rejects it. Other collectors/campaigns never block. The check runs after the
  -- settlement, payment and installment locks and the collector advisory lock (lock order unchanged). A draft that
  -- commits after this check is not lost or half-applied: it stays a draft (not part of this settlement) and
  -- blocks the collector's next close instead.
  select count(*) into v_unprocessed from public.payments p
    where p.campaign_id = v_set.campaign_id and p.collector_id = v_set.collector_id
      and p.status = 'draft' and p.submitted_by_collector;
  if v_unprocessed > 0 then
    raise exception 'settlement has % unprocessed collector payments', v_unprocessed
      using errcode = 'FF156', detail = v_unprocessed::text,
        hint = 'include each submitted payment in the settlement or reject it before closing';
  end if;
  select * into v_tot from public.settlement_totals(p_settlement_id);
  update public.payments set status = 'confirmed', rendered_at = now()
    where settlement_id = p_settlement_id and status = 'pending_in_settlement';
  update public.payments set rendered_at = now()
    where settlement_id = p_settlement_id and status = 'confirmed' and rendered_at is null;
  -- SAN-194: the one helper derives pending/paid from the now confirmed applications (partial payments stay pending).
  for r in select distinct i.id from public.installments i
    join public.payment_installments pi on pi.installment_id = i.id join public.payments p on p.id = pi.payment_id
    where p.settlement_id = p_settlement_id order by i.id loop
    perform public.installment_recompute_status(r.id);
  end loop;
  update public.bonds b set financial_status_snapshot = public.bond_financial_status_from_installments(b.id)
  where id in (select s.bond_id from public.sales s join public.payments p on p.sale_id = s.id
    where p.settlement_id = p_settlement_id and s.status = 'active');
  update public.settlements set total_cash = v_tot.total_cash, total_transfer = v_tot.total_transfer,
    total_amount = v_tot.total_amount, commission_amount = v_tot.commission_amount,
    commission_paid_amount = v_tot.commission_paid_amount, net_to_firefighters = v_tot.net_to_firefighters,
    collector_balance_at_close = v_tot.collector_credit_balance,
    status = 'closed', closed_at = now(), closed_by = v_actor where id = p_settlement_id;
  if v_tot.commission_amount > 0 then
    perform public.ledger_insert_entry(
      p_campaign_id => v_set.campaign_id, p_collector_id => v_set.collector_id, p_entry_type => 'commission_generated',
      p_direction => 'collector_credit', p_amount => v_tot.commission_amount, p_created_by => v_actor, p_settlement_id => p_settlement_id);
  end if;
  if v_tot.commission_paid_amount > 0 then
    perform public.ledger_insert_entry(
      p_campaign_id => v_set.campaign_id, p_collector_id => v_set.collector_id, p_entry_type => 'commission_settled',
      p_direction => 'collector_debit', p_amount => v_tot.commission_paid_amount, p_created_by => v_actor, p_settlement_id => p_settlement_id);
  end if;
  -- Reference entries: what the collector handed in and what reached Firefighters by transfer.
  if v_tot.total_cash > 0 then
    perform public.ledger_insert_entry(
      p_campaign_id => v_set.campaign_id, p_collector_id => v_set.collector_id, p_entry_type => 'cash_settled',
      p_direction => 'collector_credit', p_amount => v_tot.total_cash, p_created_by => v_actor, p_settlement_id => p_settlement_id);
  end if;
  if v_tot.total_transfer > 0 then
    perform public.ledger_insert_entry(
      p_campaign_id => v_set.campaign_id, p_collector_id => v_set.collector_id, p_entry_type => 'transfer_received_by_firefighters',
      p_direction => 'collector_credit', p_amount => v_tot.total_transfer, p_created_by => v_actor, p_settlement_id => p_settlement_id);
  end if;
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value, request_id)
  values (v_actor, 'settlement.close', 'settlement', p_settlement_id::text,
    jsonb_build_object('status', 'closed', 'total_amount', v_tot.total_amount), p_request_id);
end $function$;

-- Latest definition: 20270142000000_installment_status_facts_only.sql. Only the SAN-208 guard is new.
CREATE OR REPLACE FUNCTION public.payment_apply_correction(p_type text, p_payment_id uuid, p_new_method text, p_new_sale_id uuid, p_applications jsonb, p_reason text, p_request_id text)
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
  x jsonb; r record; v_previous jsonb; v_memo text; v_target uuid;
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
  select * into v_old from public.payments where id=p_payment_id for update;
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
  if p_type='correct_method' and (p_new_method is null or p_new_method not in ('cash','transfer') or p_new_method=v_old.payment_method) then
    raise exception 'a different valid payment method is required' using errcode='invalid_parameter_value';
  end if;
  if p_type='reassociate_transfer' then
    if v_old.payment_method<>'transfer' or p_new_sale_id is null or p_new_sale_id=v_old.sale_id then
      raise exception 'reassociation requires a transfer and a different sale' using errcode='invalid_parameter_value';
    end if;
    select * into v_sale from public.sales where id=p_new_sale_id for share;
    if not found then raise exception 'sale not found' using errcode='no_data_found'; end if;
    if v_sale.status<>'active' or (v_sale.campaign_id,v_sale.collector_id) is distinct from (v_old.campaign_id,v_old.collector_id) then
      raise exception 'sale must be active and have the same campaign and collector' using errcode='invalid_parameter_value';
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
          and i.status<>'annulled' and (x->>'amount_applied')::numeric<=i.amount-coalesce((
            select sum(pi.amount_applied) from public.payment_installments pi
            join public.payments p on p.id=pi.payment_id where pi.installment_id=i.id
              and p.status not in ('annulled','adjusted')
          ),0)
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
    insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by,replaces_payment_id)
      values(v_old.campaign_id,v_sale.id,v_old.collector_id,
        case when p_type='correct_method' then v_old.buyer_id else v_sale.buyer_id end,v_old.settlement_id,v_old.amount,
        case when p_type='correct_method' then p_new_method else 'transfer' end,
        v_old.payment_date,'confirmed',v_actor,p_payment_id) returning * into v_new;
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
  -- Every compensating row uses annulment, including replacement commission credits.
  -- No principal cash/transfer ledger entries (SAN-68); zero commission writes no row.
  for r in
    select p_payment_id payment_id,'collector_debit' direction,v_old_comm amount,'commission_generated' original_type
      where v_old.status='confirmed' and p_type in ('annul','reassociate_transfer')
    union all select p_payment_id,'collector_credit',v_old_comm,'commission_settled'
      where v_old.status='confirmed' and v_old.payment_method='cash' and p_type in ('annul','correct_method')
    union all select v_result,'collector_debit',v_old_comm,null::text
      where p_type='correct_method' and p_new_method='cash'
    union all select v_result,'collector_credit',public.payment_correction_commission(v_result),null::text
      where p_type='reassociate_transfer'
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
          'payment',to_jsonb(v_new),'applications',v_apps),'generated_compensatory_movements',v_movements),
      v_reason,p_request_id);
  return v_result;
end $function$;

create function public.settlement_attach_confirmed_payments(p_settlement_id uuid, p_payment_ids uuid[], p_request_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.settlement_require_actor('settlement.update_open');
  v_set public.settlements; v_result jsonb; r record; v_count integer; v_movements uuid[];
begin
  perform public.settlement_require_actor('payment.create');
  if p_request_id is null or p_request_id <> btrim(p_request_id) or length(p_request_id) not between 1 and 1000 then
    raise exception 'invalid request id' using errcode='22023';
  end if;
  select * into v_set from public.settlements where id=p_settlement_id for update;
  if not found then raise exception 'settlement not found' using errcode='P0002'; end if;
  select new_value into v_result from public.audit_log where action='settlement.attach' and entity_id=p_settlement_id::text and request_id=p_request_id and actor_user_id=v_actor order by created_at,id limit 1;
  if found then return v_result; end if;
  if v_set.status <> 'open' then raise exception 'settlement must be open' using errcode='55000'; end if;
  if coalesce(cardinality(p_payment_ids),0)=0 or array_position(p_payment_ids,null) is not null or
    cardinality(p_payment_ids) <> (select count(distinct x) from unnest(p_payment_ids) x) then
    raise exception 'payment ids must be nonempty and unique' using errcode='22023';
  end if;
  -- Lock order (design 3.7): settlement -> movements -> payments. A payment's movement and method never
  -- change, so the cash movements are read before the payment lock and everything is revalidated after it.
  select coalesce(array_agg(distinct p.received_movement_id),'{}') into v_movements from public.payments p
    where p.id=any(p_payment_ids) and p.payment_method='cash' and p.received_movement_id is not null;
  perform m.id from public.received_movements m where m.id=any(v_movements) order by m.id for update;
  perform p.id from public.payments p where p.id=any(p_payment_ids) or p.received_movement_id=any(v_movements)
    order by p.id for update;
  select count(*) into v_count from public.payments p where p.id=any(p_payment_ids) and p.status='confirmed'
    and p.received_movement_id is not null and p.settlement_id is null
    and p.collector_id=v_set.collector_id and p.campaign_id=v_set.campaign_id;
  if v_count <> cardinality(p_payment_ids) then raise exception 'payment is not attachable' using errcode='22023'; end if;
  if exists (select 1 from public.received_movements m where m.id=any(v_movements)
      and m.collector_id is not null and m.collector_id <> v_set.collector_id) then
    raise exception 'cash movement collector does not match settlement' using errcode='22023';
  end if;
  -- Cash custody belongs to the movement: every unsettled confirmed payment of it comes in together.
  -- Payments of the movement already in another settlement (an earlier tranche) do not block.
  if exists (select 1 from public.payments p where p.received_movement_id=any(v_movements)
      and p.status='confirmed' and p.settlement_id is null and not (p.id=any(p_payment_ids))) then
    raise exception 'all cash movement payments must be attached together' using errcode='22023';
  end if;
  update public.payments set settlement_id=p_settlement_id where id=any(p_payment_ids);
  for r in select id from public.payments where id=any(p_payment_ids) order by id loop
    insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,request_id)
    values(v_actor,'settlement.attach_payment','payment',r.id::text,jsonb_build_object('settlement_id',p_settlement_id),p_request_id);
  end loop;
  -- Only cash still held by the collector changes hands; cash already with Bomberos (entered by
  -- administración, or received with an earlier tranche) keeps its custody and collector.
  for r in select m.id from public.received_movements m where m.id=any(v_movements) and m.custody='collector' order by m.id loop
    update public.received_movements set custody='bomberos' where id=r.id;
    insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,request_id)
    values(v_actor,'movement.cash_received','received_movement',r.id::text,jsonb_build_object('settlement_id',p_settlement_id,'custody','bomberos'),p_request_id);
  end loop;
  select jsonb_build_object('settlement_id',p_settlement_id,'payment_ids',jsonb_agg(id order by id)) into v_result from public.payments where id=any(p_payment_ids);
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,request_id)
  values(v_actor,'settlement.attach','settlement',p_settlement_id::text,v_result,p_request_id);
  return v_result;
end $$;

create function public.settlement_detach_confirmed_payment(p_settlement_id uuid,p_payment_id uuid,p_reason text,p_request_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.settlement_require_actor('settlement.update_open');
  v_set public.settlements; v_payment public.payments; v_result jsonb; r record; v_ids uuid[]; v_movement uuid;
  v_reason text := nullif(btrim(p_reason),'');
begin
  if p_request_id is null or p_request_id <> btrim(p_request_id) or length(p_request_id) not between 1 and 1000 then raise exception 'invalid request id' using errcode='22023'; end if;
  select * into v_set from public.settlements where id=p_settlement_id for update;
  if not found then raise exception 'settlement not found' using errcode='P0002'; end if;
  select new_value into v_result from public.audit_log where action='settlement.detach' and entity_id=p_settlement_id::text and request_id=p_request_id and actor_user_id=v_actor order by created_at,id limit 1;
  if found then return v_result; end if;
  if v_set.status <> 'open' then raise exception 'settlement must be open' using errcode='55000'; end if;
  if v_reason is null or char_length(v_reason)>1000 then raise exception 'reason required' using errcode='22023'; end if;
  -- Lock order: settlement -> movement -> payments (movement and method of a payment never change).
  select * into v_payment from public.payments where id=p_payment_id;
  if found and v_payment.payment_method='cash' then
    v_movement := v_payment.received_movement_id;
    perform 1 from public.received_movements where id=v_movement for update;
  end if;
  perform p.id from public.payments p where p.id=p_payment_id or p.received_movement_id=v_movement order by p.id for update;
  select * into v_payment from public.payments where id=p_payment_id;
  if not found or v_payment.status <> 'confirmed' or v_payment.received_movement_id is null or v_payment.settlement_id is distinct from p_settlement_id then raise exception 'payment is not attached' using errcode='22023'; end if;
  if v_movement is not null then
    select array_agg(id order by id) into v_ids from public.payments where received_movement_id=v_movement and settlement_id=p_settlement_id and status='confirmed';
  else v_ids:=array[p_payment_id]; end if;
  update public.payments set settlement_id=null where id=any(v_ids);
  for r in select unnest(v_ids) id loop
    insert into public.audit_log(actor_user_id,action,entity_type,entity_id,reason,new_value,request_id)
    values(v_actor,'settlement.detach_payment','payment',r.id::text,v_reason,jsonb_build_object('settlement_id',p_settlement_id),p_request_id);
  end loop;
  -- Custody goes back to the collector only when an attach took it (more cash_received than cash_returned
  -- for the movement) and no live payment of the movement remains in any settlement.
  if v_movement is not null
    and exists (select 1 from public.received_movements where id=v_movement and custody='bomberos')
    and not exists (select 1 from public.payments where received_movement_id=v_movement and settlement_id is not null
      and status not in ('annulled','adjusted'))
    and (select count(*) filter (where action='movement.cash_received') - count(*) filter (where action='movement.cash_returned')
      from public.audit_log where entity_type='received_movement' and entity_id=v_movement::text
        and action in ('movement.cash_received','movement.cash_returned')) > 0 then
    update public.received_movements set custody='collector' where id=v_movement;
    insert into public.audit_log(actor_user_id,action,entity_type,entity_id,reason,new_value,request_id)
    values(v_actor,'movement.cash_returned','received_movement',v_movement::text,v_reason,jsonb_build_object('settlement_id',p_settlement_id,'custody','collector'),p_request_id);
  end if;
  v_result:=jsonb_build_object('settlement_id',p_settlement_id,'payment_ids',to_jsonb(v_ids));
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,reason,new_value,request_id)
  values(v_actor,'settlement.detach','settlement',p_settlement_id::text,v_reason,v_result,p_request_id);
  return v_result;
end $$;

create function public.settlement_attachable_payments(p_settlement_id uuid)
returns table(payment_id uuid,sale_id uuid,bond_number integer,method text,amount numeric,payment_date date,paid_at timestamptz,confirmed_at timestamptz,operation_number text,age_days integer,estimated_commission numeric,received_movement_id uuid)
language plpgsql stable security definer set search_path = '' as $$
declare v_set public.settlements;
begin
  if not public.settlement_can_read() then raise exception 'settlement.view required' using errcode='42501'; end if;
  select * into v_set from public.settlements where id=p_settlement_id;
  if not found then raise exception 'settlement not found' using errcode='P0002'; end if;
  return query select p.id,p.sale_id,
    (select min(n.number_value)::integer from public.bond_numbers n where n.bond_id=s.bond_id and n.number_kind='base'),
    p.payment_method,p.amount,p.payment_date,p.paid_at,p.confirmed_at,m.operation_number,
    ((now() at time zone 'America/Argentina/Buenos_Aires')::date-p.payment_date)::integer,
    coalesce((select sum(public.settlement_application_commission(p.campaign_id,p.collector_id,p.payment_date,s.payment_mode,i.installment_number,pp.installment_count,pi.amount_applied,i.amount))
      from public.payment_installments pi join public.installments i on i.id=pi.installment_id join public.payment_plans pp on pp.id=i.payment_plan_id where pi.payment_id=p.id),0),p.received_movement_id
    from public.payments p join public.sales s on s.id=p.sale_id join public.received_movements m on m.id=p.received_movement_id
    where p.status='confirmed' and p.settlement_id is null and p.campaign_id=v_set.campaign_id and p.collector_id=v_set.collector_id
    order by p.payment_date,p.id;
end $$;
revoke all on function public.settlement_attach_confirmed_payments(uuid,uuid[],text) from public,anon,authenticated,service_role;
revoke all on function public.settlement_detach_confirmed_payment(uuid,uuid,text,text) from public,anon,authenticated,service_role;
revoke all on function public.settlement_attachable_payments(uuid) from public,anon,authenticated,service_role;
grant execute on function public.settlement_attach_confirmed_payments(uuid,uuid[],text) to authenticated;
grant execute on function public.settlement_detach_confirmed_payment(uuid,uuid,text,text) to authenticated;
grant execute on function public.settlement_attachable_payments(uuid) to authenticated;

-- Expose only the operation number needed by the settlement note, including to settlement
-- readers who do not have access to the received-money inbox.
create function public.settlement_print_operations(p_settlement_id uuid)
returns table(payment_id uuid,operation_number text)
language plpgsql stable security definer set search_path = '' as $$
declare v_collector uuid;
begin
  select collector_id into v_collector from public.settlements where id=p_settlement_id;
  if v_collector is null or not (public.settlement_can_read() or public.payment_settlement_is_own_collector(v_collector)) then
    raise exception 'permission denied: settlement.view is required' using errcode='42501';
  end if;
  return query select p.id,m.operation_number from public.payments p
    join public.received_movements m on m.id=p.received_movement_id
    where p.settlement_id=p_settlement_id and p.payment_method='transfer' and p.status in ('pending_in_settlement','confirmed')
    order by p.id;
end $$;
revoke all on function public.settlement_print_operations(uuid) from public,anon,authenticated,service_role;
grant execute on function public.settlement_print_operations(uuid) to authenticated;
