-- SAN-191: drop delivery_note_items. The bonds on a delivery note are read from
-- bond_assignments.delivery_note_id (the same rows were always written next to the items; the shape CHECK
-- requires a note for delivery / reassignment / return rows and assignments are never deleted).
--
-- Redefined from their latest definitions (sale_apply_correction from 20270136, SAN-189), only
-- without the item insert; grants / search_path are preserved by CREATE OR REPLACE.

do $$
declare v_missing int; v_extra int;
begin
  select count(*) into v_missing from public.delivery_note_items i
    where not exists (select 1 from public.bond_assignments a
      where a.delivery_note_id = i.delivery_note_id and a.bond_id = i.bond_id);
  select count(*) into v_extra from public.bond_assignments a
    where a.delivery_note_id is not null
      and not exists (select 1 from public.delivery_note_items i
        where i.delivery_note_id = a.delivery_note_id and i.bond_id = a.bond_id);
  if v_missing > 0 or v_extra > 0 then
    raise exception 'delivery_note_items and bond_assignments disagree (% items without assignment, % assignments without item)',
      v_missing, v_extra using errcode = 'data_exception';
  end if;
end $$;

-- Keeps the (note, bond) uniqueness the items primary key gave.
create unique index bond_assignments_note_bond_key
  on public.bond_assignments (delivery_note_id, bond_id) where delivery_note_id is not null;

create or replace function public.bond_deliver(
  p_campaign_id uuid,
  p_collector_id uuid,
  p_bond_ids uuid[],
  p_notes text default null,
  p_request_id text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := public.bond_require_actor('bond.assign');
  v_campaign public.campaigns;
  v_collector public.collectors;
  v_note public.delivery_notes;
  v_notes text := public.delivery_text(p_notes, 'notes', 2000);
  v_bond public.bonds;
begin
  v_campaign := public.bond_lock_campaign(p_campaign_id);
  if v_campaign.status <> 'active' then
    raise exception 'bonds are delivered to collectors only while the campaign is active'
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  v_collector := public.delivery_require_collector(p_collector_id);
  for v_bond in select * from public.delivery_lock_bonds(p_campaign_id, p_bond_ids) loop
    if v_bond.commercial_status <> 'available' then
      raise exception 'bond % is % and cannot be delivered (only available bonds)',
        public.bond_label(v_bond.id, v_campaign.number_digits), v_bond.commercial_status
        using errcode = 'object_not_in_prerequisite_state';
    end if;
  end loop;

  v_note := public.delivery_issue_note(p_campaign_id, p_collector_id, v_actor, v_notes, 'delivery');
  for v_bond in select * from public.bonds where id = any (p_bond_ids) order by id loop
    -- A member of a manual pata is rejected here by bonds_guard_write (55000).
    update public.bonds set commercial_status = 'delivered_to_collector', current_collector_id = p_collector_id
    where id = v_bond.id;
    insert into public.bond_assignments
      (campaign_id, bond_id, collector_id, assignment_type, status, created_by, delivery_note_id)
    values (p_campaign_id, v_bond.id, p_collector_id, 'delivery', 'active', v_actor, v_note.id);
    insert into public.audit_log (actor_user_id, action, entity_type, entity_id, old_value, new_value, request_id)
    values (v_actor, 'bond.deliver', 'bond', v_bond.id::text,
      jsonb_build_object('commercial_status', 'available', 'current_collector_id', null),
      jsonb_build_object('commercial_status', 'delivered_to_collector', 'current_collector_id', p_collector_id,
        'delivery_note_id', v_note.id, 'note_number', v_note.note_number),
      p_request_id);
  end loop;
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value, request_id)
  values (v_actor, 'delivery_note.issue', 'delivery_note', v_note.id::text,
    jsonb_build_object('campaign_id', p_campaign_id, 'note_number', v_note.note_number,
      'collector_id', p_collector_id, 'reason', 'delivery', 'bond_ids', to_jsonb(p_bond_ids)),
    p_request_id);
  return v_note.id;
end;
$$;

create or replace function public.bond_reassign(
  p_campaign_id uuid,
  p_collector_id uuid,
  p_bond_ids uuid[],
  p_notes text default null,
  p_request_id text default null,
  -- The collector the caller saw the bonds with (e.g. the collector record): when given, every
  -- bond must still be with that collector under the row lock, so a stale screen cannot move
  -- bonds that were reassigned meanwhile (55000).
  p_from_collector_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := public.bond_require_actor('bond.assign');
  v_campaign public.campaigns;
  v_note public.delivery_notes;
  v_notes text := public.delivery_text(p_notes, 'notes', 2000);
  v_bond public.bonds;
begin
  v_campaign := public.bond_lock_campaign(p_campaign_id);
  if v_campaign.status <> 'active' then
    raise exception 'bonds are delivered to collectors only while the campaign is active'
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  perform public.delivery_require_collector(p_collector_id);
  for v_bond in select * from public.delivery_lock_bonds(p_campaign_id, p_bond_ids) loop
    if v_bond.commercial_status <> 'delivered_to_collector' then
      raise exception 'bond % is % and cannot be reassigned (only bonds delivered to a collector)',
        public.bond_label(v_bond.id, v_campaign.number_digits), v_bond.commercial_status
        using errcode = 'object_not_in_prerequisite_state';
    end if;
    if p_from_collector_id is not null and v_bond.current_collector_id is distinct from p_from_collector_id then
      raise exception 'bond % is no longer with that collector; reload and try again',
        public.bond_label(v_bond.id, v_campaign.number_digits)
        using errcode = 'object_not_in_prerequisite_state';
    end if;
    if v_bond.current_collector_id = p_collector_id then
      raise exception 'bond % is already delivered to that collector',
        public.bond_label(v_bond.id, v_campaign.number_digits)
        using errcode = 'invalid_parameter_value';
    end if;
  end loop;

  v_note := public.delivery_issue_note(p_campaign_id, p_collector_id, v_actor, v_notes, 'reassignment');
  for v_bond in select * from public.bonds where id = any (p_bond_ids) order by id loop
    update public.bond_assignments set status = 'reassigned'
    where bond_id = v_bond.id and status = 'active';
    update public.bonds set current_collector_id = p_collector_id where id = v_bond.id;
    insert into public.bond_assignments
      (campaign_id, bond_id, collector_id, assignment_type, status, created_by, delivery_note_id)
    values (p_campaign_id, v_bond.id, p_collector_id, 'reassignment', 'active', v_actor, v_note.id);
    insert into public.audit_log (actor_user_id, action, entity_type, entity_id, old_value, new_value, request_id)
    values (v_actor, 'bond.reassign', 'bond', v_bond.id::text,
      jsonb_build_object('current_collector_id', v_bond.current_collector_id),
      jsonb_build_object('current_collector_id', p_collector_id, 'delivery_note_id', v_note.id,
        'note_number', v_note.note_number),
      p_request_id);
  end loop;
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value, request_id)
  values (v_actor, 'delivery_note.issue', 'delivery_note', v_note.id::text,
    jsonb_build_object('campaign_id', p_campaign_id, 'note_number', v_note.note_number,
      'collector_id', p_collector_id, 'reason', 'reassignment', 'bond_ids', to_jsonb(p_bond_ids)),
    p_request_id);
  return v_note.id;
end;
$$;

create or replace function public.bond_return(
  p_campaign_id uuid,
  p_bond_ids uuid[],
  p_notes text default null,
  p_request_id text default null,
  -- As in bond_reassign: when given, every bond must still be with this collector (55000).
  p_from_collector_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := public.bond_require_actor('bond.return');
  v_campaign public.campaigns;
  v_notes text := public.delivery_text(p_notes, 'notes', 2000);
  v_bond public.bonds;
  v_from uuid := p_from_collector_id;
  v_note public.delivery_notes;
begin
  v_campaign := public.bond_lock_campaign(p_campaign_id);
  for v_bond in select * from public.delivery_lock_bonds(p_campaign_id, p_bond_ids) loop
    if v_bond.commercial_status <> 'delivered_to_collector' then
      raise exception 'bond % is % and cannot be returned (only bonds delivered to a collector)',
        public.bond_label(v_bond.id, v_campaign.number_digits), v_bond.commercial_status
        using errcode = 'object_not_in_prerequisite_state';
    end if;
    if p_from_collector_id is not null and v_bond.current_collector_id is distinct from p_from_collector_id then
      raise exception 'bond % is no longer with that collector; reload and try again',
        public.bond_label(v_bond.id, v_campaign.number_digits)
        using errcode = 'object_not_in_prerequisite_state';
    end if;
    -- One return receipt per collector: every bond comes back from the same one.
    v_from := coalesce(v_from, v_bond.current_collector_id);
    if v_bond.current_collector_id is distinct from v_from then
      raise exception 'return the bonds of one collector at a time (bond % is with another collector)',
        public.bond_label(v_bond.id, v_campaign.number_digits)
        using errcode = 'invalid_parameter_value';
    end if;
  end loop;

  -- The receipt handed to the collector, numbered with the campaign's delivery notes.
  v_note := public.delivery_issue_note(p_campaign_id, v_from, v_actor, v_notes, 'return');

  for v_bond in select * from public.bonds where id = any (p_bond_ids) order by id loop
    update public.bond_assignments set status = 'returned' where bond_id = v_bond.id and status = 'active';
    -- Through `returned`, as the state machine says, and back to stock.
    update public.bonds set commercial_status = 'returned' where id = v_bond.id;
    update public.bonds set commercial_status = 'available', current_collector_id = null where id = v_bond.id;
    insert into public.bond_assignments
      (campaign_id, bond_id, collector_id, assignment_type, status, returned_at, created_by, notes,
       delivery_note_id)
    values (p_campaign_id, v_bond.id, v_bond.current_collector_id, 'return', 'returned', now(), v_actor,
      v_notes, v_note.id);
    insert into public.audit_log (actor_user_id, action, entity_type, entity_id, old_value, new_value, request_id)
    values (v_actor, 'bond.return', 'bond', v_bond.id::text,
      jsonb_build_object('commercial_status', 'delivered_to_collector', 'current_collector_id', v_bond.current_collector_id),
      jsonb_build_object('commercial_status', 'available', 'current_collector_id', null,
        'delivery_note_id', v_note.id, 'note_number', v_note.note_number),
      p_request_id);
  end loop;
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value, request_id)
  values (v_actor, 'delivery_note.issue', 'delivery_note', v_note.id::text,
    jsonb_build_object('campaign_id', p_campaign_id, 'note_number', v_note.note_number,
      'collector_id', v_from, 'reason', 'return', 'bond_ids', to_jsonb(p_bond_ids)),
    p_request_id);
  return v_note.id;
end;
$$;

create or replace function public.bond_correct_collector(p_bond_id uuid,p_new_collector_id uuid,p_reason text,p_request_id text default null)
returns void language plpgsql security definer set search_path='' as $$
declare
  v_actor uuid; v_bond public.bonds; v_sale uuid; v_reason text:=nullif(btrim(p_reason),'');
  v_campaign public.campaigns; v_note public.delivery_notes;
begin
  -- Read without lock before discovering the parent sale (never bond -> settlement).
  select id into v_sale from public.sales where bond_id=p_bond_id and status='active';
  if found then
    perform public.sale_correct_collector(v_sale,p_new_collector_id,p_reason,p_request_id);
    return;
  end if;
  v_actor:=public.bond_require_actor('bond.assign');
  if v_reason is null or char_length(v_reason)>1000 then
    raise exception 'reason required (1..1000 characters)' using errcode='invalid_parameter_value';
  end if;
  select * into v_bond from public.bonds where id=p_bond_id;
  if not found then raise exception 'bond not found' using errcode='no_data_found'; end if;
  v_campaign:=public.bond_lock_campaign(v_bond.campaign_id);
  perform public.delivery_require_collector(p_new_collector_id);
  select * into v_bond from public.delivery_lock_bonds(v_bond.campaign_id,array[p_bond_id]);
  if v_campaign.status<>'active' or v_bond.commercial_status<>'delivered_to_collector' then
    raise exception 'bond must be unsold and delivered in an active campaign; reload if sold' using errcode='object_not_in_prerequisite_state';
  end if;
  if v_bond.current_collector_id=p_new_collector_id then
    raise exception 'collector must differ' using errcode='invalid_parameter_value';
  end if;
  -- Same delivery helpers and custody transitions as bond_reassign, one correction audit
  -- instead of the normal reassignment's two audits.
  v_note:=public.delivery_issue_note(v_bond.campaign_id,p_new_collector_id,v_actor,v_reason,'reassignment');
  update public.bond_assignments set status='reassigned' where bond_id=p_bond_id and status='active';
  update public.bonds set current_collector_id=p_new_collector_id where id=p_bond_id;
  insert into public.bond_assignments(campaign_id,bond_id,collector_id,assignment_type,status,created_by,delivery_note_id)
    values(v_bond.campaign_id,p_bond_id,p_new_collector_id,'reassignment','active',v_actor,v_note.id);
  perform public.correction_audit(v_actor,'correct_collector','bond',p_bond_id,
    jsonb_build_object('type','delivery_note','id',v_note.id),v_reason,to_jsonb(v_bond),
    jsonb_build_object('collector_id',p_new_collector_id,'delivery_note_id',v_note.id),'[]',p_request_id);
end $$;

CREATE OR REPLACE FUNCTION public.sale_apply_correction(p_sale_id uuid, p_target_id uuid, p_kind text, p_reason text, p_request_id text)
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

drop policy delivery_note_items_select on public.delivery_note_items;
drop table public.delivery_note_items;
