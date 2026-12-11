-- SAN-212 (S1-11): third-party payer accounts, suggestions and links
-- (docs/received-money-design.md 3.4, 6.2, 6.3).
-- Lock order: settlement -> movement(s) -> payments -> installments -> advisory -> ledger.
-- Payer rows: the payer upsert (ingest, movement_set_payer) takes FOR NO KEY UPDATE on the payer account
-- BEFORE the callers lock installments, so nothing that runs after an installment lock may take a stronger
-- lock on that row. movement_confirm locks installments and only then records the link: it never locks the
-- payer row explicitly (the link upsert takes a FOR KEY SHARE through the FK, compatible with NO KEY UPDATE).
-- payer_link / payer_unlink / payer_purge take FOR NO KEY UPDATE (FOR UPDATE would wait on the KEY SHARE of a
-- confirmation that waits on the link row: a deadlock); they lock no installment (purge locks the payer's
-- movements first, then the payer; its final UPDATE nulls key columns, but by then it holds no installment). Link rows are locked in buyer id order.

-- Mirror of isCuitCheckDigitWrong (src/lib/domain/parties.ts): only an 11 digit value can be wrong.
create function public.is_cuit_check_digit_wrong(p_value text) returns boolean
language sql immutable set search_path = '' as $$
  select case
    when v !~ '^[0-9]{11}$' then false
    else (
      select case when r = 1 then true
        else (case when r = 0 then 0 else 11 - r end) <> substr(v, 11, 1)::int end
      from (select (
        5 * substr(v,1,1)::int + 4 * substr(v,2,1)::int + 3 * substr(v,3,1)::int + 2 * substr(v,4,1)::int +
        7 * substr(v,5,1)::int + 6 * substr(v,6,1)::int + 5 * substr(v,7,1)::int + 4 * substr(v,8,1)::int +
        3 * substr(v,9,1)::int + 2 * substr(v,10,1)::int) % 11 as r) w)
  end
  from (select public.normalize_identification(p_value) as v) n
$$;
revoke all on function public.is_cuit_check_digit_wrong(text) from public, anon, authenticated, service_role;

create table public.payer_accounts (
  id uuid primary key default gen_random_uuid(),
  tax_id text check (tax_id ~ '^[0-9A-Z]+$'),
  dni_from_tax_id text generated always as (case when tax_id ~ '^(20|23|24|27)[0-9]{9}$' then substr(tax_id, 3, 8) end) stored,
  tax_id_check_ok boolean not null default true,
  cbu text check (cbu ~ '^[0-9]{22}$'),
  alias text check (alias = lower(btrim(alias)) and length(alias) between 1 and 100),
  holder_name text check (holder_name = btrim(holder_name) and length(holder_name) between 1 and 200),
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  status text not null default 'active' check (status in ('active','purged')),
  purged_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status = 'active' and purged_at is null and (tax_id is not null or cbu is not null or alias is not null))
      or (status = 'purged' and purged_at is not null and tax_id is null and cbu is null and alias is null and holder_name is null))
);
create unique index payer_accounts_tax_id_key on public.payer_accounts(tax_id) where tax_id is not null;
create unique index payer_accounts_cbu_key on public.payer_accounts(cbu) where cbu is not null;
create index payer_accounts_dni_idx on public.payer_accounts(dni_from_tax_id) where dni_from_tax_id is not null;

create table public.payer_account_buyers (
  payer_account_id uuid not null references public.payer_accounts on delete restrict,
  buyer_id uuid not null references public.buyers on delete restrict,
  linked_by uuid references public.profiles on delete restrict,
  linked_at timestamptz not null default now(),
  confirmed_count integer not null default 0 check (confirmed_count >= 0),
  last_confirmed_at timestamptz,
  status text not null default 'active' check (status in ('active','revoked')),
  revoked_by uuid references public.profiles on delete restrict,
  revoked_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (payer_account_id, buyer_id),
  check ((status = 'revoked' and revoked_at is not null) or (status = 'active' and revoked_by is null and revoked_at is null))
);
create index payer_account_buyers_buyer_idx on public.payer_account_buyers(buyer_id);

alter table public.received_movements add column payer_account_id uuid references public.payer_accounts on delete restrict;
create index received_movements_payer_account_idx on public.received_movements(payer_account_id) where payer_account_id is not null;

create function public.payer_accounts_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if old.status = 'purged' then raise exception 'a purged payer account is immutable' using errcode = '23001'; end if;
  return new;
end $$;
create function public.payer_account_buyers_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if (new.payer_account_id, new.buyer_id) is distinct from (old.payer_account_id, old.buyer_id) then
    raise exception 'payer link identity is immutable' using errcode = '23001';
  end if;
  return new;
end $$;
create trigger payer_accounts_guard before update on public.payer_accounts for each row execute function public.payer_accounts_guard();
create trigger payer_account_buyers_guard before update on public.payer_account_buyers for each row execute function public.payer_account_buyers_guard();
do $$ declare t text; begin
  foreach t in array array['payer_accounts','payer_account_buyers'] loop
    execute format('create trigger zy_guard_created_at before update on public.%I for each row execute function public.guard_created_at()',t);
    execute format('create trigger zz_set_updated_at before insert or update on public.%I for each row execute function public.set_updated_at()',t);
    execute format('create trigger forbid_delete before delete on public.%I for each row execute function public.received_money_forbid_delete()',t);
    execute format('create trigger forbid_truncate before truncate on public.%I for each statement execute function public.received_money_forbid_delete()',t);
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke all on public.%I from public, anon, authenticated, service_role',t);
    execute format('grant select on public.%I to authenticated',t);
    execute format('create policy read_permission on public.%I for select to authenticated using ((select public.has_permission(%L)))',t,'payer.view');
  end loop;
end $$;
revoke all on function public.payer_accounts_guard(), public.payer_account_buyers_guard() from public, anon, authenticated, service_role;

-- Internal: find or create the account of an identifier set. Lenient: unusable values are ignored,
-- no identifier at all returns null. Leaf lock: the caller must not lock anything after this.
create function public.payer_account_upsert(p_tax_id text, p_cbu text, p_alias text, p_holder_name text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_tax text := public.normalize_identification(p_tax_id);
  v_cbu text := nullif(regexp_replace(coalesce(p_cbu,''),'[^0-9]','','g'),'');
  v_alias text := nullif(left(lower(btrim(coalesce(p_alias,''))),100),'');
  v_name text := nullif(btrim(left(btrim(coalesce(p_holder_name,'')),200)),'');
  v_id uuid;
begin
  if v_cbu is not null and v_cbu !~ '^[0-9]{22}$' then v_cbu := null; end if;
  if v_alias is not null then v_alias := nullif(btrim(v_alias),''); end if;
  if v_tax is null and v_cbu is null and v_alias is null then return null; end if;
  if v_tax is not null then select id into v_id from public.payer_accounts where tax_id = v_tax for no key update; end if;
  if v_id is null and v_cbu is not null then select id into v_id from public.payer_accounts where cbu = v_cbu for no key update; end if;
  if v_id is null then
    insert into public.payer_accounts(tax_id,tax_id_check_ok,cbu,alias,holder_name)
    values (v_tax, case when v_tax is null then true else not public.is_cuit_check_digit_wrong(v_tax) end, v_cbu, v_alias, v_name)
    on conflict do nothing returning id into v_id;
    if v_id is null then
      select id into v_id from public.payer_accounts where (v_tax is not null and tax_id = v_tax) or (v_cbu is not null and cbu = v_cbu) order by id limit 1 for no key update;
    end if;
  end if;
  if v_id is null then return null; end if;
  update public.payer_accounts set last_seen_at = now(),
    tax_id = coalesce(tax_id, case when v_tax is not null and not exists (select 1 from public.payer_accounts o where o.tax_id = v_tax) then v_tax end),
    cbu = coalesce(cbu, case when v_cbu is not null and not exists (select 1 from public.payer_accounts o where o.cbu = v_cbu) then v_cbu end),
    alias = coalesce(alias, v_alias), holder_name = coalesce(holder_name, v_name)
    where id = v_id;
  update public.payer_accounts set tax_id_check_ok = case when tax_id is null then true else not public.is_cuit_check_digit_wrong(tax_id) end
    where id = v_id and tax_id is not null and tax_id_check_ok is distinct from not public.is_cuit_check_digit_wrong(tax_id);
  return v_id;
end $$;
revoke all on function public.payer_account_upsert(text,text,text,text) from public, anon, authenticated, service_role;

-- Internal: ranked candidate buyers of a movement's payer account (6.2 rules 2, 3 and 4).
-- tax_id / document_number are not unique, so there can be several buyers: always a ranked list.
-- Excludes buyers with no live sale in an active campaign (the movement's campaign when known).
create function public.movement_payer_candidates_internal(p_movement_id uuid)
returns table(candidate_rank integer, buyer_id uuid, score integer, signals text[], linked_confirmed_count integer, tax_id_check_ok boolean)
language sql stable security definer set search_path = '' as $$
  with m as (select * from public.received_movements where id = p_movement_id),
  p as (select pa.* from public.payer_accounts pa join m on pa.id = m.payer_account_id where pa.status = 'active'),
  sig as (
    select b.id as buyer_id, 'tax_id'::text as signal, 100 as pts, 0 as cnt
      from public.buyers b, p where p.tax_id is not null and b.tax_id = p.tax_id
    union all
    -- Personal CUIL prefixes only (dni_from_tax_id), leading zeros stripped on both sides (7 digit DNIs).
    select b.id, 'document_number', 40, 0
      from public.buyers b, p where p.dni_from_tax_id is not null
        and (b.document_number = any(array[nullif(ltrim(p.dni_from_tax_id,'0'),''), p.dni_from_tax_id])
          or b.tax_id = any(array[nullif(ltrim(p.dni_from_tax_id,'0'),''), p.dni_from_tax_id]))
    union all
    select l.buyer_id, 'known_link', 60 + least(l.confirmed_count, 20), l.confirmed_count
      from public.payer_account_buyers l, p where l.payer_account_id = p.id and l.status = 'active'
  ),
  agg as (
    select s.buyer_id,
      sum(s.pts)::integer - case when not (select check_ok from (select p.tax_id_check_ok as check_ok from p) x) and bool_or(s.signal in ('tax_id','document_number')) then 10 else 0 end as score,
      array_agg(s.signal order by s.pts desc) as signals, max(s.cnt)::integer as cnt
    from sig s
    where not (s.signal = 'document_number' and exists (select 1 from sig t where t.buyer_id = s.buyer_id and t.signal = 'tax_id'))
      and exists (select 1 from public.sales sl join public.campaigns c on c.id = sl.campaign_id, m
        where sl.buyer_id = s.buyer_id and sl.status in ('active','pending') and c.status = 'active'
          and (m.campaign_id is null or sl.campaign_id = m.campaign_id))
    group by s.buyer_id
  )
  select (row_number() over (order by a.score desc, a.cnt desc, a.buyer_id))::integer, a.buyer_id, a.score, a.signals, a.cnt,
    (select p.tax_id_check_ok from p)
  from agg a order by 1
$$;
revoke all on function public.movement_payer_candidates_internal(uuid) from public, anon, authenticated, service_role;

-- Rule 5: amount -> bond and installments for the top candidate buyers. Writes `suggested` rows only
-- (never proposed, never confirmed, never collector_id). Idempotent.
create function public.movement_suggest_payer(p_movement_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare m public.received_movements; c record; v_sale record; v_ids uuid[]; v_id uuid; v_plan uuid; v_buyers uuid[];
begin
  select * into m from public.received_movements where id = p_movement_id for update;
  if not found or m.needs_review or m.payer_account_id is null or m.status <> 'unidentified' then return; end if;
  if exists (select 1 from public.movement_allocations where movement_id = m.id and method = 'payer_account_suggestion' and status = 'suggested') then return; end if;
  select array_agg(x.buyer_id) into v_buyers from public.movement_payer_candidates_internal(m.id) x where x.candidate_rank <= 5;
  if v_buyers is null then return; end if;
  perform 1 from public.installments i join public.payment_plans pp on pp.id = i.payment_plan_id
    join public.sales s on s.id = pp.sale_id join public.campaigns ca on ca.id = s.campaign_id
    where s.buyer_id = any(v_buyers) and ca.status = 'active' and s.status in ('active','pending') and i.status <> 'annulled'
      and (m.campaign_id is null or s.campaign_id = m.campaign_id)
    order by i.id for update of i;
  for c in select * from public.movement_payer_candidates_internal(m.id) where candidate_rank <= 5 order by candidate_rank loop
    for v_sale in select s.id from public.sales s join public.campaigns ca on ca.id = s.campaign_id
      where s.buyer_id = c.buyer_id and ca.status = 'active' and s.status in ('active','pending')
        and (m.campaign_id is null or s.campaign_id = m.campaign_id) order by s.id loop
      select ids into v_ids from (
        select array_agg(id) over (order by due_date, installment_number, id) ids,
          sum(balance) over (order by due_date, installment_number, id) running
        from (select i.id, i.due_date, i.installment_number, public.movement_installment_open(i.id) balance
          from public.installments i join public.payment_plans pp on pp.id = i.payment_plan_id
          where pp.sale_id = v_sale.id and i.status <> 'annulled') q where balance > 0
      ) prefixes where running = m.gross_amount;
      if v_ids is null then continue; end if;
      foreach v_id in array v_ids loop
        select payment_plan_id into v_plan from public.installments where id = v_id;
        insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,reason)
        values (m.id,'installment',v_sale.id,v_id,v_plan,public.movement_installment_open(v_id),'suggested','payer_account_suggestion',
          'Candidate ' || c.candidate_rank || ': ' || array_to_string(array_replace(c.signals,'known_link','vinculada'),'+'));
      end loop;
    end loop;
  end loop;
end $$;
revoke all on function public.movement_suggest_payer(uuid) from public, anon, authenticated, service_role;

-- Latest definition: 20270149. Same concept rule; falls through to the payer suggestions when the
-- concept did not produce a proposal. Suggestion only: nothing here confirms anything.
create or replace function public.movement_identify_deterministic(p_movement_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare m public.received_movements; v_sale uuid; v_collector uuid; v_count int; v_ids uuid[]; v_id uuid; v_plan uuid; v_balance numeric; v_done boolean := false;
begin
  select * into m from public.received_movements where id=p_movement_id for update;
  if not found or m.needs_review then return; end if;
  -- Lock the UNION of every installment this function may read (concept candidates and the top payer
  -- candidates) once, in id order, before measuring any balance. Two ingests then never lock overlapping
  -- sets in different orders, whether or not the concept rule matches.
  perform 1 from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
    join public.sales s on s.id=pp.sale_id join public.campaigns c on c.id=s.campaign_id
    where c.status='active' and s.status in ('active','pending') and i.status <> 'annulled'
      and ((m.concept is not null and exists (select 1 from public.bond_numbers bn where bn.bond_id=s.bond_id and bn.released_at is null
          and exists (select 1 from regexp_matches(m.concept,'[0-9]+','g') r
            where coalesce(nullif(ltrim(r[1],'0'),''),'0')=bn.number_value::text)))
        or s.buyer_id = any(coalesce((select array_agg(x.buyer_id) from public.movement_payer_candidates_internal(m.id) x where x.candidate_rank <= 5),'{}'::uuid[])))
    order by i.id for update of i;
  if m.concept is not null then
    select count(*), (array_agg(id order by id))[1] into v_count,v_sale from (
      select distinct s.id from public.sales s join public.campaigns c on c.id=s.campaign_id
      join public.payment_plans pp on pp.sale_id=s.id join public.installments i on i.payment_plan_id=pp.id
      where c.status='active' and s.status in ('active','pending') and i.status <> 'annulled'
        and public.movement_installment_open(i.id)>0
        and exists (select 1 from public.bond_numbers bn where bn.bond_id=s.bond_id and bn.released_at is null
          and exists (select 1 from regexp_matches(m.concept,'[0-9]+','g') r
            where coalesce(nullif(ltrim(r[1],'0'),''),'0')=bn.number_value::text))
    ) candidates;
    if v_count = 1 then
      -- Positive open balances make prefix sums strictly increasing: at most one prefix matches.
      select ids into v_ids from (
        select array_agg(id) over (order by due_date, installment_number,id) ids,
          sum(balance) over (order by due_date,installment_number,id) running
        from (select i.id,i.due_date,i.installment_number,public.movement_installment_open(i.id) balance
          from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
          where pp.sale_id=v_sale and i.status <> 'annulled') q where balance>0
      ) prefixes where running=m.gross_amount;
      if v_ids is not null then
        foreach v_id in array v_ids loop
          select payment_plan_id into v_plan from public.installments where id=v_id;
          v_balance := public.movement_installment_open(v_id);
          insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
            values(m.id,'installment',v_sale,v_id,v_plan,v_balance,'proposed','rule_concept_bond');
        end loop;
        select collector_id into v_collector from public.sales where id=v_sale;
        update public.received_movements set collector_id=coalesce(collector_id,v_collector) where id=m.id;
        v_done := true;
      end if;
    end if;
  end if;
  if not v_done then perform public.movement_suggest_payer(m.id); end if;
end $$;
revoke all on function public.movement_identify_deterministic(uuid) from public, anon, authenticated, service_role;

-- Attach, change or clear the payer of an unconfirmed movement; re-runs the payer suggestions.
-- The identifiers are never audited (third-party data): only ids and which fields were given.
create function public.movement_set_payer(p_movement_id uuid, p_tax_id text, p_cbu text, p_alias text, p_holder_name text, p_request_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.current_profile_id(); m public.received_movements; v_old uuid; v_payer uuid; v_result jsonb; v_released int; v_n int;
begin
  if not coalesce(public.has_permission('movement.identify'),false) then
    raise exception 'permission denied: movement.identify is required' using errcode='42501';
  end if;
  if nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id)>1000 then
    raise exception 'invalid request id' using errcode='22023';
  end if;
  select * into m from public.received_movements where id=p_movement_id for update;
  if not found then raise exception 'movement not found' using errcode='P0002'; end if;
  select new_value into v_result from public.audit_log where action='movement.set_payer'
    and entity_type='received_movement' and entity_id=p_movement_id::text and request_id=p_request_id
    order by created_at,id limit 1;
  if found then return v_result; end if;
  if m.status not in ('unidentified','identified') then
    raise exception 'movement payer cannot be changed' using errcode='22023';
  end if;
  v_old := m.payer_account_id;
  v_payer := public.payer_account_upsert(p_tax_id,p_cbu,p_alias,p_holder_name);
  if v_payer is null and (nullif(btrim(p_tax_id),'') is not null or nullif(btrim(p_cbu),'') is not null or nullif(btrim(p_alias),'') is not null) then
    raise exception 'invalid payer identifiers' using errcode='22023';
  end if;
  update public.movement_allocations set status='released', released_by=v_actor, released_at=now(), release_reason='Payer changed'
    where movement_id=m.id and method='payer_account_suggestion' and status='suggested';
  get diagnostics v_released = row_count;
  update public.received_movements set payer_account_id=v_payer where id=m.id;
  -- Late payer data re-evaluates a pending weak claim proposal (S1-9, 5.2 step 3): a payer linked to a buyer
  -- of another collector releases it and asks for a person.
  perform public.movement_claim_reevaluate_weak(m.id);
  perform public.movement_suggest_payer(m.id);
  select count(*) into v_n from public.movement_allocations where movement_id=m.id and method='payer_account_suggestion' and status='suggested';
  v_result := jsonb_build_object('movement_id',m.id,'has_payer',v_payer is not null,'suggestions',v_n);
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
  values(v_actor,'movement.set_payer','received_movement',m.id::text,jsonb_build_object('payer_account_id',v_old),
    v_result || jsonb_build_object('payer_account_id',v_payer,'released_suggestions',v_released),p_request_id);
  return v_result;
end $$;

-- The ranked list shown to administración. Without payer.view it shows the reasons, not the identifier
-- or the check digit result (6.3).
create function public.movement_payer_candidates(p_movement_id uuid)
returns table(candidate_rank integer, buyer_id uuid, score integer, signals text[], linked_confirmed_count integer, tax_id_check_ok boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(public.has_permission('movement.identify'),false) then
    raise exception 'permission denied: movement.identify is required' using errcode='42501';
  end if;
  -- Without payer.view: no link count, no score (it encodes the link), the link signal is generic.
  if coalesce(public.has_permission('payer.view'),false) then
    return query select x.candidate_rank, x.buyer_id, x.score, x.signals, x.linked_confirmed_count, x.tax_id_check_ok
      from public.movement_payer_candidates_internal(p_movement_id) x order by x.candidate_rank;
  else
    return query select x.candidate_rank, x.buyer_id, null::integer, array_replace(x.signals,'known_link','vinculada'), null::integer, null::boolean
      from public.movement_payer_candidates_internal(p_movement_id) x order by x.candidate_rank;
  end if;
end $$;

create function public.payer_link(p_payer_account_id uuid, p_buyer_id uuid, p_request_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := public.current_profile_id(); v_old public.payer_account_buyers; v_new public.payer_account_buyers; p public.payer_accounts;
begin
  if not coalesce(public.has_permission('payer.manage'),false) then
    raise exception 'permission denied: payer.manage is required' using errcode='42501';
  end if;
  if nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id)>1000 then
    raise exception 'invalid request id' using errcode='22023';
  end if;
  if not exists (select 1 from public.buyers where id=p_buyer_id) then raise exception 'buyer not found' using errcode='P0002'; end if;
  -- NO KEY UPDATE: link/unlink/purge do not change the key, and a stronger lock would deadlock with the
  -- KEY SHARE that payer_learn_links (inside movement_confirm) takes through the link FK.
  select * into p from public.payer_accounts where id=p_payer_account_id for no key update;
  if not found then raise exception 'payer account not found' using errcode='P0002'; end if;
  -- A replay of a request that already ran returns before the state is validated.
  if exists (select 1 from public.audit_log where action='payer.link' and entity_type='payer_account' and entity_id=p_payer_account_id::text
      and request_id=p_request_id and actor_user_id is not distinct from v_actor and new_value->>'buyer_id'=p_buyer_id::text) then return; end if;
  if p.status <> 'active' then raise exception 'payer account is purged' using errcode='22023'; end if;
  select * into v_old from public.payer_account_buyers where payer_account_id=p_payer_account_id and buyer_id=p_buyer_id for update;
  if found then
    if v_old.status = 'active' then raise exception 'link already active' using errcode='22023'; end if;
    update public.payer_account_buyers set status='active', revoked_by=null, revoked_at=null, linked_by=v_actor, linked_at=now()
      where payer_account_id=p_payer_account_id and buyer_id=p_buyer_id returning * into v_new;
  else
    insert into public.payer_account_buyers(payer_account_id,buyer_id,linked_by) values(p_payer_account_id,p_buyer_id,v_actor) returning * into v_new;
  end if;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
  values(v_actor,'payer.link','payer_account',p_payer_account_id::text,to_jsonb(v_old),to_jsonb(v_new),p_request_id);
end $$;

create function public.payer_unlink(p_payer_account_id uuid, p_buyer_id uuid, p_reason text, p_request_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := public.current_profile_id(); v_old public.payer_account_buyers; v_new public.payer_account_buyers; v_reason text := nullif(btrim(p_reason),'');
begin
  if not coalesce(public.has_permission('payer.manage'),false) then
    raise exception 'permission denied: payer.manage is required' using errcode='42501';
  end if;
  if v_reason is null or length(v_reason)>1000 or nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id)>1000 then
    raise exception 'invalid reason or request id' using errcode='22023';
  end if;
  perform 1 from public.payer_accounts where id=p_payer_account_id for no key update;
  if exists (select 1 from public.audit_log where action='payer.unlink' and entity_type='payer_account' and entity_id=p_payer_account_id::text
      and request_id=p_request_id and actor_user_id is not distinct from v_actor and new_value->>'buyer_id'=p_buyer_id::text) then return; end if;
  select * into v_old from public.payer_account_buyers where payer_account_id=p_payer_account_id and buyer_id=p_buyer_id for update;
  if not found or v_old.status <> 'active' then raise exception 'active link not found' using errcode='P0002'; end if;
  update public.payer_account_buyers set status='revoked', revoked_by=v_actor, revoked_at=now()
    where payer_account_id=p_payer_account_id and buyer_id=p_buyer_id returning * into v_new;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
  values(v_actor,'payer.unlink','payer_account',p_payer_account_id::text,to_jsonb(v_old),to_jsonb(v_new),v_reason,p_request_id);
end $$;

-- Purge (6.3): identifiers and name become null, status 'purged', links revoked. Movements keep only the FK.
create function public.payer_purge(p_payer_account_id uuid, p_reason text, p_request_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := public.current_profile_id(); p public.payer_accounts; v_reason text := nullif(btrim(p_reason),''); v_links int;
begin
  if not coalesce(public.has_permission('payer.manage'),false) then
    raise exception 'permission denied: payer.manage is required' using errcode='42501';
  end if;
  if v_reason is null or length(v_reason)>1000 or nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id)>1000 then
    raise exception 'invalid reason or request id' using errcode='22023';
  end if;
  -- movement(s) first, then the payer (lock order)
  perform 1 from public.received_movements where payer_account_id=p_payer_account_id order by id for update;
  select * into p from public.payer_accounts where id=p_payer_account_id for no key update;
  if not found then raise exception 'payer account not found' using errcode='P0002'; end if;
  if exists (select 1 from public.audit_log where action='payer.purge' and entity_type='payer_account' and entity_id=p_payer_account_id::text
      and request_id=p_request_id and actor_user_id is not distinct from v_actor) then return; end if;
  if p.status = 'purged' then raise exception 'payer account already purged' using errcode='22023'; end if;
  update public.movement_allocations set status='released', released_by=v_actor, released_at=now(), release_reason='Payer purged'
    where method='payer_account_suggestion' and status='suggested'
      and movement_id in (select id from public.received_movements where payer_account_id=p.id);
  -- any remaining raw copy of the payer data in the ingestion payloads
  update public.ingestion_events set payload = payload - 'payer' - 'payer_cuil' - 'payer_cuit' - 'payer_tax_id'
    where movement_id in (select id from public.received_movements where payer_account_id=p.id) and payload is not null
      and (payload ?| array['payer','payer_cuil','payer_cuit','payer_tax_id']);
  update public.payer_account_buyers set status='revoked', revoked_by=v_actor, revoked_at=now()
    where payer_account_id=p.id and status='active';
  get diagnostics v_links = row_count;
  update public.payer_accounts set tax_id=null, tax_id_check_ok=true, cbu=null, alias=null, holder_name=null, status='purged', purged_at=now() where id=p.id;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
  values(v_actor,'payer.purge','payer_account',p.id::text,jsonb_build_object('status','active'),jsonb_build_object('status','purged','revoked_links',v_links),v_reason,p_request_id);
end $$;

-- Called by movement_confirm after the payments exist: records or reinforces payer <-> buyer links
-- for the buyers of the payments created by THIS confirmation only (a movement confirmed in tranches
-- does not count earlier tranches again). A revoked link is left revoked (never suggested again).
create function public.payer_learn_links(p_movement_id uuid, p_actor uuid, p_payment_ids uuid[]) returns void
language plpgsql security definer set search_path = '' as $$
declare v_payer uuid; r record;
begin
  select pa.id into v_payer from public.received_movements m join public.payer_accounts pa on pa.id=m.payer_account_id
    where m.id=p_movement_id and pa.status='active';
  if v_payer is null then return; end if;
  for r in select distinct buyer_id from public.payments where id = any(p_payment_ids) and received_movement_id=p_movement_id and status='confirmed' and buyer_id is not null order by buyer_id loop
    insert into public.payer_account_buyers(payer_account_id,buyer_id,linked_by,confirmed_count,last_confirmed_at)
    values(v_payer,r.buyer_id,p_actor,1,now())
    on conflict (payer_account_id,buyer_id) do update set confirmed_count=public.payer_account_buyers.confirmed_count+1, last_confirmed_at=now()
      where public.payer_account_buyers.status='active';
  end loop;
end $$;
revoke all on function public.payer_learn_links(uuid,uuid,uuid[]) from public, anon, authenticated, service_role;

revoke all on function public.movement_set_payer(uuid,text,text,text,text,text), public.movement_payer_candidates(uuid),
  public.payer_link(uuid,uuid,text), public.payer_unlink(uuid,uuid,text,text), public.payer_purge(uuid,text,text)
  from public, anon, authenticated, service_role;
grant execute on function public.movement_set_payer(uuid,text,text,text,text,text), public.movement_payer_candidates(uuid),
  public.payer_link(uuid,uuid,text), public.payer_unlink(uuid,uuid,text,text), public.payer_purge(uuid,text,text) to authenticated;

-- Latest definition: 20270154 (claim matcher, source discrepancy, weak re-evaluation) + payer data of the source.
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
  v_created boolean := false; v_payer uuid; v_conflict boolean; v_levels text[] := array['unverified','declared','authenticated','provider_confirmed','statement_confirmed'];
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
  -- Optional third-party payer data of the source (6.3), for creations AND corroborations: kept only in
  -- payer_accounts; the raw copy is redacted from the stored payload (the hash was computed from the
  -- original payload, so replays stay idempotent). A movement that already has an account (purged or not) is
  -- never given another one: a purged account is not recreated and none of its data is stored again.
  if p_payload is not null and (jsonb_typeof(p_payload->'payer') = 'object' or p_payload ?| array['payer_cuil','payer_cuit','payer_tax_id']) then
    if m.payer_account_id is null then -- a movement that already has an account (even a purged one) never gets another
      v_payer := public.payer_account_upsert(
        coalesce(p_payload->'payer'->>'tax_id', p_payload->>'payer_cuil', p_payload->>'payer_cuit', p_payload->>'payer_tax_id'),
        p_payload->'payer'->>'cbu', p_payload->'payer'->>'alias', p_payload->'payer'->>'holder_name');
      if v_payer is not null then
        update public.received_movements set payer_account_id = v_payer where id = m.id returning * into m;
      end if;
    end if;
    update public.ingestion_events set payload = payload - 'payer' - 'payer_cuil' - 'payer_cuit' - 'payer_tax_id' where id = e.id;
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
revoke all on function public.movement_ingest(text,text,numeric,text,timestamptz,text,text,text,text,numeric,text,jsonb,jsonb,text,text,uuid,uuid,text) from public, anon, authenticated, service_role;
grant execute on function public.movement_ingest(text,text,numeric,text,timestamptz,text,text,text,text,numeric,text,jsonb,jsonb,text,text,uuid,uuid,text) to service_role;

-- Latest definition: 20270151 (+ learning the payer <-> buyer link on confirm; the lock order is unchanged,
-- payer tables are leaf tables locked last).
create or replace function public.movement_confirm(p_movement_id uuid, p_request_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  m public.received_movements; s public.sales; r record; v_actor uuid := public.current_profile_id();
  v_payment uuid; v_ids jsonb := '[]'::jsonb; v_result jsonb; v_flag text;
  v_date date; v_counts date; v_amount numeric;
begin
  if not coalesce(public.has_permission('movement.confirm'),false) then
    raise exception 'permission denied: movement.confirm is required' using errcode='42501';
  end if;
  if nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id)>1000 then
    raise exception 'invalid request id' using errcode='22023';
  end if;
  select * into m from public.received_movements where id=p_movement_id for update;
  if not found then raise exception 'movement not found' using errcode='P0002'; end if;
  select new_value into v_result from public.audit_log where action='movement.confirm'
    and entity_type='received_movement' and entity_id=p_movement_id::text and request_id=p_request_id
    order by created_at,id limit 1;
  if found then return v_result; end if;
  if m.needs_review or m.status not in ('identified','partially_applied') or not exists (
    select 1 from public.movement_allocations where movement_id=m.id and kind='installment' and status='proposed'
  ) then raise exception 'movement cannot be confirmed' using errcode='22023'; end if;
  -- Same order as sale_review_internal (campaign share -> bond -> sale), so confirming a pending
  -- sale never deadlocks against sale_confirm/reject_collector_submission.
  perform 1 from public.campaigns where id in (select sl.campaign_id from public.sales sl where sl.id in (
    select sale_id from public.movement_allocations where movement_id=m.id and kind='installment' and status='proposed'))
    order by id for share;
  perform 1 from public.bonds where id in (select sl.bond_id from public.sales sl where sl.id in (
    select sale_id from public.movement_allocations where movement_id=m.id and kind='installment' and status='proposed'))
    order by id for update;
  perform 1 from public.sales where id in (select sale_id from public.movement_allocations
    where movement_id=m.id and kind='installment' and status='proposed') order by id for update;
  perform 1 from public.installments where id in (select installment_id from public.movement_allocations
    where movement_id=m.id and kind='installment' and status='proposed') order by id for update;
  for r in select installment_id, sum(amount) amount from public.movement_allocations
    where movement_id=m.id and kind='installment' and status='proposed' group by installment_id order by installment_id loop
    if public.movement_installment_open(r.installment_id) < 0 then
      raise exception 'installment balance is insufficient' using errcode='22023';
    end if;
  end loop;
  if exists (select 1 from public.payments p join public.movement_allocations a on a.sale_id=p.sale_id
    where p.received_movement_id=m.id and p.status not in ('annulled','adjusted')
      and a.movement_id=m.id and a.kind='installment' and a.status='proposed') then
    raise exception 'movement already has a live payment for this sale' using errcode='22023';
  end if;
  v_date := (m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date;
  v_counts := case when m.method='cash' then greatest(v_date,(m.registered_at at time zone 'America/Argentina/Buenos_Aires')::date) else v_date end;
  v_flag := current_setting('app.movement_confirm',true);
  perform set_config('app.movement_confirm','on',true);
  for s in select * from public.sales where id in (select sale_id from public.movement_allocations
    where movement_id=m.id and kind='installment' and status='proposed') order by id loop
    if s.status='pending' then
      if not coalesce(public.has_permission('sale.create'),false) then
        raise exception 'permission denied: sale.create is required' using errcode='42501';
      end if;
      perform public.sale_review_internal(s.id,false,null,p_request_id);
    elsif s.status <> 'active' then
      raise exception 'sale must be active' using errcode='22023';
    end if;
    select sum(amount) into v_amount from public.movement_allocations where movement_id=m.id and sale_id=s.id and kind='installment' and status='proposed';
    insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by,received_movement_id,paid_at,confirmed_at,confirmed_by,counts_from_date)
    values(s.campaign_id,s.id,s.collector_id,s.buyer_id,null,v_amount,m.method,v_date,'confirmed',v_actor,m.id,m.paid_at,now(),v_actor,v_counts) returning id into v_payment;
    for r in select installment_id,sum(amount) amount from public.movement_allocations where movement_id=m.id and sale_id=s.id and kind='installment' and status='proposed' group by installment_id order by installment_id loop
      insert into public.payment_installments(payment_id,installment_id,amount_applied) values(v_payment,r.installment_id,r.amount);
    end loop;
    update public.movement_allocations set status='applied',payment_id=v_payment where movement_id=m.id and sale_id=s.id and kind='installment' and status='proposed';
    insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,request_id)
    values(v_actor,'payment.create','payment',v_payment::text,jsonb_build_object('movement_id',m.id,'sale_id',s.id,'campaign_id',s.campaign_id,'amount',v_amount,'payment_date',v_date,'counts_from_date',v_counts),p_request_id);
    v_ids := v_ids || jsonb_build_array(v_payment);
  end loop;
  perform set_config('app.movement_confirm',coalesce(v_flag,''),true);
  for r in select distinct installment_id from public.movement_allocations where movement_id=m.id and status='applied' and payment_id in (select value::text::uuid from jsonb_array_elements_text(v_ids)) order by installment_id loop
    perform public.installment_recompute_status(r.installment_id);
  end loop;
  update public.bonds b set financial_status_snapshot=public.bond_financial_status_from_installments(b.id)
    where b.id in (select bond_id from public.sales where id in (select sale_id from public.movement_allocations where movement_id=m.id and payment_id in (select value::text::uuid from jsonb_array_elements_text(v_ids))));
  perform public.payer_learn_links(m.id,v_actor,coalesce((select array_agg(value::uuid) from jsonb_array_elements_text(v_ids)),'{}'::uuid[]));
  v_result := jsonb_build_object('movement_id',m.id,'status',public.movement_recompute_status(m.id),'payment_ids',v_ids);
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
    values(v_actor,'movement.confirm','received_movement',m.id::text,to_jsonb(m),v_result,p_request_id);
  return v_result;
end $$;
revoke all on function public.movement_confirm(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.movement_confirm(uuid,text) to authenticated;

-- S1-9 helper (20270154), extended with the second trigger of 5.2: the payer account is already linked in
-- payer_account_buyers to a buyer of ANOTHER collector. The payer CUIL now comes from payer_accounts
-- (the movement's account), falling back to the ingestion payload of S1-9 only while the movement has no
-- payer account (never for a purged one). Same DNI rule as the candidates: personal prefixes 20/23/24/27,
-- leading zeros stripped. Callers only test for rows.
create or replace function public.movement_claim_conflict_signals(p_movement_id uuid, p_collector_id uuid)
returns table(signal text, buyer_id uuid, matched_by text)
language plpgsql stable security definer set search_path = '' as $$
declare v_cuil text; v_dni text; v_payer uuid; v_status text; v_has_account boolean;
begin
  select pa.id, pa.tax_id, pa.status, true into v_payer, v_cuil, v_status, v_has_account from public.received_movements m
    join public.payer_accounts pa on pa.id = m.payer_account_id where m.id = p_movement_id;
  if v_status = 'purged' then return; end if;
  if v_cuil is null and v_payer is null then
    select public.normalize_identification(coalesce(e.payload->>'payer_cuil', e.payload->>'payer_cuit', e.payload->>'payer_tax_id'))
      into v_cuil
      from public.ingestion_events e
      where e.movement_id = p_movement_id
        and coalesce(e.payload->>'payer_cuil', e.payload->>'payer_cuit', e.payload->>'payer_tax_id') is not null
      order by e.received_at, e.id limit 1;
  end if;
  if v_cuil is not null and v_cuil ~ '^[0-9]+$' then
    -- Same rule as S1-9 (20270154): personal prefixes, zero-stripped DNI, buyers stored normalised.
    v_dni := case when v_cuil ~ '^(20|23|24|27)[0-9]{9}$' then nullif(ltrim(substr(v_cuil, 3, 8),'0'),'') end;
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
  end if;
  if v_payer is not null then
    return query
      select 'payer_account_linked_other_collector'::text, l.buyer_id, 'payer_account_buyers'::text
      from public.payer_account_buyers l
      where l.payer_account_id = v_payer and l.status = 'active'
        and exists (select 1 from public.sales s where s.buyer_id = l.buyer_id and s.status in ('active','pending')
                    and s.collector_id <> p_collector_id)
        and not exists (select 1 from public.sales s where s.buyer_id = l.buyer_id and s.status in ('active','pending')
                    and s.collector_id = p_collector_id)
      order by l.buyer_id;
  end if;
end $$;
revoke all on function public.movement_claim_conflict_signals(uuid, uuid) from public, anon, authenticated, service_role;
