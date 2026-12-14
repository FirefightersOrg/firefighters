-- SAN-226: one lock order for bond and sale (follow-up of the review of #247).
-- movement_confirm locks bond -> sale -> installments. sale_apply_correction (sale_correct_buyer and
-- sale_correct_collector) locked sale -> installments -> bond, and sale_mark_uncollectible / sale_revert_uncollectible
-- locked sale -> bond, so each could deadlock (40P01) against a confirmation on the same sale. All three now lock the
-- sale's bond first. Nothing else changes.

create or replace function public.sale_apply_correction(p_sale_id uuid, p_target_id uuid, p_kind text, p_reason text, p_request_id text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := public.settlement_require_actor('sale.correct');
  v_reason text := nullif(btrim(p_reason),'');
  v_old public.sales; v_new public.sales; v_note public.delivery_notes;
  v_payments uuid[]; v_current uuid[]; v_collector uuid;
  v_previous jsonb; v_next jsonb; v_movements jsonb := '[]';
  v_flag text := current_setting('app.sale_correction',true);
  v_amount numeric; v_commission numeric; v_id uuid; p record; r record;
begin
  if v_reason is null or char_length(v_reason)>1000 or p_target_id is null
    or p_kind is null or p_kind not in ('buyer','collector') then
    raise exception 'invalid correction or reason (1..1000 characters)' using errcode='invalid_parameter_value';
  end if;
  select * into v_old from public.sales where id=p_sale_id;
  if not found then raise exception 'sale not found' using errcode='no_data_found'; end if;
  -- Lock every existing campaign settlement: admission takes settlement then sale SHARE.
  -- New settlements can appear meanwhile; the payment-id recheck below refuses that race.
  -- NO KEY UPDATE still serializes state changes/admission, but permits FK KEY SHARE
  -- from existing manual ledger services (which may already hold a ledger lock).
  -- A collector correction may move commission between collectors, so it serializes against
  -- every settlement of the campaign. A buyer correction touches no payment or ledger row:
  -- it only locks the settlements of this sale's own payments (review of #72).
  if p_kind='collector' then
    perform id from public.settlements where campaign_id=v_old.campaign_id order by id for no key update;
  else
    perform s.id from public.settlements s
    where s.id in (select pay.settlement_id from public.payments pay where pay.sale_id=p_sale_id)
    order by s.id for no key update;
  end if;
  select coalesce(array_agg(id order by id),'{}') into v_payments from public.payments where sale_id=p_sale_id;
  perform id from public.payments where id=any(v_payments) order by id for no key update;
  -- SAN-226: bond before sale and installments, the order of movement_confirm (bond -> sale -> installments). A
  -- sale's bond never changes, so the unlocked read of v_old.bond_id is safe; the later bond lock is a no-op.
  perform 1 from public.bonds where id=v_old.bond_id for update;
  select * into v_old from public.sales where id=p_sale_id for update;
  select coalesce(array_agg(id order by id),'{}') into v_current from public.payments where sale_id=p_sale_id;
  if v_current is distinct from v_payments then
    raise exception 'sale payments changed; reload and retry' using errcode='object_not_in_prerequisite_state';
  end if;
  if v_old.status<>'active' then raise exception 'sale must be active' using errcode='object_not_in_prerequisite_state'; end if;
  perform i.id from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
    where pp.sale_id=p_sale_id order by i.id for update of i;
  if p_kind='buyer' then
    perform 1 from public.buyers where id=p_target_id for share;
    if not found then raise exception 'buyer not found' using errcode='no_data_found'; end if;
    if v_old.buyer_id=p_target_id then raise exception 'buyer must differ' using errcode='invalid_parameter_value'; end if;
  else
    perform public.delivery_require_collector(p_target_id);
    if v_old.collector_id=p_target_id then raise exception 'collector must differ' using errcode='invalid_parameter_value'; end if;
    if exists(select 1 from public.payments pay join public.settlements s on s.id=pay.settlement_id
      where pay.sale_id=p_sale_id and s.status='open' and pay.status not in ('annulled','adjusted')) then
      raise exception 'remove payments from open settlements before correcting the collector' using errcode='object_not_in_prerequisite_state';
    end if;
    -- Draft payments are immutable historical parties too; remove/correct them first.
    if exists(select 1 from public.payments where sale_id=p_sale_id and status='draft') then
      raise exception 'resolve draft payments before correcting the collector' using errcode='object_not_in_prerequisite_state';
    end if;
    for v_collector in select distinct c from unnest(array[v_old.collector_id,p_target_id]) c order by c loop
      perform pg_advisory_xact_lock(hashtextextended(v_old.campaign_id::text||v_collector::text,68));
    end loop;
  end if;
  perform 1 from public.bonds where id=v_old.bond_id for update;
  if not exists(select 1 from public.bonds where id=v_old.bond_id and commercial_status='sold') then
    raise exception 'sale bond must be sold' using errcode='object_not_in_prerequisite_state';
  end if;
  v_previous:=jsonb_build_object('sale',to_jsonb(v_old),'buyer',(
    select to_jsonb(b) from public.buyers b where id=v_old.buyer_id));
  perform set_config('app.sale_correction',p_sale_id::text,true);
  if p_kind='collector' then
    for p in select * from public.payments where sale_id=p_sale_id and status='confirmed' order by id loop
      -- SAN-71 helper supplies original attribution on the first move; subsequent moves
      -- use the sale's current collector, not the immutable payment collector.
      if p.collector_id=v_old.collector_id then
        v_commission:=public.payment_correction_commission(p.id);
      else
        select coalesce(sum(public.settlement_application_commission(p.campaign_id,v_old.collector_id,
          p.payment_date,v_old.payment_mode,i.installment_number,pp.installment_count,pi.amount_applied,i.amount)),0)
          into v_commission from public.payment_installments pi join public.installments i on i.id=pi.installment_id
          join public.payment_plans pp on pp.id=i.payment_plan_id where pi.payment_id=p.id;
      end if;
      select coalesce(sum(public.settlement_application_commission(p.campaign_id,p_target_id,
        p.payment_date,v_old.payment_mode,i.installment_number,pp.installment_count,pi.amount_applied,i.amount)),0)
        into v_amount from public.payment_installments pi join public.installments i on i.id=pi.installment_id
        join public.payment_plans pp on pp.id=i.payment_plan_id where pi.payment_id=p.id;
      for r in
        select v_old.collector_id collector,'collector_debit' direction,v_commission amount,'commission_generated' original_type
        union all select v_old.collector_id,'collector_credit',v_commission,'commission_settled' where p.payment_method='cash'
        union all select p_target_id,'collector_credit',v_amount,null::text
        union all select p_target_id,'collector_debit',v_amount,null::text where p.payment_method='cash'
      loop
        if r.amount>0 then
          v_id := public.ledger_insert_entry(
            p_campaign_id => v_old.campaign_id, p_collector_id => r.collector, p_entry_type => 'annulment',
            p_direction => r.direction, p_amount => r.amount, p_created_by => v_actor,
            p_corrects_sale_id => p_sale_id, p_reason => v_reason,
            p_original_entry_id => public.ledger_compensation_target(p.settlement_id,r.collector,r.original_type,r.amount));
          v_movements:=v_movements||jsonb_build_array(v_id);
        end if;
      end loop;
    end loop;
    v_note:=public.delivery_issue_note(v_old.campaign_id,p_target_id,v_actor,v_reason,'reassignment');
    update public.bond_assignments set status='reassigned' where bond_id=v_old.bond_id and status='active';
    insert into public.bond_assignments(campaign_id,bond_id,collector_id,assignment_type,status,created_by,delivery_note_id)
      values(v_old.campaign_id,v_old.bond_id,p_target_id,'reassignment','active',v_actor,v_note.id);
  end if;
  update public.sales set buyer_id=case when p_kind='buyer' then p_target_id else buyer_id end,
    collector_id=case when p_kind='collector' then p_target_id else collector_id end
    where id=p_sale_id returning * into v_new;
  update public.bonds set current_buyer_id=v_new.buyer_id,current_collector_id=v_new.collector_id where id=v_old.bond_id;
  v_next:=jsonb_build_object('sale',to_jsonb(v_new),'buyer',(
    select to_jsonb(b) from public.buyers b where id=v_new.buyer_id),'delivery_note_id',v_note.id);
  perform public.correction_audit(v_actor,'correct_'||p_kind,'sale',p_sale_id,
    jsonb_build_object('type','bond','id',v_old.bond_id),v_reason,v_previous,v_next,v_movements,p_request_id);
  perform set_config('app.sale_correction',coalesce(v_flag,''),true);
end $function$;

create or replace function public.sale_mark_uncollectible(p_sale_id uuid, p_reason text, p_request_id text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := public.bond_require_actor('sale.mark_uncollectible');
  v_reason text := nullif(btrim(p_reason), '');
  v_sale public.sales;
  v_old_status text;
  v_new_status text;
begin
  if p_sale_id is null or v_reason is null or char_length(v_reason) > 1000 then
    raise exception 'sale id and reason (1..1000 characters) are required'
      using errcode = 'invalid_parameter_value';
  end if;
  -- SAN-226: bond before sale, the order of movement_confirm. A sale's bond never changes.
  perform 1 from public.bonds where id = (select s.bond_id from public.sales s where s.id = p_sale_id) for update;
  select * into v_sale from public.sales where id = p_sale_id for update;
  if not found then
    raise exception 'sale not found' using errcode = 'no_data_found';
  end if;
  if v_sale.status <> 'active' then
    raise exception 'only an active sale can be marked uncollectible (status: %)', v_sale.status
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  if v_sale.uncollectible_at is not null then
    raise exception 'sale is already marked uncollectible'
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  select financial_status_snapshot into v_old_status from public.bonds where id = v_sale.bond_id for update;

  update public.sales
  set uncollectible_at = now(), uncollectible_by = v_actor, uncollectible_reason = v_reason
  where id = p_sale_id;
  v_new_status := public.bond_financial_status_from_installments(v_sale.bond_id);
  update public.bonds set financial_status_snapshot = v_new_status where id = v_sale.bond_id;

  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, old_value, new_value, reason, request_id)
  values (v_actor, 'sale.mark_uncollectible', 'sale', p_sale_id::text,
    jsonb_build_object('campaign_id', v_sale.campaign_id, 'bond_id', v_sale.bond_id,
      'financial_status_snapshot', v_old_status, 'uncollectible', false),
    jsonb_build_object('campaign_id', v_sale.campaign_id, 'bond_id', v_sale.bond_id,
      'financial_status_snapshot', v_new_status, 'uncollectible', true, 'reason', v_reason),
    v_reason, p_request_id);
end;
$function$;

create or replace function public.sale_revert_uncollectible(p_sale_id uuid, p_reason text, p_request_id text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := public.bond_require_actor('sale.revert_uncollectible');
  v_reason text := nullif(btrim(p_reason), '');
  v_sale public.sales;
  v_old_status text;
  v_new_status text;
begin
  if p_sale_id is null or v_reason is null or char_length(v_reason) > 1000 then
    raise exception 'sale id and reason (1..1000 characters) are required'
      using errcode = 'invalid_parameter_value';
  end if;
  -- Lock order sale -> bond, the same as marking and as payment admission.
  -- SAN-226: bond before sale, the order of movement_confirm. A sale's bond never changes.
  perform 1 from public.bonds where id = (select s.bond_id from public.sales s where s.id = p_sale_id) for update;
  select * into v_sale from public.sales where id = p_sale_id for update;
  if not found then
    raise exception 'sale not found' using errcode = 'no_data_found';
  end if;
  if v_sale.status <> 'active' then
    raise exception 'only an active sale can have its uncollectible mark reverted (status: %)', v_sale.status
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  if v_sale.uncollectible_at is null then
    raise exception 'sale is not marked uncollectible' using errcode = 'object_not_in_prerequisite_state';
  end if;
  select financial_status_snapshot into v_old_status from public.bonds where id = v_sale.bond_id for update;

  perform set_config('app.uncollectible_revert', p_sale_id::text, true);
  update public.sales
  set uncollectible_at = null, uncollectible_by = null, uncollectible_reason = null
  where id = p_sale_id;
  perform set_config('app.uncollectible_revert', '', true);
  v_new_status := public.bond_financial_status_from_installments(v_sale.bond_id);
  update public.bonds set financial_status_snapshot = v_new_status where id = v_sale.bond_id;

  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, old_value, new_value, reason, request_id)
  values (v_actor, 'sale.revert_uncollectible', 'sale', p_sale_id::text,
    jsonb_build_object('campaign_id', v_sale.campaign_id, 'bond_id', v_sale.bond_id,
      'financial_status_snapshot', v_old_status, 'uncollectible', true,
      'uncollectible_at', v_sale.uncollectible_at, 'uncollectible_by', v_sale.uncollectible_by,
      'uncollectible_reason', v_sale.uncollectible_reason),
    jsonb_build_object('campaign_id', v_sale.campaign_id, 'bond_id', v_sale.bond_id,
      'financial_status_snapshot', v_new_status, 'uncollectible', false, 'reason', v_reason),
    v_reason, p_request_id);
end;
$function$;
