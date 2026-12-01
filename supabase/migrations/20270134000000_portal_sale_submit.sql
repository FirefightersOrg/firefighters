-- SAN-177: collector sales reserve a delivered bond until staff confirms.
-- Pending bonds keep delivered_to_collector (never sold in operational/financial totals).
-- The partial unique index reserves them; the bond guard blocks return/reassignment/loss.
-- Confirmation uses sale.create (admin/operator); attach additionally requires the existing
-- payment.create + settlement.update_open permissions, and sale.create for a pending sale.
-- Lock order: settlement -> payments (id) -> campaign/share -> bond -> sale -> installments (id).

alter table public.sales drop constraint sales_status_check;
alter table public.sales add constraint sales_status_check
  check (status in ('active', 'annulled', 'corrected', 'pending', 'rejected'));
alter table public.sales add column rejection_reason text;
alter table public.sales add column reviewed_by uuid references public.profiles(id);
alter table public.sales add column reviewed_at timestamptz;
alter table public.sales add constraint sales_review_check check (
  (reviewed_by is null) = (reviewed_at is null)
  and (status <> 'rejected' or (reviewed_by is not null and rejection_reason is not null))
  and (rejection_reason is null or (status = 'rejected' and rejection_reason = btrim(rejection_reason)
    and rejection_reason <> '' and char_length(rejection_reason) <= 1000)));
drop index public.sales_one_active_per_bond;
create unique index sales_one_active_per_bond on public.sales(bond_id) where status in ('active','pending');
create index sales_pending_campaign_idx on public.sales(campaign_id, created_at, id) where status = 'pending';
alter table public.buyers add column created_by_collector uuid references public.collectors(id);

-- Submitting a sale is a write: it gets its own code, like payment.create_own (SAN-147), so a role can
-- keep reading its sales without being able to submit new ones.
insert into public.permissions (code, description) values
  ('sale.create_own', 'Submit own sales for staff confirmation (collector portal, SAN-177).')
on conflict (code) do update set description = excluded.description;
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p on p.code = 'sale.create_own'
where r.name in ('admin', 'collector')
on conflict do nothing;

create function public.portal_bond_reservation_guard() returns trigger
language plpgsql set search_path = '' as $$
begin
  if (new.commercial_status, new.current_collector_id, new.current_buyer_id)
    is distinct from (old.commercial_status, old.current_collector_id, old.current_buyer_id)
    and exists (select 1 from public.sales s where s.bond_id = old.id and s.status = 'pending') then
    raise exception 'bond has a pending sale' using errcode = 'object_not_in_prerequisite_state';
  end if;
  return new;
end $$;
create trigger portal_bond_reservation_guard before update on public.bonds
  for each row execute function public.portal_bond_reservation_guard();

create function public.buyer_collector_origin_guard() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.created_by_collector is distinct from old.created_by_collector then
    raise exception 'buyer collector origin is immutable' using errcode = 'restrict_violation';
  end if;
  return new;
end $$;
create trigger buyer_collector_origin_guard before update on public.buyers
  for each row execute function public.buyer_collector_origin_guard();
create or replace function public.sales_guard_update() returns trigger
language plpgsql set search_path='' as $$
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
    and not ((old.status='active' and new.status in ('annulled','corrected'))
      or (old.status='pending' and new.status in ('active','rejected')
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
    and not (old.status='pending' and new.status in ('active','rejected')
      and current_setting('app.sale_review',true) is not distinct from old.id::text) then
    raise exception 'sale review is immutable' using errcode='restrict_violation';
  end if;
  new.updated_at:=now(); return new;
end $$;

create or replace function public.sales_guard_insert()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_initial text := case tg_table_name when 'installments' then 'pending' else 'active' end;
begin
  if tg_table_name = 'sales' and new.status = 'pending' then return new; end if;
  if new.status is distinct from v_initial then
    raise exception 'a new % row must start as %', tg_table_name, v_initial
      using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

create function public.sale_register_internal(
  p_campaign_id uuid,
  p_bond_id uuid,
  p_buyer_id uuid,
  p_payment_mode text,
  p_first_due_date date default null,
  p_request_id text default null,
  p_sale_date date default null,
  p_pending boolean default false
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := public.current_profile_id();
  v_campaign public.campaigns;
  v_bond public.bonds;
  v_sale_id uuid;
  v_plan_id uuid;
  v_today date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
  v_sale_date date := coalesce(p_sale_date, (now() at time zone 'America/Argentina/Buenos_Aires')::date);
  v_first_due_date date := coalesce(p_first_due_date, p_sale_date, (now() at time zone 'America/Argentina/Buenos_Aires')::date);
  v_sold_at timestamptz;
  v_count integer;
  v_amount numeric(12,2);
begin
  if p_payment_mode is null or p_payment_mode not in ('full_payment', 'installments') then
    raise exception 'payment mode must be full_payment or installments' using errcode = 'invalid_parameter_value';
  end if;
  if v_sale_date > v_today then
    raise exception 'sale date cannot be in the future' using errcode = 'invalid_parameter_value';
  end if;
  if v_first_due_date < v_sale_date or v_first_due_date > v_sale_date + 365 then
    raise exception 'first due date must be between the sale date and one year after it'
      using errcode = 'invalid_parameter_value';
  end if;

  select * into v_campaign from public.campaigns where id = p_campaign_id for share;
  if not found then
    raise exception 'campaign % not found', p_campaign_id using errcode = 'no_data_found';
  end if;
  if v_campaign.status <> 'active' then
    raise exception 'campaign must be active to register a sale (status: %)', v_campaign.status
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  -- Only an explicit earlier date is bounded by the campaign start: a sale of today keeps working in an
  -- active campaign whose official start is still ahead (as before).
  if p_sale_date is not null and v_sale_date < v_today and v_campaign.starts_at is not null
     and v_sale_date < (v_campaign.starts_at at time zone 'America/Argentina/Buenos_Aires')::date then
    raise exception 'sale date cannot be before the campaign start' using errcode = 'invalid_parameter_value';
  end if;
  -- Today keeps the real instant; an earlier sale is stamped at noon (Buenos Aires) of its date.
  v_sold_at := case when v_sale_date = v_today then now()
    else (v_sale_date + time '12:00') at time zone 'America/Argentina/Buenos_Aires' end;
  select * into v_bond from public.bonds where id = p_bond_id for update;
  if not found then
    raise exception 'bond % not found', p_bond_id using errcode = 'no_data_found';
  end if;
  if v_bond.campaign_id <> p_campaign_id then
    raise exception 'bond belongs to another campaign' using errcode = 'invalid_parameter_value';
  end if;
  if v_bond.commercial_status <> 'delivered_to_collector' then
    raise exception 'bond % is % and cannot be sold (only bonds delivered to a collector)',
      public.bond_label(v_bond.id, v_campaign.number_digits), v_bond.commercial_status
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  if v_bond.current_collector_id is null then
    raise exception 'delivered bond has no collector' using errcode = 'object_not_in_prerequisite_state';
  end if;
  if exists (
    select 1 from public.bond_groups g
    where g.member_bond_id = v_bond.id and g.ungrouped_at is null
  ) then
    raise exception 'bond belongs to a manually grouped pata and cannot be sold individually'
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  perform 1 from public.buyers where id = p_buyer_id for share;
  if not found then
    raise exception 'buyer % not found', p_buyer_id using errcode = 'no_data_found';
  end if;

  if p_payment_mode = 'full_payment' then
    v_count := 1;
    v_amount := v_bond.total_value;
  else
    v_count := v_campaign.installment_count;
    v_amount := v_campaign.installment_value * v_bond.commercial_unit_count;
    if v_amount * v_count <> v_bond.total_value then
      raise exception 'campaign installment schedule does not equal bond total' using errcode = 'object_not_in_prerequisite_state';
    end if;
  end if;

  insert into public.sales (campaign_id, bond_id, buyer_id, collector_id, sold_at, payment_mode, total_amount, created_by, status)
  values (p_campaign_id, p_bond_id, p_buyer_id, v_bond.current_collector_id, v_sold_at, p_payment_mode, v_bond.total_value, v_actor, case when p_pending then 'pending' else 'active' end)
  returning id into v_sale_id;
  insert into public.payment_plans (sale_id, installment_count, total_amount)
  values (v_sale_id, v_count, v_bond.total_value) returning id into v_plan_id;
  insert into public.installments (payment_plan_id, installment_number, due_date, amount)
  select v_plan_id, n, (v_first_due_date + ((n - 1) * interval '1 month'))::date, v_amount
  from generate_series(1, v_count) as n;

  if not p_pending then
  update public.bonds
  set commercial_status = 'sold', current_buyer_id = p_buyer_id, financial_status_snapshot = 'no_payments'
  where id = p_bond_id;

  end if;

  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value, request_id)
  values (v_actor, case when p_pending then 'sale.collector_submit' else 'sale.create' end, 'sale', v_sale_id::text,
    jsonb_build_object('bond_id', p_bond_id, 'buyer_id', p_buyer_id, 'collector_id', v_bond.current_collector_id,
      'payment_mode', p_payment_mode, 'total_amount', v_bond.total_value, 'installment_count', v_count,
      'first_due_date', v_first_due_date, 'sale_date', v_sale_date,
      'status', case when p_pending then 'pending' else 'active' end), p_request_id);
  if not p_pending then
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, old_value, new_value, request_id)
  values (v_actor, 'sale.create', 'bond', p_bond_id::text,
    jsonb_build_object('commercial_status', 'delivered_to_collector', 'current_buyer_id', v_bond.current_buyer_id),
    jsonb_build_object('commercial_status', 'sold', 'current_buyer_id', p_buyer_id,
      'financial_status_snapshot', 'no_payments'), p_request_id);
  end if;
  return v_sale_id;
exception when unique_violation then
  raise exception 'bond is already sold' using errcode = 'object_not_in_prerequisite_state';
end;
$$;

create or replace function public.sale_register(
  p_campaign_id uuid, p_bond_id uuid, p_buyer_id uuid, p_payment_mode text,
  p_first_due_date date default null, p_request_id text default null, p_sale_date date default null
) returns uuid language plpgsql security definer set search_path = '' as $$
begin
  perform public.bond_require_actor('sale.create');
  return public.sale_register_internal(p_campaign_id, p_bond_id, p_buyer_id, p_payment_mode,
    p_first_due_date, p_request_id, p_sale_date, false);
end $$;
create function public.portal_payment_submit_internal(
  p_sale_id uuid, p_amount numeric, p_payment_method text, p_applications jsonb,
  p_payment_date date default null, p_request_id text default null, p_note text default null, p_allow_pending boolean default false
) returns uuid
language plpgsql security definer set search_path = '' as $$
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
  if p_amount is null or p_amount <= 0 or p_amount = 'NaN' or p_amount <> round(p_amount, 2)
    or p_amount >= 10000000000 or p_payment_method is null or p_payment_method not in ('cash', 'transfer') then
    raise exception 'invalid payment amount or method' using errcode = 'invalid_parameter_value';
  end if;
  -- Own sale only; a foreign or unknown sale answers exactly the same (not found).
  select * into v_sale from public.sales where id = p_sale_id and collector_id = v_collector for share;
  if not found then
    raise exception 'sale % not found', p_sale_id using errcode = 'no_data_found';
  end if;
  if v_sale.status <> 'active' and not (p_allow_pending and v_sale.status = 'pending') then
    raise exception 'sale must be active' using errcode = 'invalid_parameter_value';
  end if;
  select status into v_campaign_status from public.campaigns where id = v_sale.campaign_id;
  if v_campaign_status is distinct from 'active' then
    raise exception 'campaign must be active' using errcode = 'invalid_parameter_value';
  end if;
  if jsonb_typeof(p_applications) <> 'array' or jsonb_array_length(p_applications) = 0 then
    raise exception 'applications are required' using errcode = 'invalid_parameter_value';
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
  insert into public.payments (
    campaign_id, sale_id, collector_id, buyer_id, settlement_id, amount, payment_method, payment_date,
    status, created_by, submitted_by_collector, collector_note
  ) values (
    v_sale.campaign_id, p_sale_id, v_collector, v_sale.buyer_id, null, p_amount, p_payment_method,
    coalesce(p_payment_date, v_today), 'draft', v_actor, true, v_note
  ) returning id into v_id;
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
    if not exists (select 1 from public.installments where id = v_installment and status in ('pending', 'overdue')) then
      raise exception 'installment is not collectable' using errcode = 'invalid_parameter_value';
    end if;
    insert into public.payment_installments (payment_id, installment_id, amount_applied)
    values (v_id, v_installment, v_applied);
    v_sum := v_sum + v_applied;
  end loop;
  if v_sum <> p_amount then
    raise exception 'payment applications must equal the payment amount' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value, request_id)
  values (v_actor, 'payment.collector_submit', 'payment', v_id::text,
    jsonb_build_object('sale_id', p_sale_id, 'collector_id', v_collector, 'amount', p_amount,
                       'method', p_payment_method, 'status', 'draft', 'payment_date', coalesce(p_payment_date, v_today)), p_request_id);
  return v_id;
end $$;

create or replace function public.portal_payment_submit(
  p_sale_id uuid, p_amount numeric, p_payment_method text, p_applications jsonb,
  p_payment_date date default null, p_request_id text default null, p_note text default null
) returns uuid language plpgsql security definer set search_path = '' as $$
begin
  return public.portal_payment_submit_internal(p_sale_id, p_amount, p_payment_method, p_applications,
    p_payment_date, p_request_id, p_note, false);
end $$;

-- Narrow duplicate warning: never reveal another collector's buyer or identifiers.
create function public.portal_buyer_duplicate_warning(p_phone text, p_document text default null)
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.portal_require_sale_view_own();
  if not public.has_permission('sale.create_own') then
    raise exception 'permission denied: sale.create_own is required' using errcode='insufficient_privilege';
  end if;
  if not exists (select 1 from public.collectors c where public.is_own_collector(c.id) and c.status='active') then
    raise exception 'no active collector' using errcode='insufficient_privilege';
  end if;
  return exists (select 1 from public.buyers b where
    (nullif(regexp_replace(p_phone, '[^0-9]', '', 'g'), '') is not null
      and regexp_replace(b.phone, '[^0-9]', '', 'g') = regexp_replace(p_phone, '[^0-9]', '', 'g'))
    or (nullif(regexp_replace(p_document, '[^0-9]', '', 'g'), '') is not null
      and b.document_number_normalized = nullif(regexp_replace(p_document, '[^0-9]', '', 'g'), ''))
    or (nullif(btrim(p_document), '') is not null and lower(b.document_number) = lower(btrim(p_document))));
end $$;

-- Own buyers only. New unsold buyers stay selectable; an annulled-only relationship never grants access.
create function public.portal_sale_buyer_choices(p_search text default '', p_offset integer default 0)
returns table(buyer_id uuid, display_name text, phone text, total_count bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.portal_require_sale_view_own();
  return query select b.id,
    coalesce(b.business_name, nullif(btrim(coalesce(b.first_name,'') || ' ' || coalesce(b.last_name,'')),'')),
    b.phone, count(*) over ()
  from public.buyers b
  where (exists (select 1 from public.sales s where s.buyer_id=b.id and public.is_own_collector(s.collector_id)
      and s.status in ('active','pending','rejected'))
    or (public.is_own_collector(b.created_by_collector) and not exists (select 1 from public.sales s where s.buyer_id=b.id)))
    and (strpos(lower(coalesce(b.business_name,'') || ' ' || coalesce(b.first_name,'') || ' ' || coalesce(b.last_name,'') || ' ' || coalesce(b.phone,'')), lower(coalesce(p_search,''))) > 0)
  order by coalesce(b.business_name,b.first_name,b.last_name), b.id
  limit 100 offset greatest(coalesce(p_offset,0),0);
end $$;

create function public.portal_sale_submit(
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
  v_document text := nullif(btrim(p_new_buyer->>'document'),'');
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
      or char_length(coalesce(v_document,''))>30 then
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

-- Caller locks payments first when rejecting/attaching; this helper always locks bond -> sale.
create function public.sale_review_internal(p_sale_id uuid, p_reject boolean, p_reason text, p_request_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.bond_require_actor('sale.create');
  v_sale public.sales;
  v_bond public.bonds;
  v_reason text := nullif(btrim(p_reason),'');
begin
  select * into v_sale from public.sales where id=p_sale_id;
  if not found then raise exception 'sale not found' using errcode='no_data_found'; end if;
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
  perform set_config('app.sale_review',p_sale_id::text,true);
  update public.sales set status=case when p_reject then 'rejected' else 'active' end,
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
    values(v_actor,case when p_reject then 'sale.collector_reject' else 'sale.collector_confirm' end,'sale',p_sale_id::text,
      to_jsonb(v_sale),jsonb_build_object('status',case when p_reject then 'rejected' else 'active' end,
        'campaign_id',v_sale.campaign_id,'reviewed_by',v_actor),case when p_reject then v_reason else null end,p_request_id);
end $$;

create function public.sale_confirm_collector_submission(p_sale_id uuid,p_request_id text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.sale_review_internal(p_sale_id,false,null,p_request_id);
end $$;
create function public.sale_reject_collector_submission(p_sale_id uuid,p_reason text,p_request_id text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.bond_require_actor('sale.create');
  perform id from public.payments where sale_id=p_sale_id order by id for update;
  perform public.sale_review_internal(p_sale_id,true,p_reason,p_request_id);
end $$;

create function public.campaign_pending_sale_count(p_campaign_id uuid) returns bigint
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.report_require_operational(p_campaign_id);
  return (select count(*) from public.sales where campaign_id=p_campaign_id and status='pending');
end $$;

-- The portal reads only its own review state/reason. Existing sale functions retain their signatures.
create function public.portal_sale_review(p_sale_id uuid)
returns table(status text,rejection_reason text)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.portal_require_sale_view_own();
  return query select s.status,s.rejection_reason from public.sales s
    where s.id=p_sale_id and public.is_own_collector(s.collector_id);
end $$;

create or replace function public.settlement_attach_collector_payment(
  p_settlement_id uuid, p_payment_id uuid, p_request_id text default null
) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.settlement_require_actor('payment.create');
  v_set public.settlements;
  v_payment public.payments;
  v_sale_status text;
begin
  if not public.has_permission('settlement.update_open') then
    raise exception 'permission denied: settlement.update_open is required' using errcode = 'insufficient_privilege';
  end if;
  select * into v_set from public.settlements where id = p_settlement_id for update;
  if not found then
    raise exception 'settlement % not found', p_settlement_id using errcode = 'no_data_found';
  end if;
  if v_set.status <> 'open' then
    raise exception 'settlement must be open' using errcode = 'object_not_in_prerequisite_state';
  end if;
  select * into v_payment from public.payments where id = p_payment_id for update;
  if not found then
    raise exception 'payment % not found', p_payment_id using errcode = 'no_data_found';
  end if;
  if v_payment.status <> 'draft' or not v_payment.submitted_by_collector then
    raise exception 'only a draft submitted by the collector can be included' using errcode = 'object_not_in_prerequisite_state';
  end if;
  if v_payment.collector_id <> v_set.collector_id or v_payment.campaign_id <> v_set.campaign_id then
    raise exception 'payment must belong to the settlement collector and campaign' using errcode = 'invalid_parameter_value';
  end if;
  select status into v_sale_status from public.sales where id = v_payment.sale_id;
  if v_sale_status = 'pending' then
    perform public.sale_review_internal(v_payment.sale_id,false,null,p_request_id);
    v_sale_status := 'active';
  end if;
  if v_sale_status is distinct from 'active' then
    raise exception 'sale must be active' using errcode = 'invalid_parameter_value';
  end if;
  update public.payments set status = 'pending_in_settlement', settlement_id = p_settlement_id
    where id = p_payment_id;
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, old_value, new_value, request_id)
  values (v_actor, 'payment.collector_attach', 'payment', p_payment_id::text,
    jsonb_build_object('status', 'draft'),
    jsonb_build_object('status', 'pending_in_settlement', 'settlement_id', p_settlement_id), p_request_id);
end $$;

create or replace function public.portal_own_installments(p_sale_ids uuid[] default null)
returns table (sale_id uuid, installment_id uuid, installment_number integer, due_date date, amount numeric,
               status text, confirmed_amount numeric, pending_amount numeric, balance numeric)
language sql stable security definer set search_path = '' as $$
  select s.id, i.id, i.installment_number, i.due_date, i.amount,
         case when i.status = 'pending' and i.due_date < (now() at time zone 'America/Argentina/Buenos_Aires')::date
              then 'overdue' else i.status end,
         coalesce(a.confirmed, 0), coalesce(a.pending, 0),
         case when i.status in ('paid', 'paid_advance', 'annulled') then 0
              else greatest(i.amount - coalesce(a.confirmed, 0) - coalesce(a.pending, 0), 0) end
  from public.sales s
  join public.payment_plans pp on pp.sale_id = s.id and pp.status = 'active'
  join public.installments i on i.payment_plan_id = pp.id
  left join lateral (
    select sum(pi.amount_applied) filter (where p.status = 'confirmed') as confirmed,
           sum(pi.amount_applied) filter (where p.status = 'pending_in_settlement') as pending
    from public.payment_installments pi
    join public.payments p on p.id = pi.payment_id
    where pi.installment_id = i.id
  ) a on true
  where s.status = 'active' and public.is_own_collector(s.collector_id) and (p_sale_ids is null or s.id = any(p_sale_ids));
$$;

revoke all on function public.portal_bond_reservation_guard() from public, anon, authenticated, service_role;

revoke all on function public.buyer_collector_origin_guard() from public, anon, authenticated, service_role;

revoke all on function public.sales_guard_update() from public, anon, authenticated, service_role;

revoke all on function public.sales_guard_insert() from public, anon, authenticated, service_role;

revoke all on function public.sale_register_internal(uuid, uuid, uuid, text, date, text, date, boolean) from public, anon, authenticated, service_role;

revoke all on function public.sale_register(uuid, uuid, uuid, text, date, text, date) from public, anon, authenticated, service_role;
grant execute on function public.sale_register(uuid, uuid, uuid, text, date, text, date) to authenticated;

revoke all on function public.portal_payment_submit_internal(uuid, numeric, text, jsonb, date, text, text, boolean) from public, anon, authenticated, service_role;

revoke all on function public.portal_payment_submit(uuid, numeric, text, jsonb, date, text, text) from public, anon, authenticated, service_role;
grant execute on function public.portal_payment_submit(uuid, numeric, text, jsonb, date, text, text) to authenticated;

revoke all on function public.portal_buyer_duplicate_warning(text, text) from public, anon, authenticated, service_role;
grant execute on function public.portal_buyer_duplicate_warning(text, text) to authenticated;

revoke all on function public.portal_sale_buyer_choices(text, integer) from public, anon, authenticated, service_role;
grant execute on function public.portal_sale_buyer_choices(text, integer) to authenticated;

revoke all on function public.portal_sale_submit(uuid, uuid, uuid, text, date, date, text, jsonb, boolean, text) from public, anon, authenticated, service_role;
grant execute on function public.portal_sale_submit(uuid, uuid, uuid, text, date, date, text, jsonb, boolean, text) to authenticated;

revoke all on function public.sale_review_internal(uuid, boolean, text, text) from public, anon, authenticated, service_role;

revoke all on function public.sale_confirm_collector_submission(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.sale_confirm_collector_submission(uuid, text) to authenticated;

revoke all on function public.sale_reject_collector_submission(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function public.sale_reject_collector_submission(uuid, text, text) to authenticated;

revoke all on function public.campaign_pending_sale_count(uuid) from public, anon, authenticated, service_role;
grant execute on function public.campaign_pending_sale_count(uuid) to authenticated;

revoke all on function public.portal_sale_review(uuid) from public, anon, authenticated, service_role;
grant execute on function public.portal_sale_review(uuid) to authenticated;

revoke all on function public.settlement_attach_collector_payment(uuid, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.settlement_attach_collector_payment(uuid, uuid, text) to authenticated;

revoke all on function public.portal_own_installments(uuid[]) from public, anon, authenticated, service_role;
