-- SAN-187: one normalised value per buyer identification field.
--
-- Until now buyers.document_number / tax_id kept the typed text and two generated columns
-- (document_number_normalized, tax_id_normalized; SAN-103) held its digits. Now each field has ONE
-- stored value, normalised on write: upper case, only [0-9A-Z] (dots, dashes and spaces removed),
-- NULL when nothing is left. Letters are kept so passports and old LE/LC numbers survive; a DNI or
-- CUIT ends up as digits only. Display formatting (DNI with dots, CUIT 2-8-1) happens when the data
-- is returned (src/lib/format.ts); exports use the stored value as it is.
--
-- The writers are buyer_validate (shared by buyer_create / buyer_update) and portal_sale_submit
-- (a collector's new buyer); the duplicate warning compares the stored column. Existing rows are
-- converted below; their typed text stays in audit_log (earlier entries, plus one summary entry
-- written here with the typed and the new value of every row that changed).

-- ---------------------------------------------------------------------------
-- Shared normalisation
-- ---------------------------------------------------------------------------
create function public.normalize_identification(p_value text)
returns text
language sql
immutable
set search_path = ''
as $$
  -- Non-ASCII characters go first (so upper() cannot expand them, e.g. ß), then only [0-9A-Z] is kept.
  -- A value with no digit is a placeholder ("S/N", "N/A", "SD"), not a document: NULL, so it never
  -- triggers a duplicate warning. DNI, CUIT, passports, LE and LC always contain digits.
  select case when v ~ '[0-9]' then v end
  from (select upper(regexp_replace(coalesce(p_value, ''), '[^0-9A-Za-z]', '', 'g')) as v) n;
$$;

revoke all on function public.normalize_identification(text) from public, anon, authenticated, service_role;
comment on function public.normalize_identification(text) is
  'Upper case, only [0-9A-Z] (ASCII); NULL when it has no digit. Mirrors normalizeIdentification in src/lib/domain/parties.ts.';

-- ---------------------------------------------------------------------------
-- Report the rows that change meaning, then convert them
-- ---------------------------------------------------------------------------
-- A value changes meaning when the old digits-only rule and the new rule disagree (letters the old
-- rule dropped now count), when it has no digit (a placeholder such as "S/N": it becomes NULL), or when the new rule
-- makes buyers share a value they did not share before (a new duplicate; still only a warning).
-- The report goes to the migration output as NOTICEs.
do $$
declare
  r record;
  v_letters integer := 0;
  v_emptied integer := 0;
  v_groups integer := 0;
begin
  for r in
    select b.id, f.field, f.typed, f.old_digits, public.normalize_identification(f.typed) as new_value
    from public.buyers b
    cross join lateral (values
      ('document_number', b.document_number, b.document_number_normalized),
      ('tax_id', b.tax_id, b.tax_id_normalized)) f(field, typed, old_digits)
    where f.typed is not null
      and (public.normalize_identification(f.typed) is null
        or public.normalize_identification(f.typed) is distinct from f.old_digits)
  loop
    if r.new_value is null then
      v_emptied := v_emptied + 1;
      raise notice 'SAN-187 buyer % %: "%" has no digit (placeholder) and becomes NULL', r.id, r.field, r.typed;
    else
      v_letters := v_letters + 1;
      raise notice 'SAN-187 buyer % %: "%" (old digits: %) is now "%"', r.id, r.field, r.typed,
        coalesce(r.old_digits, 'none'), r.new_value;
    end if;
  end loop;
  for r in
    select f.field, public.normalize_identification(f.typed) as new_value, count(*) as buyers
    from public.buyers b
    cross join lateral (values
      ('document_number', b.document_number, b.document_number_normalized),
      ('tax_id', b.tax_id, b.tax_id_normalized)) f(field, typed, old_digits)
    where public.normalize_identification(f.typed) is not null
    group by f.field, public.normalize_identification(f.typed)
    having count(*) > 1 and count(distinct coalesce(f.old_digits, 'typed:' || f.typed)) > 1
  loop
    v_groups := v_groups + 1;
    raise notice 'SAN-187 % "%" is now shared by % buyers (new duplicate)', r.field, r.new_value, r.buyers;
  end loop;
  raise notice 'SAN-187 report: % value(s) changed meaning because of letters, % become NULL (no digit), % new duplicate group(s)',
    v_letters, v_emptied, v_groups;
end;
$$;

-- One summary audit entry with the typed values of every row that changes (the bulk UPDATE below
-- does not go through buyer_update, so it writes no per-row entries).
insert into public.audit_log (action, entity_type, entity_id, old_value, new_value)
select 'buyer.identification_normalize', 'buyer', null,
  jsonb_build_object('buyers', jsonb_agg(jsonb_build_object('id', c.id, 'document_number', c.document_number,
    'tax_id', c.tax_id) order by c.id)),
  jsonb_build_object('buyers', jsonb_agg(jsonb_build_object('id', c.id,
    'document_number', public.normalize_identification(c.document_number),
    'tax_id', public.normalize_identification(c.tax_id)) order by c.id))
from public.buyers c
where public.normalize_identification(c.document_number) is distinct from c.document_number
   or public.normalize_identification(c.tax_id) is distinct from c.tax_id
having count(*) > 0;

-- Drop the typed-text constraints and the generated columns (their indexes go with them), then
-- convert. The write guard is paused so updated_at (optimistic concurrency) is not bumped.
alter table public.buyers drop constraint buyers_document_number_valid;
alter table public.buyers drop constraint buyers_tax_id_valid;
alter table public.buyers drop column document_number_normalized;
alter table public.buyers drop column tax_id_normalized;

alter table public.buyers disable trigger buyers_guard_write;
update public.buyers
set document_number = public.normalize_identification(document_number),
    tax_id = public.normalize_identification(tax_id)
where public.normalize_identification(document_number) is distinct from document_number
   or public.normalize_identification(tax_id) is distinct from tax_id;
alter table public.buyers enable trigger buyers_guard_write;

alter table public.buyers
  add constraint buyers_document_number_valid check (document_number ~ '^[0-9A-Z]{1,30}$'),
  add constraint buyers_tax_id_valid check (tax_id ~ '^[0-9A-Z]{1,30}$');

comment on column public.buyers.document_number is
  'Document (DNI, passport, LE/LC...), normalised on write: upper case [0-9A-Z] only. Formatted when returned (src/lib/format.ts).';
comment on column public.buyers.tax_id is
  'CUIT/CUIL, normalised on write: upper case [0-9A-Z] only (11 digits for a CUIT). Formatted when returned.';

-- Duplicate detection and search compare the stored value: partial, NOT unique indexes (a duplicate
-- stays a warning). The ones from the original schema already cover it; kept for the stored columns.
create index if not exists buyers_document_number_idx on public.buyers (document_number)
  where document_number is not null;
create index if not exists buyers_tax_id_idx on public.buyers (tax_id) where tax_id is not null;

-- ---------------------------------------------------------------------------
-- buyer_validate: normalise on write (latest definition: 20261203000000)
-- ---------------------------------------------------------------------------
create or replace function public.buyer_validate(
  p_type text, p_first_name text, p_last_name text, p_business_name text, p_document_number text,
  p_tax_id text, p_phone text, p_address text, p_usual_collector_id uuid, p_notes text
)
returns public.buyers
language plpgsql
stable
set search_path = ''
as $$
declare
  v public.buyers;
begin
  v.type := nullif(btrim(p_type), '');
  if v.type is null or v.type not in ('individual', 'business') then
    raise exception 'buyer type must be individual or business' using errcode = 'invalid_parameter_value';
  end if;
  v.first_name := public.party_text(p_first_name, 'first name', 100);
  v.last_name := public.party_text(p_last_name, 'last name', 100);
  v.business_name := public.party_text(p_business_name, 'business name', 200);
  v.document_number := public.normalize_identification(public.party_text(p_document_number, 'document number', 30));
  v.tax_id := public.normalize_identification(public.party_text(p_tax_id, 'tax id', 30));
  v.phone := public.party_text(p_phone, 'phone', 50);
  v.address := public.party_text(p_address, 'address', 500);
  v.notes := public.party_text(p_notes, 'notes', 2000);
  if v.type = 'individual' and coalesce(v.first_name, v.last_name) is null then
    raise exception 'an individual buyer needs a first or last name' using errcode = 'invalid_parameter_value';
  end if;
  if v.type = 'business' and v.business_name is null then
    raise exception 'a business buyer needs a business name' using errcode = 'invalid_parameter_value';
  end if;
  if p_usual_collector_id is not null
     and not exists (select 1 from public.collectors where id = p_usual_collector_id) then
    raise exception 'usual collector % not found', p_usual_collector_id using errcode = 'no_data_found';
  end if;
  v.usual_collector_id := p_usual_collector_id;
  return v;
end;
$$;

revoke all on function public.buyer_validate(text, text, text, text, text, text, text, text, uuid, text)
  from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Portal: duplicate warning and a collector's new buyer (latest definitions: 20270134000000)
-- ---------------------------------------------------------------------------
-- Narrow duplicate warning: never reveal another collector's buyer or identifiers.
create or replace function public.portal_buyer_duplicate_warning(p_phone text, p_document text default null)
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
    or (public.normalize_identification(p_document) is not null
      and b.document_number = public.normalize_identification(p_document)));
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


revoke all on function public.portal_buyer_duplicate_warning(text, text) from public, anon, authenticated, service_role;
grant execute on function public.portal_buyer_duplicate_warning(text, text) to authenticated;
revoke all on function public.portal_sale_submit(uuid, uuid, uuid, text, date, date, text, jsonb, boolean, text) from public, anon, authenticated, service_role;
grant execute on function public.portal_sale_submit(uuid, uuid, uuid, text, date, date, text, jsonb, boolean, text) to authenticated;
