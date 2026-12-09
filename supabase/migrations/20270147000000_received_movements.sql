-- SAN-203: the receipt is distinct from the payments allocated to it.
create table public.received_movements (
  id uuid primary key default gen_random_uuid(),
  campaign_id uuid references public.campaigns on delete restrict,
  source text not null check (source in ('manual','collector_cash','bank_statement','email','mercadopago','legacy')),
  source_ref text not null check (source_ref = btrim(source_ref) and length(source_ref) between 1 and 1000),
  direction text not null default 'in' check (direction = 'in'),
  method text not null check (method in ('cash','transfer')),
  gross_amount numeric(12,2) not null check (gross_amount > 0 and gross_amount <> 'NaN'::numeric),
  provider_fee numeric(12,2) check (provider_fee >= 0 and provider_fee <> 'NaN'::numeric),
  net_amount numeric(12,2) check (net_amount >= 0 and net_amount <> 'NaN'::numeric),
  currency text not null default 'ARS' check (currency = 'ARS'),
  paid_at timestamptz not null,
  paid_at_precision text not null check (paid_at_precision in ('instant','date_only')),
  operation_number text check (operation_number ~ '^[A-Z0-9]+$'),
  receiving_account text check (receiving_account = btrim(receiving_account) and length(receiving_account) between 1 and 200),
  concept text check (concept = btrim(concept) and length(concept) between 1 and 200),
  collector_id uuid references public.collectors on delete restrict,
  registered_at timestamptz not null default now(),
  custody text not null default 'bomberos' check (custody in ('bomberos','collector')),
  verification text not null default 'unverified' check (verification in ('unverified','declared','authenticated','provider_confirmed','statement_confirmed')),
  verified_at timestamptz,
  status text not null default 'unidentified' check (status in ('unidentified','identified','partially_applied','confirmed','not_applicable','returned','reverted')),
  needs_review boolean not null default false,
  review_reason text check (review_reason = btrim(review_reason) and length(review_reason) between 1 and 1000),
  reversed_at timestamptz,
  reversed_by uuid references public.profiles on delete restrict,
  reversal_reason text check (reversal_reason = btrim(reversal_reason) and length(reversal_reason) between 1 and 1000),
  created_by uuid references public.profiles on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (source, source_ref),
  check (operation_number is null or receiving_account is not null),
  check (provider_fee is null or (net_amount is not null and net_amount = gross_amount - provider_fee)),
  check (custody <> 'collector' or (method = 'cash' and collector_id is not null)),
  check (source <> 'collector_cash' or paid_at <= registered_at),
  check ((reversed_at is null and reversed_by is null and reversal_reason is null) or
         (reversed_at is not null and reversed_by is not null and reversal_reason is not null))
);
create unique index received_movements_account_operation_key on public.received_movements(receiving_account, operation_number) where operation_number is not null and direction = 'in';
create index received_movements_status_paid_idx on public.received_movements(status, paid_at);
create index received_movements_collector_custody_idx on public.received_movements(collector_id, custody);
create index received_movements_campaign_status_idx on public.received_movements(campaign_id, status);

-- An installment belongs to a sale through its payment plan. Both composite foreign keys
-- enforce that path without denormalizing or changing existing installments.
alter table public.installments add constraint installments_id_plan_key unique (id, payment_plan_id);
alter table public.payment_plans add constraint payment_plans_id_sale_key unique (id, sale_id);
create table public.movement_allocations (
  id uuid primary key default gen_random_uuid(),
  movement_id uuid not null references public.received_movements on delete restrict,
  kind text not null check (kind in ('installment','return','not_applicable')),
  sale_id uuid references public.sales on delete restrict,
  installment_id uuid,
  payment_plan_id uuid,
  amount numeric(12,2) not null check (amount > 0 and amount <> 'NaN'::numeric),
  status text not null default 'suggested' check (status in ('suggested','proposed','applied','released')),
  method text not null check (method in ('rule_operation_number','rule_concept_bond','rule_amount_window','collector_claim','collector_claim_window','payer_account_suggestion','assistant_suggestion','manual')),
  identified_by uuid references public.profiles on delete restrict,
  identified_at timestamptz not null default now(),
  reason text check (reason = btrim(reason) and length(reason) between 1 and 1000),
  refund_reference text check (refund_reference = btrim(refund_reference) and length(refund_reference) between 1 and 1000),
  returned_at timestamptz,
  payment_id uuid unique references public.payments on delete restrict,
  released_by uuid references public.profiles on delete restrict,
  released_at timestamptz,
  release_reason text check (release_reason = btrim(release_reason) and length(release_reason) between 1 and 1000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (installment_id, payment_plan_id) references public.installments(id, payment_plan_id) on delete restrict,
  foreign key (payment_plan_id, sale_id) references public.payment_plans(id, sale_id) on delete restrict,
  check ((kind = 'installment' and sale_id is not null and installment_id is not null and payment_plan_id is not null) or
         (kind in ('return','not_applicable') and sale_id is null and installment_id is null and payment_plan_id is null and reason is not null)),
  check (status <> 'applied' or kind <> 'installment' or payment_id is not null),
  check ((status = 'released' and released_by is not null and released_at is not null and release_reason is not null) or
         (status <> 'released' and released_by is null and released_at is null and release_reason is null))
);
create index movement_allocations_movement_idx on public.movement_allocations(movement_id);

create table public.ingestion_events (
  id uuid primary key default gen_random_uuid(),
  source text not null check (source in ('manual','collector_cash','bank_statement','email','mercadopago','legacy')),
  source_ref text not null check (source_ref = btrim(source_ref) and length(source_ref) between 1 and 1000),
  received_at timestamptz not null default now(),
  payload jsonb,
  payload_hash text not null check (payload_hash ~ '^[0-9a-f]{64}$'),
  verification_result jsonb,
  status text not null default 'received' check (status in ('received','processed','failed','ignored')),
  error text,
  movement_id uuid references public.received_movements on delete restrict,
  processed_at timestamptz,
  parser_version text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (source, source_ref)
);

create function public.received_movements_guard() returns trigger language plpgsql set search_path = '' as $$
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
    if old.campaign_id is not null and new.campaign_id is distinct from old.campaign_id then
      raise exception 'movement campaign is immutable' using errcode = '23001';
    end if;
  end if;
  return new;
end $$;

create function public.movement_recompute_status(p_movement_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare m public.received_movements; v_reserved numeric; v_proposed boolean; v_applied boolean; v_return boolean; v_na boolean; v_status text; v_flag text;
begin
  select * into strict m from public.received_movements where id = p_movement_id for update;
  select coalesce(sum(amount) filter (where status in ('proposed','applied') or (kind in ('return','not_applicable') and status <> 'released')),0),
    coalesce(bool_or(kind = 'installment' and status = 'proposed'),false),
    coalesce(bool_or(kind = 'installment' and status = 'applied'),false),
    coalesce(bool_or(kind = 'return' and status <> 'released'),false),
    coalesce(bool_or(kind = 'not_applicable' and status <> 'released'),false)
    into v_reserved,v_proposed,v_applied,v_return,v_na from public.movement_allocations where movement_id = p_movement_id;
  v_status := case when m.reversed_at is not null then 'reverted'
    when v_applied and (v_reserved < m.gross_amount or v_proposed) then 'partially_applied'
    when v_applied then 'confirmed'
    when v_proposed then 'identified'
    when v_reserved < m.gross_amount and (v_return or v_na) then 'partially_applied'
    when v_reserved = m.gross_amount and v_return then 'returned'
    when v_reserved = m.gross_amount and v_na then 'not_applicable'
    else 'unidentified' end;
  if v_status = 'returned' and exists (
    select 1 from public.movement_allocations
    where movement_id = p_movement_id and kind = 'return' and status <> 'released' and refund_reference is null
  ) then raise exception 'a returned movement requires a refund reference' using errcode = '23514'; end if;
  if m.status is distinct from v_status then
    v_flag := current_setting('app.movement_status',true);
    perform set_config('app.movement_status',p_movement_id::text,true);
    update public.received_movements set status = v_status where id = p_movement_id;
    perform set_config('app.movement_status',coalesce(v_flag,''),true);
  end if;
  return v_status;
end $$;

create function public.movement_allocations_guard() returns trigger language plpgsql set search_path = '' as $$
declare m public.received_movements; v_sum numeric; v_campaign uuid;
begin
  if tg_op = 'UPDATE' then
    if (new.id,new.movement_id,new.kind,new.sale_id,new.installment_id,new.payment_plan_id,new.amount) is distinct from
       (old.id,old.movement_id,old.kind,old.sale_id,old.installment_id,old.payment_plan_id,old.amount) then
      raise exception 'allocation facts are immutable' using errcode = '23001';
    end if;
    if new.status <> old.status and not ((old.status = 'suggested' and new.status in ('proposed','released')) or (old.status = 'proposed' and new.status in ('applied','released')) or (old.status = 'applied' and new.status = 'released')) then
      raise exception 'invalid allocation transition' using errcode = '23514';
    end if;
  end if;
  select * into strict m from public.received_movements where id = new.movement_id for update;
  select coalesce(sum(amount),0) into v_sum from public.movement_allocations
    where movement_id = new.movement_id and id <> new.id and (status in ('proposed','applied') or (kind in ('return','not_applicable') and status <> 'released'));
  if new.status in ('proposed','applied') or (new.kind in ('return','not_applicable') and new.status <> 'released') then v_sum := v_sum + new.amount; end if;
  if v_sum > m.gross_amount then raise exception 'allocation exceeds movement' using errcode = '23514'; end if;
  if new.kind = 'installment' and new.status in ('proposed','applied') then
    select campaign_id into v_campaign from public.sales where id = new.sale_id;
    if m.campaign_id is null then update public.received_movements set campaign_id = v_campaign where id = m.id;
    elsif m.campaign_id <> v_campaign then raise exception 'allocation campaign mismatch' using errcode = '23514'; end if;
  end if;
  return new;
end $$;
create function public.movement_allocations_recompute() returns trigger language plpgsql security definer set search_path = '' as $$
begin perform public.movement_recompute_status(new.movement_id); return new; end $$;
create function public.received_money_forbid_delete() returns trigger language plpgsql set search_path = '' as $$
begin raise exception '% rows cannot be deleted or truncated', tg_table_name using errcode = '23001'; end $$;

create trigger received_movements_guard before insert or update on public.received_movements for each row execute function public.received_movements_guard();
create trigger movement_allocations_guard before insert or update on public.movement_allocations for each row execute function public.movement_allocations_guard();
create trigger movement_allocations_recompute after insert or update on public.movement_allocations for each row execute function public.movement_allocations_recompute();
do $$ declare t text; begin
  foreach t in array array['received_movements','movement_allocations','ingestion_events'] loop
    execute format('create trigger zy_guard_created_at before update on public.%I for each row execute function public.guard_created_at()',t);
    execute format('create trigger zz_set_updated_at before insert or update on public.%I for each row execute function public.set_updated_at()',t);
    execute format('create trigger forbid_delete before delete on public.%I for each row execute function public.received_money_forbid_delete()',t);
    execute format('create trigger forbid_truncate before truncate on public.%I for each statement execute function public.received_money_forbid_delete()',t);
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke all on public.%I from public, anon, authenticated, service_role',t);
    execute format('grant select on public.%I to authenticated',t);
    execute format('create policy read_permission on public.%I for select to authenticated using ((select public.has_permission(%L)))',t,case when t = 'ingestion_events' then 'ingestion.view' else 'movement.view' end);
  end loop;
end $$;
revoke all on function public.received_movements_guard(), public.movement_recompute_status(uuid), public.movement_allocations_guard(), public.movement_allocations_recompute(), public.received_money_forbid_delete() from public, anon, authenticated, service_role;
