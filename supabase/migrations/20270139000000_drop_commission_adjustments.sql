-- SAN-190: the ledger is the only source of the collector account. commission_adjust now writes
-- only collector_ledger_entries (through ledger_insert_entry, SAN-189), keeping settlement_id,
-- payment_id, reason and created_by on the ledger row. The legacy commission_adjustments table
-- (a second copy of every adjustment) is dropped.

-- Safety: no remote environment exists, but never destroy data silently.
do $$
begin
  if exists (select 1 from public.commission_adjustments) then
    raise exception 'commission_adjustments still has rows; migrate them into collector_ledger_entries before dropping the table'
      using errcode = 'restrict_violation';
  end if;
end $$;

-- Latest definition (SAN-189, 20270136000000) minus the commission_adjustments insert. Same signature,
-- search_path, permission, validation, lock order (advisory lock before the debit) and grants.
-- The audit row now points at the ledger entry (entity collector_ledger_entry), like collector_ledger_adjust.
create or replace function public.commission_adjust(
  p_campaign_id uuid, p_collector_id uuid, p_amount numeric, p_direction text, p_reason text,
  p_settlement_id uuid default null, p_payment_id uuid default null, p_request_id text default null
) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := public.settlement_require_actor('commission.adjust'); v_reason text := nullif(btrim(p_reason),''); v_id uuid;
begin
  if p_amount is null or p_amount <= 0 or p_amount = 'NaN' or p_amount <> round(p_amount,2) then raise exception 'amount must be a positive amount with at most 2 decimal places' using errcode='invalid_parameter_value'; end if;
  if v_reason is null or length(v_reason)>1000 then raise exception 'a trimmed reason of at most 1000 characters is required' using errcode='invalid_parameter_value'; end if;
  if p_direction not in ('in_favor_of_collector','in_favor_of_firefighters') then raise exception 'invalid adjustment direction' using errcode='invalid_parameter_value'; end if;
  if not exists(select 1 from public.collectors where id=p_collector_id) then raise exception 'collector % not found',p_collector_id using errcode='no_data_found'; end if;
  if p_direction='in_favor_of_firefighters' then perform pg_advisory_xact_lock(hashtextextended(p_campaign_id::text || p_collector_id::text, 68)); end if;
  v_id := public.ledger_insert_entry(
    p_campaign_id => p_campaign_id, p_collector_id => p_collector_id, p_entry_type => 'adjustment_'||p_direction,
    p_direction => case when p_direction='in_favor_of_collector' then 'collector_credit' else 'collector_debit' end,
    p_amount => p_amount, p_created_by => v_actor, p_settlement_id => p_settlement_id, p_payment_id => p_payment_id,
    p_reason => v_reason);
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,reason,request_id)
  values(v_actor,'commission.adjust','collector_ledger_entry',v_id::text,jsonb_build_object('campaign_id',p_campaign_id,'collector_id',p_collector_id,'amount',p_amount,'direction',p_direction),v_reason,p_request_id);
  return v_id;
end $$;

-- settlement_corrections reuses this trigger function: make it generic before the table goes away.
alter function public.commission_adjustments_forbid_update() rename to forbid_update_immutable;
create or replace function public.forbid_update_immutable() returns trigger
language plpgsql set search_path = '' as $$
begin
  raise exception 'rows of % are immutable', tg_table_name using errcode = 'restrict_violation';
end; $$;
revoke all on function public.forbid_update_immutable() from public, anon, authenticated, service_role;

-- Dropping the table also drops its indexes, triggers, constraints, policy and grants.
drop policy commission_adjustments_select on public.commission_adjustments;
drop table public.commission_adjustments;
drop function public.commission_adjustments_guard_insert();
drop function public.commission_adjustment_can_read();

-- Latest definition (20270107) without the commission_adjustments branch; rows of the legacy
-- 'commission_adjustment' entity type (none exist) fall to the unknown-entity case (null campaign).
create or replace function public.audit_log_resolve_campaign(
  p_entity_type text, p_entity_id text, p_old jsonb, p_new jsonb
) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  v_campaign text;
  v_id uuid;
begin
  -- These are global even if a future snapshot happens to contain a campaign_id key.
  if p_entity_type in ('user', 'profile', 'role', 'permission', 'user_role',
                       'role_permission', 'collector', 'buyer') then
    return null;
  end if;
  if p_entity_type = 'campaign' then return p_entity_id; end if;

  v_campaign := coalesce(
    p_new ->> 'campaign_id', p_old ->> 'campaign_id',
    p_new #>> '{previous_value,payment,campaign_id}',
    p_new #>> '{previous_value,sale,campaign_id}',
    p_new #>> '{previous_value,settlement,campaign_id}',
    p_old #>> '{payment,campaign_id}', p_old #>> '{sale,campaign_id}',
    p_old #>> '{settlement,campaign_id}'
  );
  if v_campaign is not null then return v_campaign; end if;

  -- Sparse RPC snapshots omit campaign_id (e.g. payment.annul, bond.deliver).
  -- Identity/parent links in these append-only domain tables cannot move campaigns.
  begin
    v_id := p_entity_id::uuid;
  exception when invalid_text_representation then
    return null;
  end;
  case p_entity_type
    when 'bond' then
      select campaign_id::text into v_campaign from public.bonds where id = v_id;
    when 'bond_number' then
      select campaign_id::text into v_campaign from public.bond_numbers where id = v_id;
    when 'commission_rule' then
      select campaign_id::text into v_campaign from public.commission_rules where id = v_id;
    when 'import_session' then
      select campaign_id::text into v_campaign from public.import_sessions where id = v_id;
    when 'delivery_note' then
      select campaign_id::text into v_campaign from public.delivery_notes where id = v_id;
    when 'sale' then
      select campaign_id::text into v_campaign from public.sales where id = v_id;
    when 'payment' then
      select campaign_id::text into v_campaign from public.payments where id = v_id;
    when 'settlement' then
      select campaign_id::text into v_campaign from public.settlements where id = v_id;
    when 'collector_ledger_entry' then
      select campaign_id::text into v_campaign from public.collector_ledger_entries where id = v_id;
    when 'draw' then
      select campaign_id::text into v_campaign from public.draws where id = v_id;
    when 'draw_roster' then
      select d.campaign_id::text into v_campaign
      from public.draw_rosters r join public.draws d on d.id = r.draw_id where r.id = v_id;
    when 'prize' then
      select d.campaign_id::text into v_campaign
      from public.prizes p join public.draws d on d.id = p.draw_id where p.id = v_id;
    else
      v_campaign := null;
  end case;
  return v_campaign;
end;
$$;
