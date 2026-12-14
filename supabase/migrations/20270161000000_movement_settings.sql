-- SAN-217 (S1-16): thresholds and windows of the received-money flow as audited settings
-- (docs/received-money-design.md 5.2, 5.4, 5.9, Q4; permission movement.settings from 20270146).

-- Exactly one row (id is always true). Seeded with the defaults below.
--   claim_expiry_days: a claim open longer than this is reported for manual expiry (no scheduler in Stage 1).
--   cash_max_days_without_settlement: cash held by a collector longer than this is overdue in "A rendir".
--   match_window_hours: amount + date/time window of a weak claim match (movement_claim_match).
--   Readers today: only match_window_hours (movement_claim_window, used by movement_claim_match). The other three
--   are stored for the flows that will read them (claim expiry report/expiry, S1-8 cash ageing, Q4 tolerance).
--   amount_tolerance: remainder (in pesos) below which the "unique cents" tag is not an overpayment (Q4).
--     0 until a consumer exists; no function reads it yet.
create table public.movement_settings (
  id boolean primary key default true check (id),
  claim_expiry_days integer not null default 7 check (claim_expiry_days between 1 and 365),
  cash_max_days_without_settlement integer not null default 30 check (cash_max_days_without_settlement between 1 and 365),
  match_window_hours integer not null default 24 check (match_window_hours between 1 and 168),
  amount_tolerance numeric(12,2) not null default 0 check (amount_tolerance >= 0 and amount_tolerance <= 100),
  updated_by uuid references public.profiles on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
insert into public.movement_settings default values;

create trigger zy_guard_created_at before update on public.movement_settings for each row execute function public.guard_created_at();
create trigger zz_set_updated_at before insert or update on public.movement_settings for each row execute function public.set_updated_at();
create trigger forbid_delete before delete on public.movement_settings for each row execute function public.received_money_forbid_delete();
create trigger forbid_truncate before truncate on public.movement_settings for each statement execute function public.received_money_forbid_delete();
alter table public.movement_settings enable row level security;
revoke all on public.movement_settings from public, anon, authenticated, service_role;
grant select on public.movement_settings to authenticated;
create policy read_permission on public.movement_settings for select to authenticated
  using ((select public.has_permission('movement.view')) or (select public.has_permission('movement.settings')));

-- Internal readers (called by SECURITY DEFINER functions only). movement_claim_window() replaces the fixed 24 hours of 20270154.
create or replace function public.movement_claim_window() returns interval language sql stable security definer set search_path = '' as $$
  select make_interval(hours => match_window_hours) from public.movement_settings
$$;
create function public.movement_claim_expiry_days() returns integer language sql stable security definer set search_path = '' as $$
  select claim_expiry_days from public.movement_settings
$$;
create function public.movement_amount_tolerance() returns numeric language sql stable security definer set search_path = '' as $$
  select amount_tolerance from public.movement_settings
$$;
revoke all on function public.movement_claim_window(), public.movement_claim_expiry_days(), public.movement_amount_tolerance()
  from public, anon, authenticated, service_role;

-- Staff read: the people who see the movements and who edit the settings.
create function public.movement_settings_get() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not (coalesce(public.has_permission('movement.view'), false) or coalesce(public.has_permission('movement.settings'), false)) then
    raise exception 'permission denied: movement.view or movement.settings is required' using errcode = '42501';
  end if;
  return (select jsonb_build_object('claim_expiry_days', claim_expiry_days,
    'cash_max_days_without_settlement', cash_max_days_without_settlement,
    'match_window_hours', match_window_hours, 'amount_tolerance', amount_tolerance,
    'updated_at', updated_at, 'updated_by', updated_by) from public.movement_settings);
end $$;

-- Replaces the four values at once. Idempotent per request id (a replay returns the first result).
create function public.movement_settings_update(p_claim_expiry_days integer, p_cash_max_days_without_settlement integer,
  p_match_window_hours integer, p_amount_tolerance numeric, p_reason text, p_request_id text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.current_profile_id(); o public.movement_settings; v_old jsonb; v_new jsonb;
  v_reason text := nullif(btrim(p_reason, E' \t\r\n'), '');
begin
  if not coalesce(public.has_permission('movement.settings'), false) then
    raise exception 'permission denied: movement.settings is required' using errcode = '42501';
  end if;
  if nullif(btrim(p_request_id), '') is null or p_request_id <> btrim(p_request_id) or length(p_request_id) > 1000
     or v_reason is null or length(v_reason) > 1000 then
    raise exception 'invalid reason or request id' using errcode = '22023';
  end if;
  if p_claim_expiry_days is null or p_claim_expiry_days not between 1 and 365
     or p_cash_max_days_without_settlement is null or p_cash_max_days_without_settlement not between 1 and 365
     or p_match_window_hours is null or p_match_window_hours not between 1 and 168
     or p_amount_tolerance is null or p_amount_tolerance = 'NaN'::numeric or p_amount_tolerance not between 0 and 100
     or p_amount_tolerance <> round(p_amount_tolerance, 2) then
    raise exception 'setting out of range' using errcode = '22023';
  end if;
  -- The single row is the lock: concurrent updates serialise here, then replays are detected.
  select * into o from public.movement_settings where id for update;
  select new_value into v_new from public.audit_log where action = 'movement_settings.update' and entity_type = 'movement_settings'
    and entity_id = 'singleton' and request_id = p_request_id order by created_at, id limit 1;
  if found then return v_new; end if;
  v_old := to_jsonb(o);
  update public.movement_settings set claim_expiry_days = p_claim_expiry_days,
    cash_max_days_without_settlement = p_cash_max_days_without_settlement, match_window_hours = p_match_window_hours,
    amount_tolerance = p_amount_tolerance, updated_by = v_actor where id;
  select to_jsonb(x) into v_new from public.movement_settings x where x.id;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
  values (v_actor,'movement_settings.update','movement_settings','singleton',v_old,v_new,v_reason,p_request_id);
  return v_new;
end $$;

revoke all on function public.movement_settings_get(), public.movement_settings_update(integer,integer,integer,numeric,text,text)
  from public, anon, authenticated, service_role;
grant execute on function public.movement_settings_get(), public.movement_settings_update(integer,integer,integer,numeric,text,text) to authenticated;

-- SAN-217 (S1-16 follow-up of S1-8): cash ageing limit from the settings (was immutable 30 in 20270156). Stable: it reads a table.
-- Readers (movement_cash_custody_rows, the cash-in-custody RPCs) are plain functions; no index, generated column or
-- immutable function depends on it.
create or replace function public.movement_cash_overdue_days() returns integer
language sql stable security definer set search_path = '' as $$
  select cash_max_days_without_settlement from public.movement_settings
$$;
revoke all on function public.movement_cash_overdue_days() from public, anon, authenticated, service_role;

-- SAN-217: portal_installment_claimed (body of 20270156) netting the allocations of the claim's own movement. A claim in conflict
-- (or open) keeps reserving what it asked for, but a live allocation of the SAME movement on the SAME sale and installment
-- (proposed, or applied once its payment is confirmed) is already counted by movement_installment_open (proposals, payments), so the
-- claim only counts what exceeds it. Without this, a manual proposal plus a conflict claim on the same movement reserved twice.
-- If the proposal is released the claim counts in full again. Open claims have no movement and count in full. Matched claims
-- are still excluded: they reserve through their own proposal.
create or replace function public.portal_installment_claimed(p_installment_id uuid) returns numeric
language sql stable security definer set search_path = '' as $$
  select coalesce(sum(greatest((x->>'amount')::numeric - coalesce((select sum(a.amount) from public.movement_allocations a
      where a.movement_id = c.movement_id and a.installment_id = p_installment_id and a.sale_id = c.sale_id
        and a.status in ('proposed','applied')),0), 0)),0)
  from public.movement_claims c cross join lateral jsonb_array_elements(c.installments) x
  join public.sales s on s.id=c.sale_id
  where (x->>'installment_id')::uuid=p_installment_id and c.status in ('open','conflict')
    and s.status in ('active','pending')
$$;
revoke all on function public.portal_installment_claimed(uuid) from public,anon,authenticated,service_role;

-- SAN-217: movement_claim_submit (definition of 20270154, nothing else changed) takes the per-sale reservation lock and
-- validates the remaining capacity against other claims' reservations and live proposals (closes the S1-9 item of SAN-221).
create or replace function public.movement_claim_submit(p_sale_id uuid, p_items jsonb, p_operation_number text, p_claimed_amount numeric, p_claimed_paid_at timestamptz, p_request_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.current_profile_id(); v_collector uuid; s public.sales; item jsonb; v_id uuid; v_amount numeric; v_sum numeric := 0;
  v_op text := nullif(regexp_replace(upper(coalesce(p_operation_number,'')), '[^A-Z0-9]', '', 'g'), ''); c public.movement_claims;
  v_ids uuid[] := '{}'; v_items jsonb := '[]'::jsonb; v_cand uuid[] := '{}'; v_carved boolean := false; v_back numeric; v_status text; v_note text;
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
  -- SAN-217: the same per-sale reservation lock as portal_payment_submit_internal (20270156), taken before any row lock
  -- of this function, so direct callers and the portal path serialise on the same key (re-entrant when the portal
  -- already holds it). Nobody takes it while holding rows.
  perform pg_advisory_xact_lock(hashtextextended('portal_sale_reserve:' || p_sale_id::text, 0));
  -- Replay again under the lock: a concurrent call with the same request id that committed while this one waited must
  -- answer as a replay, not be refused by the capacity its own twin reserved.
  select * into c from public.movement_claims where claimed_by = v_actor and request_id = p_request_id;
  if found then return public.movement_claim_view(c.id) || jsonb_build_object('replay', true); end if;
  for item in select value from jsonb_array_elements(p_items) order by value->>'installment_id' loop
    begin
      if jsonb_typeof(item) <> 'object' or jsonb_typeof(item->'installment_id') <> 'string' or jsonb_typeof(item->'amount') <> 'number' then raise exception 'invalid item'; end if;
      v_id := (item->>'installment_id')::uuid; v_amount := (item->>'amount')::numeric;
      if v_amount <= 0 or v_amount >= 10000000000 or v_amount <> round(v_amount,2) or v_id = any(v_ids) then raise exception 'invalid item'; end if;
    exception when others then raise exception 'invalid item' using errcode = '22023'; end;
    perform 1 from public.installments ins join public.payment_plans pp on pp.id = ins.payment_plan_id
      where ins.id = v_id and pp.sale_id = p_sale_id and ins.status in ('pending','overdue');
    -- Only membership and status here; the amount against the remaining capacity (live payments included) is checked
    -- once, under the locks, below, with the portal message (23514), so portal_transfer_claim_submit needs no pre-check.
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
    -- All movements with the number are locked (as in 154). The candidate of the carve-out below is only a movement the
    -- matcher would use: same filter as movement_claim_match (claimed_amount is null or gross_amount = claimed_amount).
    select coalesce(array_agg(q.id order by q.id) filter (where p_claimed_amount is null or q.gross_amount = p_claimed_amount), '{}') into v_cand from (
      select id, gross_amount from public.received_movements where operation_number = v_op and direction = 'in' order by id for update) q;
    -- Carve-out only for a UNIQUE matching candidate whose live allocations are all on this sale (otherwise the matcher flags
    -- it for review or leaves the claim open and keeps nothing for it).
    -- It also needs a movement with no live claim at all (open, matched or conflict, from any collector): with one, the matcher
    -- does not end already_allocated (it leaves the claim open or in conflict) and the claim would stack on the proposal.
    if cardinality(v_cand) <> 1 or exists (select 1 from public.movement_allocations a where a.movement_id = v_cand[1]
         and a.status in ('proposed','applied') and a.sale_id is distinct from p_sale_id)
       or exists (select 1 from public.movement_claims lc where lc.movement_id = v_cand[1] and lc.status in ('open','matched','conflict')) then
      v_cand := '{}';
    end if;
  else
    -- Window claims: the candidates are unidentified movements, they hold no proposals; no carve-out.
    perform 1 from public.received_movements where method = 'transfer' and direction = 'in' and status = 'unidentified' and gross_amount = p_claimed_amount
      and paid_at between p_claimed_paid_at - public.movement_claim_window() and p_claimed_paid_at + public.movement_claim_window() order by id for update;
  end if;
  -- SAN-217 lock order, after the advisory locks and the candidate movements: campaign FOR SHARE -> bond FOR KEY SHARE ->
  -- sale FOR SHARE -> installments FOR UPDATE (id order), exactly as the cash path of portal_payment_submit_internal (156)
  -- and compatible with movement_confirm (movement -> campaign share -> bond -> sale -> installments). Taking the sale
  -- before the installments keeps the claim insert's FK KEY SHARE on the sale from closing a cycle with a confirm.
  perform 1 from public.campaigns where id = s.campaign_id for share;
  perform 1 from public.bonds where id = s.bond_id for key share;
  perform 1 from public.sales where id = p_sale_id and status in ('active','pending') for share;
  if not found then raise exception 'invalid sale' using errcode = '22023'; end if;
  -- Capacity with the same number as the portal path (open amount minus other open/in-review claims), except that the
  -- live proposals of the unique matching candidate of THIS claim (same operation number and amount as the matcher uses,
  -- proposals on this sale and this installment only) are not a reservation against it: the matcher keeps them
  -- (already_allocated) and never duplicates. Everything else still counts.
  for item in select value from jsonb_array_elements(v_items) order by value->>'installment_id' loop
    perform 1 from public.installments ins where ins.id = (item->>'installment_id')::uuid and ins.status in ('pending','overdue') for update of ins;
    if not found then raise exception 'invalid installment' using errcode = '22023'; end if;
    v_back := coalesce((select sum(a.amount) from public.movement_allocations a where a.movement_id = any(v_cand) and a.sale_id = p_sale_id
           and a.installment_id = (item->>'installment_id')::uuid and a.status = 'proposed' and a.payment_id is null),0);
    if (item->>'amount')::numeric > public.movement_installment_open((item->>'installment_id')::uuid) + v_back
       - public.portal_installment_claimed((item->>'installment_id')::uuid) then
      raise exception 'payment applications exceed installment amount' using errcode = '23514';
    end if;
    if v_back > 0 then v_carved := true; end if;
  end loop;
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
  -- Post-condition of the carve-out: the claim must end already_allocated on that movement (nothing added to its proposals).
  -- Anything else (open, conflict, a new proposal) would reserve on top of what was given back: refuse, the whole call rolls back.
  if v_carved then
    select status, match_note into v_status, v_note from public.movement_claims where id = c.id;
    if v_status is distinct from 'matched' or v_note is distinct from 'already_allocated' then
      raise exception 'payment applications exceed installment amount' using errcode = '23514';
    end if;
  end if;
  return public.movement_claim_view(c.id) || jsonb_build_object('replay', false);
end $$;

-- SAN-217: portal_transfer_claim_submit (body of 20270160) without its own capacity pre-check. movement_claim_submit now
-- validates the remaining capacity under the same per-sale lock, with the same SQLSTATE/message (23514 'payment applications
-- exceed installment amount') and without counting the proposals of the claimed movement against its own claim. Everything else
-- is unchanged.
create or replace function public.portal_transfer_claim_submit(p_sale_id uuid, p_amount numeric, p_applications jsonb,
  p_operation_number text, p_paid_at timestamptz, p_request_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.current_profile_id(); v_collector uuid; v_sale public.sales; c public.movement_claims;
  x jsonb; v_installment uuid; v_applied numeric; v_sum numeric := 0; v_items jsonb := '[]'::jsonb;
  v_op text := nullif(regexp_replace(upper(coalesce(p_operation_number,'')), '[^A-Z0-9]', '', 'g'), '');
begin
  if v_actor is null or not coalesce(public.has_permission('payment.create_own'), false)
     or not coalesce(public.has_permission('movement.claim_own'), false) then
    raise exception 'permission denied: payment.create_own and movement.claim_own are required' using errcode = '42501';
  end if;
  select id into v_collector from public.collectors where user_profile_id = v_actor and status = 'active';
  if v_collector is null then raise exception 'permission denied: no active collector for this user' using errcode = '42501'; end if;
  if nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id) > 1000 then
    raise exception 'invalid request id' using errcode = '22023';
  end if;
  -- Portal reservations of one sale are serialised (20270156); taken before any row lock.
  perform pg_advisory_xact_lock(hashtextextended('portal_sale_reserve:' || p_sale_id::text, 0));
  -- A replay answers with the claim already created: that claim reserves the balance checked below.
  select * into c from public.movement_claims where claimed_by = v_actor and request_id = p_request_id;
  if found then return public.movement_claim_view(c.id) || jsonb_build_object('replay', true); end if;
  if p_amount is null or p_amount <= 0 or p_amount = 'NaN'::numeric or p_amount <> round(p_amount, 2) or p_amount >= 10000000000 then
    raise exception 'invalid claim amount' using errcode = '22023';
  end if;
  -- Without an operation number the matcher needs the time of the transfer.
  if v_op is null and p_paid_at is null then
    raise exception 'operation number or time of the transfer is required' using errcode = '22023';
  end if;
  -- A number was typed but has no letter or digit («---»): refused, never taken as «no number».
  if (nullif(btrim(coalesce(p_operation_number,'')),'') is not null and v_op is null) or length(coalesce(v_op,'')) > 200 then
    raise exception 'invalid operation number' using errcode = '22023';
  end if;
  if p_paid_at is not null and p_paid_at > now() + interval '5 minutes' then
    raise exception 'transfer time cannot be in the future' using errcode = '22023';
  end if;
  -- Own sale only; a foreign or unknown sale answers exactly the same (not found).
  select * into v_sale from public.sales where id = p_sale_id and collector_id = v_collector;
  if not found then raise exception 'sale not found' using errcode = 'P0002'; end if;
  if v_sale.status <> 'active' then raise exception 'sale must be active' using errcode = '22023'; end if;
  if (select status from public.campaigns where id = v_sale.campaign_id) is distinct from 'active' then
    raise exception 'campaign must be active' using errcode = '22023';
  end if;
  if p_paid_at is not null
     and (p_paid_at at time zone 'America/Argentina/Buenos_Aires')::date < (v_sale.sold_at at time zone 'America/Argentina/Buenos_Aires')::date then
    raise exception 'payment date cannot be before the sale date' using errcode = '22023';
  end if;
  if jsonb_typeof(p_applications) is distinct from 'array' or jsonb_array_length(p_applications) = 0
     or jsonb_array_length(p_applications) > 100 then
    raise exception 'applications are required' using errcode = '22023';
  end if;
  if (select count(*) <> count(distinct value->>'installment_id') from jsonb_array_elements(p_applications)) then
    raise exception 'duplicate installment' using errcode = '22023';
  end if;
  for x in select value from jsonb_array_elements(p_applications) order by value->>'installment_id' loop
    begin
      v_installment := (x->>'installment_id')::uuid;
      v_applied := (x->>'amount_applied')::numeric;
    exception when others then
      raise exception 'invalid payment application' using errcode = '22023';
    end;
    if v_applied is null or v_applied <= 0 or v_applied <> round(v_applied, 2) then
      raise exception 'application amount must be positive' using errcode = '22023';
    end if;
    perform 1 from public.installments i join public.payment_plans pp on pp.id = i.payment_plan_id
      where i.id = v_installment and pp.sale_id = p_sale_id and pp.status = 'active' and i.status = 'pending';
    if not found then raise exception 'installment is not collectable' using errcode = '22023'; end if;
    v_items := v_items || jsonb_build_array(jsonb_build_object('installment_id', v_installment, 'amount', v_applied));
    v_sum := v_sum + v_applied;
  end loop;
  if v_sum <> p_amount then
    raise exception 'payment applications must equal the payment amount' using errcode = '22023';
  end if;
  -- The claim, its audit row, the capacity check (same formula as the portal cash path, with the candidate-movement carve-out,
  -- under the same per-sale lock) and the matcher: movement_claim_submit owns all four.
  return public.movement_claim_submit(p_sale_id, v_items, v_op, p_amount, p_paid_at, p_request_id);
end $$;
revoke all on function public.portal_transfer_claim_submit(uuid,numeric,jsonb,text,timestamptz,text) from public, anon, authenticated, service_role;
grant execute on function public.portal_transfer_claim_submit(uuid,numeric,jsonb,text,timestamptz,text) to authenticated;
