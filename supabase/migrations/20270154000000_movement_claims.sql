-- SAN-210 (S1-9): collector claims of a transfer (docs/received-money-design.md 3.3, 5.2, 5.9).

-- needs_review signals of a WEAK claim match (amount + date/time window only, 5.2 step 3).
-- A weak match is never trusted by itself: it needs a person when the payer looks like a customer of
-- ANOTHER collector. Single place of the rule so later tickets only extend it here.
--
-- Signals today (data on main):
--   payer_cuil_other_collector_buyer: the payer CUIL carried by the movement's ingestion event
--     (payload keys payer_cuil / payer_cuit / payer_tax_id), normalised with normalize_identification,
--     equals buyers.tax_id (rule 2) or its DNI (the middle 8 digits of an 11-digit CUIL) equals
--     buyers.document_number or buyers.tax_id (rule 3), and that buyer has active sales only with
--     other collectors (none with p_collector_id).
-- No payer data on the movement means no signal.
--
-- S1-11 (SAN-212, payer accounts) EXTENDS this function with the second trigger of 5.2:
--   payer_account_linked_other_collector: movements.payer_account_id is linked in payer_account_buyers
--   to a buyer of another collector, and with reading the CUIL from payer_accounts instead of the payload.
-- Callers only test for the existence of rows, so adding rows or signals is compatible.
create function public.movement_claim_conflict_signals(p_movement_id uuid, p_collector_id uuid)
returns table(signal text, buyer_id uuid, matched_by text)
language plpgsql stable security definer set search_path = '' as $$
declare v_cuil text; v_dni text;
begin
  select public.normalize_identification(coalesce(e.payload->>'payer_cuil', e.payload->>'payer_cuit', e.payload->>'payer_tax_id'))
    into v_cuil
    from public.ingestion_events e
    where e.movement_id = p_movement_id
      and coalesce(e.payload->>'payer_cuil', e.payload->>'payer_cuit', e.payload->>'payer_tax_id') is not null
    order by e.received_at, e.id limit 1;
  if v_cuil is null or v_cuil !~ '^[0-9]+$' then return; end if;
  -- Only personal CUILs (prefixes 20, 23, 24, 27) carry a DNI; company CUITs (30, 33, 34) do not.
  -- 7-digit DNIs are zero-padded inside the CUIL: compare without leading zeros (buyers may store either form).
  v_dni := case when length(v_cuil) = 11 and substr(v_cuil, 1, 2) in ('20','23','24','27')
    then nullif(ltrim(substr(v_cuil, 3, 8), '0'), '') end;
  -- buyers.tax_id and document_number are stored normalised (20270137): direct comparisons use their indexes.
  return query
    select 'payer_cuil_other_collector_buyer'::text, b.id,
      case when b.tax_id = v_cuil then 'tax_id' else 'document_number' end
    from public.buyers b
    where (b.tax_id = v_cuil
        or (v_dni is not null and (b.document_number = any(array[v_dni, lpad(v_dni, 8, '0')])
                                or b.tax_id = any(array[v_dni, lpad(v_dni, 8, '0')]))))
      and exists (select 1 from public.sales s where s.buyer_id = b.id and s.status in ('active','pending')
                  and s.collector_id <> p_collector_id)
      and not exists (select 1 from public.sales s where s.buyer_id = b.id and s.status in ('active','pending')
                  and s.collector_id = p_collector_id)
    order by b.id;
end $$;
revoke all on function public.movement_claim_conflict_signals(uuid, uuid) from public, anon, authenticated, service_role;

create table public.movement_claims (
  id uuid primary key default gen_random_uuid(),
  claimed_by uuid not null references public.profiles on delete restrict,
  collector_id uuid not null references public.collectors on delete restrict,
  operation_number text check (operation_number ~ '^[A-Z0-9]+$'),
  claimed_amount numeric(12,2) check (claimed_amount > 0 and claimed_amount <> 'NaN'::numeric),
  claimed_paid_at timestamptz,
  sale_id uuid not null references public.sales on delete restrict,
  installments jsonb not null check (jsonb_typeof(installments) = 'array' and jsonb_array_length(installments) > 0),
  status text not null default 'open' check (status in ('open','matched','conflict','withdrawn','expired')),
  match_kind text check (match_kind in ('operation_number','amount_window')),
  movement_id uuid references public.received_movements on delete restrict,
  ambiguous boolean not null default false,
  match_note text check (match_note in ('proposed','needs_review','already_allocated','no_allocation','not_applicable','conflict')),
  matched_at timestamptz,
  request_id text not null check (request_id = btrim(request_id) and length(request_id) between 1 and 1000),
  status_reason text check (status_reason = btrim(status_reason) and length(status_reason) between 1 and 1000),
  closed_by uuid references public.profiles on delete restrict,
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (claimed_by, request_id),
  check (operation_number is not null or (claimed_amount is not null and claimed_paid_at is not null)),
  check (status not in ('matched','conflict') or (movement_id is not null and match_kind is not null)),
  check (status <> 'open' or movement_id is null),
  check ((status in ('withdrawn','expired')) = (closed_at is not null and status_reason is not null and closed_by is not null))
);
-- One active claim per (collector, operation number) and one per (movement, collector).
create unique index movement_claims_collector_operation_key on public.movement_claims(collector_id, operation_number)
  where operation_number is not null and status in ('open','matched','conflict');
create unique index movement_claims_movement_collector_key on public.movement_claims(movement_id, collector_id)
  where status in ('matched','conflict');
create index movement_claims_open_idx on public.movement_claims(status, created_at) where status in ('open','conflict');
create index movement_claims_movement_idx on public.movement_claims(movement_id) where movement_id is not null;

-- A discrepancy reported by a source (amount or date differ on corroboration) is tracked apart from the claim
-- reasons, so resolving a claim conflict can never clear it (SAN-210 review).
alter table public.received_movements add column review_discrepancy boolean not null default false;

create function public.movement_claims_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if (new.id,new.claimed_by,new.collector_id,new.operation_number,new.claimed_amount,new.claimed_paid_at,new.sale_id,new.installments,new.request_id)
     is distinct from (old.id,old.claimed_by,old.collector_id,old.operation_number,old.claimed_amount,old.claimed_paid_at,old.sale_id,old.installments,old.request_id) then
    raise exception 'claim facts are immutable' using errcode = '23001';
  end if;
  if old.status in ('withdrawn','expired') and new.status is distinct from old.status then
    raise exception 'a closed claim cannot change' using errcode = '23001';
  end if;
  if old.movement_id is not null and new.movement_id is distinct from old.movement_id then
    raise exception 'claim movement is immutable' using errcode = '23001';
  end if;
  return new;
end $$;
create trigger movement_claims_guard before update on public.movement_claims for each row execute function public.movement_claims_guard();
create trigger zy_guard_created_at before update on public.movement_claims for each row execute function public.guard_created_at();
create trigger zz_set_updated_at before insert or update on public.movement_claims for each row execute function public.set_updated_at();
create trigger forbid_delete before delete on public.movement_claims for each row execute function public.received_money_forbid_delete();
create trigger forbid_truncate before truncate on public.movement_claims for each statement execute function public.received_money_forbid_delete();
alter table public.movement_claims enable row level security;
revoke all on public.movement_claims from public, anon, authenticated, service_role;
grant select on public.movement_claims to authenticated;
-- Staff only. Collectors never read the table: they use movement_claim_my_list.
create policy read_permission on public.movement_claims for select to authenticated using ((select public.has_permission('movement.view')));
revoke all on function public.movement_claims_guard() from public, anon, authenticated, service_role;

-- Matching window around the claimed date/time (5.2 step 3). S1-16 (settings) replaces the constant.
create function public.movement_claim_window() returns interval language sql stable set search_path = '' as $$ select interval '24 hours' $$;
revoke all on function public.movement_claim_window() from public, anon, authenticated, service_role;

-- review_reason values owned by the claim flow (resolve clears needs_review only for these).
create function public.movement_claim_review_reasons() returns text[] language sql immutable set search_path = '' as $$
  select array['Two claims for the same movement',
    'Weak claim match: the payer is linked to a buyer of another collector',
    'Claim disagrees with the existing allocation']
$$;
revoke all on function public.movement_claim_review_reasons() from public, anon, authenticated, service_role;

-- p_overwrite replaces a claim reason (never a foreign one) so the most important claim reason shows.
create function public.movement_claim_flag(p_movement_id uuid, p_reason text, p_overwrite boolean default false) returns void
language sql security definer set search_path = '' as $$
  update public.received_movements set needs_review = true,
    review_reason = case when review_reason is null or (p_overwrite and review_reason = any(public.movement_claim_review_reasons())) then p_reason else review_reason end
  where id = p_movement_id
$$;
revoke all on function public.movement_claim_flag(uuid, text, boolean) from public, anon, authenticated, service_role;

-- Proposes the claim's allocations on its movement. Caller holds the movement lock.
-- Returns false (writing nothing) when the claim cannot be applied as declared.
create function public.movement_claim_propose(p_claim_id uuid, p_method text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare c public.movement_claims; m public.received_movements; s public.sales; i public.installments; item jsonb; v_sum numeric; v_reserved numeric;
begin
  select * into strict c from public.movement_claims where id = p_claim_id;
  select * into strict m from public.received_movements where id = c.movement_id;
  select * into s from public.sales where id = c.sale_id;
  if not found or s.status not in ('active','pending') then return false; end if;
  if s.collector_id <> c.collector_id then return false; end if;
  if m.campaign_id is not null and m.campaign_id <> s.campaign_id then return false; end if;
  select coalesce(sum((value->>'amount')::numeric),0) into v_sum from jsonb_array_elements(c.installments);
  select coalesce(sum(amount),0) into v_reserved from public.movement_allocations where movement_id = m.id and status in ('proposed','applied');
  if v_sum > m.gross_amount - v_reserved then return false; end if;
  perform 1 from public.installments where id in (select (value->>'installment_id')::uuid from jsonb_array_elements(c.installments)) order by id for update;
  for item in select value from jsonb_array_elements(c.installments) loop
    perform 1 from public.installments ins join public.payment_plans pp on pp.id = ins.payment_plan_id
      where ins.id = (item->>'installment_id')::uuid and pp.sale_id = c.sale_id and ins.status <> 'annulled';
    if not found or (item->>'amount')::numeric > public.movement_installment_open((item->>'installment_id')::uuid) then return false; end if;
  end loop;
  for item in select value from jsonb_array_elements(c.installments) loop
    select * into i from public.installments where id = (item->>'installment_id')::uuid;
    insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by)
    values (m.id,'installment',c.sale_id,i.id,i.payment_plan_id,(item->>'amount')::numeric,'proposed',p_method,c.claimed_by);
  end loop;
  update public.received_movements set collector_id = s.collector_id where id = m.id and collector_id is null;
  return true;
end $$;
revoke all on function public.movement_claim_propose(uuid, text) from public, anon, authenticated, service_role;

-- Looks for the claim's movement (5.2 step 3). Lock order: movement, then claims by id, then installments.
create function public.movement_claim_match(p_claim_id uuid, p_request_id text) returns text
language plpgsql security definer set search_path = '' as $$
declare
  c public.movement_claims; m public.received_movements; v_ids uuid[]; v_kind text; v_window interval := public.movement_claim_window();
  v_others uuid[]; v_outcome text; v_note text; v_actor uuid := public.current_profile_id();
begin
  select * into c from public.movement_claims where id = p_claim_id;
  if not found then raise exception 'claim not found' using errcode = 'P0002'; end if;
  if c.status <> 'open' then return c.status; end if;
  if c.operation_number is not null then
    v_kind := 'operation_number';
    select coalesce(array_agg(id order by id), '{}') into v_ids from public.received_movements
      where operation_number = c.operation_number and direction = 'in' and (c.claimed_amount is null or gross_amount = c.claimed_amount);
  else
    v_kind := 'amount_window';
    select coalesce(array_agg(id order by id), '{}') into v_ids from public.received_movements
      where method = 'transfer' and direction = 'in' and status = 'unidentified' and gross_amount = c.claimed_amount
        and paid_at between c.claimed_paid_at - v_window and c.claimed_paid_at + v_window;
  end if;
  if cardinality(v_ids) = 0 then return 'open'; end if;
  if cardinality(v_ids) > 1 then
    update public.movement_claims set ambiguous = true where id = c.id and not ambiguous;
    return 'open';
  end if;
  select * into m from public.received_movements where id = v_ids[1] for update;
  select * into c from public.movement_claims where id = p_claim_id for update;
  if c.status <> 'open' then return c.status; end if;
  if v_kind = 'amount_window' and m.status <> 'unidentified' then return 'open'; end if;
  if exists (select 1 from public.movement_claims where movement_id = m.id and collector_id = c.collector_id and status in ('matched','conflict')) then
    -- A second claim of the same collector on the same movement: visible in the report, never silent.
    update public.movement_claims set ambiguous = true where id = c.id and not ambiguous;
    return 'open';
  end if;
  if m.status in ('confirmed','partially_applied','not_applicable','returned','reverted')
     or exists (select 1 from public.movement_allocations where movement_id = m.id and status = 'applied') then
    -- Already settled: the claim cannot change anything. It matches without conflict, review or allocation.
    update public.movement_claims set status = 'matched', movement_id = m.id, match_kind = v_kind, matched_at = now(), ambiguous = false, match_note = 'no_allocation' where id = c.id;
    v_outcome := 'matched'; v_note := 'no_allocation';
  else
    select array_agg(id order by id) into v_others from (
      select id from public.movement_claims where movement_id = m.id and status in ('matched','conflict') and id <> c.id order by id for update) q;
    if v_others is not null then
      update public.movement_claims set status = 'conflict', movement_id = m.id, match_kind = v_kind, matched_at = now(), ambiguous = false, match_note = 'conflict' where id = c.id;
      update public.movement_claims set status = 'conflict', match_note = 'conflict' where id = any(v_others) and status <> 'conflict';
      update public.movement_allocations set status = 'released', released_by = coalesce(v_actor, c.claimed_by), released_at = now(), release_reason = 'Claim conflict'
        where movement_id = m.id and status = 'proposed' and payment_id is null and method in ('collector_claim','collector_claim_window');
      perform public.movement_claim_flag(m.id, (public.movement_claim_review_reasons())[1], true);
      v_outcome := 'conflict'; v_note := 'conflict';
    else
      v_outcome := 'matched';
      update public.movement_claims set status = 'matched', movement_id = m.id, match_kind = v_kind, matched_at = now(), ambiguous = false where id = c.id;
      if v_kind = 'amount_window' then
        if exists (select 1 from public.movement_claim_conflict_signals(m.id, c.collector_id)) then
          perform public.movement_claim_flag(m.id, (public.movement_claim_review_reasons())[2]);
          v_note := 'needs_review';
        elsif m.needs_review then v_note := 'needs_review';
        elsif public.movement_claim_propose(c.id, 'collector_claim_window') then v_note := 'proposed';
        else v_note := 'not_applicable'; end if;
      elsif exists (select 1 from public.movement_allocations where movement_id = m.id and status in ('proposed','applied')) then
        if exists (select 1 from public.movement_allocations where movement_id = m.id and status in ('proposed','applied') and sale_id is distinct from c.sale_id) then
          perform public.movement_claim_flag(m.id, (public.movement_claim_review_reasons())[3]); v_note := 'needs_review';
        else v_note := 'already_allocated'; end if;
      elsif m.needs_review then v_note := 'needs_review';
      elsif public.movement_claim_propose(c.id, 'collector_claim') then v_note := 'proposed';
      else v_note := 'not_applicable'; end if;
      -- A claim that cannot be applied is a problem of the claim, not of the movement: the movement is not flagged,
      -- the claim stays matched with a note and the open-claims report shows it.
      update public.movement_claims set match_note = v_note where id = c.id;
    end if;
  end if;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,request_id)
  values (v_actor,'movement_claim.match','movement_claim',c.id::text,
    jsonb_build_object('claim',(select to_jsonb(x) from public.movement_claims x where x.id = c.id),'movement_id',m.id,'outcome',v_outcome,'note',v_note),p_request_id);
  return v_outcome;
end $$;
revoke all on function public.movement_claim_match(uuid, text) from public, anon, authenticated, service_role;

-- Flow 5.3: when a movement arrives, the matcher runs for the open claims that could match it.
create function public.movement_claims_match_open(p_movement_id uuid, p_request_id text) returns integer
language plpgsql security definer set search_path = '' as $$
declare m public.received_movements; r record; v_n integer := 0;
begin
  select * into strict m from public.received_movements where id = p_movement_id;
  for r in select id from public.movement_claims where status = 'open' and (
      (operation_number is not null and operation_number = m.operation_number and (claimed_amount is null or claimed_amount = m.gross_amount))
      or (operation_number is null and m.method = 'transfer' and claimed_amount = m.gross_amount
          and m.paid_at between claimed_paid_at - public.movement_claim_window() and claimed_paid_at + public.movement_claim_window()))
    order by created_at, id loop
    if public.movement_claim_match(r.id, p_request_id) <> 'open' then v_n := v_n + 1; end if;
  end loop;
  return v_n;
end $$;
revoke all on function public.movement_claims_match_open(uuid, text) from public, anon, authenticated, service_role;

-- Re-evaluates the pending WEAK proposals of a movement when payer data arrives late (a corroboration by another
-- source, or S1-11's movement_set_payer). If the payer now looks like a buyer of another collector, the weak
-- proposal is released and the movement needs a person (5.2 step 3). Internal: callers hold no lock requirement,
-- the function locks the movement first and then its claims by id. Returns true when something was flagged.
create function public.movement_claim_reevaluate_weak(p_movement_id uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare m public.received_movements; c public.movement_claims; v_actor uuid := public.current_profile_id(); v_flagged boolean := false;
begin
  select * into m from public.received_movements where id = p_movement_id for update;
  if not found then return false; end if;
  for c in select * from public.movement_claims where movement_id = m.id and status = 'matched' and match_kind = 'amount_window' and match_note = 'proposed'
    order by id for update loop
    if exists (select 1 from public.movement_claim_conflict_signals(m.id, c.collector_id)) then
      update public.movement_allocations set status = 'released', released_by = coalesce(v_actor, c.claimed_by), released_at = now(),
        release_reason = 'Weak claim re-evaluated: payer data arrived'
        where movement_id = m.id and sale_id = c.sale_id and status = 'proposed' and payment_id is null and method = 'collector_claim_window';
      update public.movement_claims set match_note = 'needs_review' where id = c.id;
      perform public.movement_claim_flag(m.id, (public.movement_claim_review_reasons())[2]);
      insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value)
      values (v_actor,'movement_claim.reevaluate','movement_claim',c.id::text,jsonb_build_object('movement_id',m.id,'outcome','needs_review'));
      v_flagged := true;
    end if;
  end loop;
  return v_flagged;
end $$;
revoke all on function public.movement_claim_reevaluate_weak(uuid) from public, anon, authenticated, service_role;

create function public.movement_claim_view(p_claim_id uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('claim_id', id, 'status', case status when 'conflict' then 'in_review' else status end)
  from public.movement_claims where id = p_claim_id
$$;
revoke all on function public.movement_claim_view(uuid) from public, anon, authenticated, service_role;

create function public.movement_claim_submit(p_sale_id uuid, p_items jsonb, p_operation_number text, p_claimed_amount numeric, p_claimed_paid_at timestamptz, p_request_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.current_profile_id(); v_collector uuid; s public.sales; item jsonb; v_id uuid; v_amount numeric; v_sum numeric := 0;
  v_op text := nullif(regexp_replace(upper(coalesce(p_operation_number,'')), '[^A-Z0-9]', '', 'g'), ''); c public.movement_claims;
  v_ids uuid[] := '{}'; v_items jsonb := '[]'::jsonb;
begin
  if not coalesce(public.has_permission('movement.claim_own'), false) then
    raise exception 'permission denied: movement.claim_own is required' using errcode = '42501';
  end if;
  select id into v_collector from public.collectors where user_profile_id = v_actor and status = 'active';
  if v_collector is null then raise exception 'permission denied: no active collector for this user' using errcode = '42501'; end if;
  if nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id) > 1000 then
    raise exception 'invalid request id' using errcode = '22023';
  end if;
  select * into c from public.movement_claims where claimed_by = v_actor and request_id = p_request_id;
  if found then return public.movement_claim_view(c.id) || jsonb_build_object('replay', true); end if;
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 100
     or (v_op is null and (p_claimed_amount is null or p_claimed_paid_at is null))
     or (p_claimed_amount is not null and (p_claimed_amount <= 0 or p_claimed_amount = 'NaN'::numeric or p_claimed_amount >= 10000000000 or p_claimed_amount <> round(p_claimed_amount,2)))
     or (p_claimed_paid_at is not null and p_claimed_paid_at > now() + interval '5 minutes') or length(coalesce(v_op,'')) > 200 then
    raise exception 'invalid claim' using errcode = '22023';
  end if;
  select * into s from public.sales where id = p_sale_id;
  if not found or not public.is_own_collector(s.collector_id) then raise exception 'sale not found' using errcode = 'P0002'; end if;
  if s.status not in ('active','pending') then raise exception 'invalid sale' using errcode = '22023'; end if;
  for item in select value from jsonb_array_elements(p_items) loop
    begin
      if jsonb_typeof(item) <> 'object' or jsonb_typeof(item->'installment_id') <> 'string' or jsonb_typeof(item->'amount') <> 'number' then raise exception 'invalid item'; end if;
      v_id := (item->>'installment_id')::uuid; v_amount := (item->>'amount')::numeric;
      if v_amount <= 0 or v_amount >= 10000000000 or v_amount <> round(v_amount,2) or v_id = any(v_ids) then raise exception 'invalid item'; end if;
    exception when others then raise exception 'invalid item' using errcode = '22023'; end;
    perform 1 from public.installments ins join public.payment_plans pp on pp.id = ins.payment_plan_id
      where ins.id = v_id and pp.sale_id = p_sale_id and ins.status in ('pending','overdue')
        and ins.amount - coalesce((select sum(pi.amount_applied) from public.payment_installments pi join public.payments p on p.id = pi.payment_id
              where pi.installment_id = ins.id and p.status not in ('annulled','adjusted')),0) >= v_amount;
    if not found then raise exception 'invalid installment' using errcode = '22023'; end if;
    v_ids := v_ids || v_id; v_sum := v_sum + v_amount;
    v_items := v_items || jsonb_build_array(jsonb_build_object('installment_id', v_id, 'amount', v_amount));
  end loop;
  if p_claimed_amount is not null and v_sum <> p_claimed_amount then raise exception 'items do not add up to the claimed amount' using errcode = '22023'; end if;
  -- Serialises with movement_ingest on the same operation number: neither side can commit without seeing the
  -- other. Window claims (no operation number) take no lock: the open-claims report is their safety net.
  if v_op is not null then perform pg_advisory_xact_lock(hashtextextended('op:' || v_op, 210)); end if;
  -- Lock order movement -> sale (movement_confirm): the candidate movements are locked BEFORE the claim insert,
  -- whose foreign key takes KEY SHARE on the sale. The matcher then finds them already locked.
  if v_op is not null then
    perform 1 from public.received_movements where operation_number = v_op and direction = 'in' order by id for update;
  else
    perform 1 from public.received_movements where method = 'transfer' and direction = 'in' and status = 'unidentified' and gross_amount = p_claimed_amount
      and paid_at between p_claimed_paid_at - public.movement_claim_window() and p_claimed_paid_at + public.movement_claim_window() order by id for update;
  end if;
  begin
    insert into public.movement_claims(claimed_by,collector_id,operation_number,claimed_amount,claimed_paid_at,sale_id,installments,request_id)
    values (v_actor,v_collector,v_op,p_claimed_amount,p_claimed_paid_at,p_sale_id,v_items,p_request_id) returning * into c;
  exception when unique_violation then
    select * into c from public.movement_claims where claimed_by = v_actor and request_id = p_request_id;
    if found then return public.movement_claim_view(c.id) || jsonb_build_object('replay', true); end if;
    raise exception 'an active claim for this operation number already exists' using errcode = '23505';
  end;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,request_id)
  values (v_actor,'movement_claim.submit','movement_claim',c.id::text,to_jsonb(c),p_request_id);
  perform public.movement_claim_match(c.id, p_request_id);
  return public.movement_claim_view(c.id) || jsonb_build_object('replay', false);
end $$;

-- Staff: run the matcher again for an open claim (for example after an ambiguity was cleared).
create function public.movement_claim_rematch(p_claim_id uuid, p_request_id text) returns text
language plpgsql security definer set search_path = '' as $$
begin
  if not coalesce(public.has_permission('movement.identify'), false) then
    raise exception 'permission denied: movement.identify is required' using errcode = '42501';
  end if;
  if nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id) > 1000 then
    raise exception 'invalid request id' using errcode = '22023';
  end if;
  return public.movement_claim_match(p_claim_id, p_request_id);
end $$;

create function public.movement_claim_withdraw(p_claim_id uuid, p_reason text, p_request_id text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.current_profile_id(); c public.movement_claims; v_staff boolean := coalesce(public.has_permission('movement.identify'), false);
  v_reason text := nullif(btrim(p_reason), '');
begin
  if not v_staff and not coalesce(public.has_permission('movement.claim_own'), false) then
    raise exception 'permission denied: movement.claim_own is required' using errcode = '42501';
  end if;
  if v_reason is null or length(v_reason) > 1000 or nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id) > 1000 then
    raise exception 'invalid reason or request id' using errcode = '22023';
  end if;
  select * into c from public.movement_claims where id = p_claim_id;
  if not found or (not v_staff and not public.is_own_collector(c.collector_id)) then raise exception 'claim not found' using errcode = 'P0002'; end if;
  if c.movement_id is not null then perform 1 from public.received_movements where id = c.movement_id for update; end if;
  select * into c from public.movement_claims where id = p_claim_id for update;
  if c.status not in ('open','matched','conflict') then raise exception 'claim cannot be withdrawn' using errcode = '22023'; end if;
  if exists (select 1 from public.movement_allocations where movement_id = c.movement_id and sale_id = c.sale_id and status = 'applied' and method in ('collector_claim','collector_claim_window')) then
    raise exception 'claim already applied' using errcode = '22023';
  end if;
  update public.movement_allocations set status = 'released', released_by = v_actor, released_at = now(), release_reason = v_reason
    where movement_id = c.movement_id and sale_id = c.sale_id and status = 'proposed' and payment_id is null and method in ('collector_claim','collector_claim_window');
  update public.movement_claims set status = 'withdrawn', status_reason = v_reason, closed_by = v_actor, closed_at = now() where id = c.id;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
  values (v_actor,'movement_claim.withdraw','movement_claim',c.id::text,to_jsonb(c),(select to_jsonb(x) from public.movement_claims x where x.id = c.id),v_reason,p_request_id);
end $$;

-- Manual expiry (Stage 1 has no scheduler): closes a claim that never found its movement.
create function public.movement_claim_expire(p_claim_id uuid, p_reason text, p_request_id text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := public.current_profile_id(); c public.movement_claims; v_reason text := nullif(btrim(p_reason), '');
begin
  if not coalesce(public.has_permission('movement.identify'), false) then
    raise exception 'permission denied: movement.identify is required' using errcode = '42501';
  end if;
  if v_reason is null or length(v_reason) > 1000 or nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id) > 1000 then
    raise exception 'invalid reason or request id' using errcode = '22023';
  end if;
  select * into c from public.movement_claims where id = p_claim_id for update;
  if not found then raise exception 'claim not found' using errcode = 'P0002'; end if;
  if c.status <> 'open' then raise exception 'only an open claim can expire' using errcode = '22023'; end if;
  update public.movement_claims set status = 'expired', status_reason = v_reason, closed_by = v_actor, closed_at = now() where id = c.id;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
  values (v_actor,'movement_claim.expire','movement_claim',c.id::text,to_jsonb(c),(select to_jsonb(x) from public.movement_claims x where x.id = c.id),v_reason,p_request_id);
end $$;

-- 5.9: administración picks one claim (the others are withdrawn) or none (allocate by hand afterwards).
create function public.movement_claim_resolve(p_movement_id uuid, p_claim_id uuid, p_reason text, p_request_id text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.current_profile_id(); m public.received_movements; c public.movement_claims; v_reason text := nullif(btrim(p_reason), '');
  v_ids uuid[]; v_result jsonb; v_old jsonb;
begin
  if not coalesce(public.has_permission('movement.identify'), false) then
    raise exception 'permission denied: movement.identify is required' using errcode = '42501';
  end if;
  if v_reason is null or length(v_reason) > 1000 or nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id) > 1000 then
    raise exception 'invalid reason or request id' using errcode = '22023';
  end if;
  select * into m from public.received_movements where id = p_movement_id for update;
  if not found then raise exception 'movement not found' using errcode = 'P0002'; end if;
  select new_value into v_result from public.audit_log where action = 'movement_claim.resolve' and entity_type = 'received_movement'
    and entity_id = p_movement_id::text and request_id = p_request_id order by created_at, id limit 1;
  if found then return v_result; end if;
  if m.status in ('confirmed','not_applicable','returned','reverted') then raise exception 'movement cannot be resolved' using errcode = '22023'; end if;
  select array_agg(id order by id) into v_ids from (
    select id from public.movement_claims where movement_id = p_movement_id and status in ('matched','conflict') order by id for update) q;
  if v_ids is null or (p_claim_id is not null and not p_claim_id = any(v_ids)) then raise exception 'claim not found for this movement' using errcode = '22023'; end if;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.id), '[]'::jsonb) into v_old from public.movement_claims x where x.id = any(v_ids);
  update public.movement_claims set status = 'withdrawn', status_reason = v_reason, closed_by = v_actor, closed_at = now()
    where id = any(v_ids) and id is distinct from p_claim_id;
  update public.movement_allocations set status = 'released', released_by = v_actor, released_at = now(), release_reason = v_reason
    where movement_id = p_movement_id and status = 'proposed' and payment_id is null and method in ('collector_claim','collector_claim_window')
      and sale_id is distinct from (select sale_id from public.movement_claims where id = p_claim_id);
  -- Only the review raised by the claim flow is cleared; an unrelated review_reason survives.
  -- A discrepancy reported by a source (review_discrepancy) is never cleared here: it keeps needs_review.
  update public.received_movements set needs_review = review_discrepancy,
    review_reason = case when review_discrepancy then 'Conflicting amount or Buenos Aires payment date' end
    where id = p_movement_id and review_reason = any(public.movement_claim_review_reasons());
  if p_claim_id is not null then
    select * into c from public.movement_claims where id = p_claim_id;
    update public.movement_claims set status = 'matched' where id = p_claim_id;
    if not exists (select 1 from public.movement_allocations where movement_id = p_movement_id and sale_id = c.sale_id and status = 'proposed'
                   and method in ('collector_claim','collector_claim_window'))
       and not public.movement_claim_propose(p_claim_id, case c.match_kind when 'amount_window' then 'collector_claim_window' else 'collector_claim' end) then
      raise exception 'the chosen claim cannot be applied to this movement' using errcode = '22023';
    end if;
  end if;
  v_result := jsonb_build_object('movement_id', p_movement_id, 'chosen_claim_id', p_claim_id, 'claims_before', v_old,
    'claims_after', (select coalesce(jsonb_agg(to_jsonb(x) order by x.id), '[]'::jsonb) from public.movement_claims x where x.id = any(v_ids)));
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,reason,request_id)
  values (v_actor,'movement_claim.resolve','received_movement',p_movement_id::text,v_result,v_reason,p_request_id);
  return v_result;
end $$;

-- Staff report of claims that still need a person. No payer data.
create function public.movement_claims_open_report(p_min_age_days integer default 0)
returns table(claim_id uuid, collector_id uuid, collector_name text, operation_number text, claimed_amount numeric, claimed_paid_at timestamptz,
  sale_id uuid, status text, match_kind text, match_note text, ambiguous boolean, movement_id uuid, movement_needs_review boolean, age_days integer, created_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(public.has_permission('movement.view'), false) then
    raise exception 'permission denied: movement.view is required' using errcode = '42501';
  end if;
  if p_min_age_days is null or p_min_age_days < 0 then raise exception 'invalid age' using errcode = '22023'; end if;
  return query
    select c.id, c.collector_id, col.display_name, c.operation_number, c.claimed_amount, c.claimed_paid_at, c.sale_id, c.status, c.match_kind, c.match_note,
      c.ambiguous, c.movement_id, coalesce(m.needs_review, false), (current_date - c.created_at::date)::integer, c.created_at
    from public.movement_claims c join public.collectors col on col.id = c.collector_id
    left join public.received_movements m on m.id = c.movement_id
    where (c.status in ('open','conflict') or (c.status = 'matched' and (m.needs_review or c.match_note in ('not_applicable','no_allocation'))))
      and (current_date - c.created_at::date) >= p_min_age_days
    order by c.created_at, c.id;
end $$;

-- Collector: own claims only. 'conflict' is shown as 'in_review'; nothing about the other claimant or the payer.
create function public.movement_claim_my_list()
returns table(claim_id uuid, status text, operation_number text, claimed_amount numeric, claimed_paid_at timestamptz, sale_id uuid, created_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(public.has_permission('movement.view_own'), false) then
    raise exception 'permission denied: movement.view_own is required' using errcode = '42501';
  end if;
  return query
    select c.id, case c.status when 'conflict' then 'in_review' else c.status end, c.operation_number, c.claimed_amount, c.claimed_paid_at, c.sale_id, c.created_at
    from public.movement_claims c where public.is_own_collector(c.collector_id) order by c.created_at desc, c.id;
end $$;

revoke all on function public.movement_claim_submit(uuid,jsonb,text,numeric,timestamptz,text), public.movement_claim_rematch(uuid,text),
  public.movement_claim_withdraw(uuid,text,text), public.movement_claim_expire(uuid,text,text), public.movement_claim_resolve(uuid,uuid,text,text),
  public.movement_claims_open_report(integer), public.movement_claim_my_list() from public, anon, authenticated, service_role;
grant execute on function public.movement_claim_submit(uuid,jsonb,text,numeric,timestamptz,text), public.movement_claim_rematch(uuid,text),
  public.movement_claim_withdraw(uuid,text,text), public.movement_claim_expire(uuid,text,text), public.movement_claim_resolve(uuid,uuid,text,text),
  public.movement_claims_open_report(integer), public.movement_claim_my_list() to authenticated;

-- Latest movement_ingest (20270149) plus the claim matcher for the movement that just arrived (5.3).
create or replace function public.movement_ingest(
  p_source text, p_source_ref text, p_gross_amount numeric, p_currency text,
  p_paid_at timestamptz, p_paid_at_precision text, p_direction text,
  p_operation_number text, p_receiving_account text, p_provider_fee numeric,
  p_concept text, p_payload jsonb, p_verification_result jsonb, p_verification text,
  p_method text, p_collector_id uuid, p_created_by uuid, p_request_id text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  e public.ingestion_events; m public.received_movements; old_m public.received_movements;
  v_operation text := nullif(regexp_replace(upper(p_operation_number), '[^A-Z0-9]', '', 'g'), '');
  v_account text := nullif(btrim(p_receiving_account), '');
  v_created boolean := false; v_conflict boolean; v_levels text[] := array['unverified','declared','authenticated','provider_confirmed','statement_confirmed'];
begin
  insert into public.ingestion_events(source, source_ref, payload, payload_hash, verification_result)
  values (p_source, p_source_ref, p_payload, encode(extensions.digest(convert_to(coalesce(p_payload, 'null'::jsonb)::text, 'UTF8'), 'sha256'), 'hex'), p_verification_result)
  on conflict (source, source_ref) do nothing returning * into e;
  if e.id is null then
    select * into strict e from public.ingestion_events where source = p_source and source_ref = p_source_ref;
    select * into m from public.received_movements where id = e.movement_id;
    return jsonb_build_object('movement_id',e.movement_id,'event_id',e.id,'created',false,'replay',true,'needs_review',coalesce(m.needs_review,false));
  end if;
  if p_currency is distinct from 'ARS' or p_direction is distinct from 'in' then
    update public.ingestion_events set status = case when p_currency is distinct from 'ARS' then 'failed' else 'ignored' end,
      error = case when p_currency is distinct from 'ARS' then 'unsupported currency' else 'unsupported direction' end, processed_at = now() where id = e.id;
    return jsonb_build_object('movement_id',null,'event_id',e.id,'created',false,'replay',false,'needs_review',false);
  end if;
  if p_verification is null or array_position(v_levels,p_verification) is null or (p_collector_id is not null and p_source <> 'collector_cash') then
    raise exception 'invalid verification or collector' using errcode = '22023';
  end if;
  if v_operation is not null and v_account is null then
    raise exception 'operation number requires receiving account' using errcode = '22023';
  end if;
  if v_operation is not null then
    perform pg_advisory_xact_lock(hashtextextended(jsonb_build_array(v_account,v_operation)::text, 205));
    select * into m from public.received_movements where receiving_account = v_account and operation_number = v_operation and direction = 'in' for update;
  end if;
  if m.id is null then
    -- Same keys as movement_claim_submit (SAN-210): a claim and its movement cannot both commit unseen.
    if v_operation is not null then perform pg_advisory_xact_lock(hashtextextended('op:' || v_operation, 210)); end if;
    insert into public.received_movements(source,source_ref,gross_amount,currency,paid_at,paid_at_precision,direction,operation_number,receiving_account,provider_fee,net_amount,concept,verification,verified_at,method,collector_id,custody,created_by)
    values(p_source,p_source_ref,p_gross_amount,p_currency,p_paid_at,p_paid_at_precision,p_direction,v_operation,v_account,p_provider_fee,case when p_provider_fee is not null then p_gross_amount-p_provider_fee end,nullif(btrim(p_concept),''),p_verification,case when p_verification <> 'unverified' then now() end,p_method,p_collector_id,case when p_source = 'collector_cash' then 'collector' else 'bomberos' end,p_created_by)
    returning * into m;
    v_created := true;
  else
    old_m := m;
    v_conflict := m.gross_amount is distinct from p_gross_amount or (m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date is distinct from (p_paid_at at time zone 'America/Argentina/Buenos_Aires')::date;
    update public.received_movements set
      verification = case when array_position(v_levels,p_verification) > array_position(v_levels,m.verification) then p_verification else m.verification end,
      verified_at = case when array_position(v_levels,p_verification) > array_position(v_levels,m.verification) then now() else m.verified_at end,
      needs_review = m.needs_review or v_conflict,
      review_discrepancy = m.review_discrepancy or v_conflict,
      review_reason = case when v_conflict then coalesce(m.review_reason,'Conflicting amount or Buenos Aires payment date') else m.review_reason end
    where id = m.id returning * into m;
  end if;
  -- The event must point at the movement BEFORE the claim matcher runs: the conflict signals read the payer from it.
  update public.ingestion_events set movement_id = m.id, status = 'processed', processed_at = now() where id = e.id;
  if v_created then
    perform public.movement_identify_deterministic(m.id);
    perform public.movement_claims_match_open(m.id, p_request_id);
    select * into m from public.received_movements where id = m.id;
  else
    -- Late payer data (a corroboration) re-evaluates the pending weak claim proposals.
    if public.movement_claim_reevaluate_weak(m.id) then select * into m from public.received_movements where id = m.id; end if;
  end if;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
  values(p_created_by,case when v_created then 'movement.create' else 'movement.corroborate' end,'received_movement',m.id::text,case when v_created then null else to_jsonb(old_m) end,case when v_created then to_jsonb(m) || jsonb_build_object('allocations', (select coalesce(jsonb_agg(to_jsonb(a) order by a.id),'[]'::jsonb) from public.movement_allocations a where a.movement_id=m.id)) else to_jsonb(m) end,p_request_id);
  return jsonb_build_object('movement_id',m.id,'event_id',e.id,'created',v_created,'replay',false,'needs_review',m.needs_review);
end $$;

-- Latest movement_review_clear (20270149): a person clearing the review also clears the source discrepancy.
create or replace function public.movement_review_clear(p_movement_id uuid, p_reason text, p_request_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.current_profile_id();
  v_old public.received_movements;
  v_new public.received_movements;
  v_reason text := nullif(btrim(p_reason), '');
begin
  if not coalesce(public.has_permission('movement.identify'), false) then
    raise exception 'permission denied: movement.identify is required' using errcode = '42501';
  end if;
  if v_reason is null or length(v_reason) > 1000 or nullif(btrim(p_request_id), '') is null
     or p_request_id <> btrim(p_request_id) or length(p_request_id) > 1000 then
    raise exception 'invalid reason or request id' using errcode = '22023';
  end if;
  select * into v_old from public.received_movements where id = p_movement_id for update;
  if not found then raise exception 'movement not found' using errcode = 'P0002'; end if;
  if not v_old.needs_review then raise exception 'movement does not require review' using errcode = '22023'; end if;
  update public.received_movements set needs_review = false, review_reason = null, review_discrepancy = false
    where id = p_movement_id returning * into v_new;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
  values(v_actor,'movement.review_clear','received_movement',p_movement_id::text,to_jsonb(v_old),to_jsonb(v_new),v_reason,p_request_id);
end $$;
