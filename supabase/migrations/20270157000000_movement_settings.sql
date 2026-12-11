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
