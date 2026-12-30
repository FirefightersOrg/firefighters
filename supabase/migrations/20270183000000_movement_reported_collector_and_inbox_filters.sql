-- SAN-254: the collector who reported a movement, and search and filters in the inbox.
--
-- 1) received_movements.reported_by_collector_id: the collector who told administración about the money (they usually
--    hear of a transfer first). Informational only: identification never reads it. collector_id stays what it was
--    (set at identification from the sale, or for cash from the start), so a wrong report can never assign the money.
-- 2) movement_set_reported_collector: administración records or clears it, audited.
-- 3) movement_inbox / movement_inbox_counts: optional filters by collector (reported, identified or claiming), bond
--    number and a search over operation number, concept and amount. Same scope and order as before (20270159).
-- 4) movement_detail returns the reported collector.

-- 1)
alter table public.received_movements
  add column reported_by_collector_id uuid references public.collectors on delete restrict;
create index received_movements_reported_collector_idx on public.received_movements(reported_by_collector_id)
  where reported_by_collector_id is not null;

-- 2) Who enters or identifies movements can say which collector reported one. Returns false when nothing changed.
create function public.movement_set_reported_collector(p_movement_id uuid, p_collector_id uuid, p_request_id text default null)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := public.current_profile_id(); m public.received_movements;
begin
  if not (coalesce(public.has_permission('movement.create'),false) or coalesce(public.has_permission('movement.identify'),false)) then
    raise exception 'permission denied: movement.create or movement.identify is required' using errcode='42501';
  end if;
  select * into m from public.received_movements where id=p_movement_id for update;
  if not found then raise exception 'movement not found' using errcode='P0002'; end if;
  if m.direction <> 'in' or m.reversed_at is not null then
    raise exception 'movement cannot be changed' using errcode='55000';
  end if;
  if p_collector_id is not null and not exists (select 1 from public.collectors where id=p_collector_id) then
    raise exception 'collector not found' using errcode='P0002';
  end if;
  if m.reported_by_collector_id is not distinct from p_collector_id then return false; end if;
  update public.received_movements set reported_by_collector_id=p_collector_id where id=p_movement_id;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
    values(v_actor,'movement.set_reported_collector','received_movement',p_movement_id::text,
      jsonb_build_object('reported_by_collector_id',m.reported_by_collector_id,'campaign_id',m.campaign_id),
      jsonb_build_object('reported_by_collector_id',p_collector_id,'campaign_id',m.campaign_id),p_request_id);
  return true;
end $$;
revoke all on function public.movement_set_reported_collector(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.movement_set_reported_collector(uuid,uuid,text) to authenticated;

-- 3) The filters, in one place for the list and its counts. Every argument null means no filter.
--    Collector: the one who reported it, the one it was identified for, or one whose claim matched it.
--    Bond: a live proposal or application to a sale of that bond, or a matched claim for one.
--    Search: part of the operation number (letters and digits only), part of the concept, or the exact amount.
create function public.movement_inbox_matches(m public.received_movements, p_collector_id uuid, p_bond_number integer,
  p_search text, p_search_amount numeric)
returns boolean language sql stable set search_path = '' as $$
  select (p_collector_id is null or m.reported_by_collector_id=p_collector_id or m.collector_id=p_collector_id
      or exists (select 1 from public.movement_claims k where k.movement_id=m.id and k.collector_id=p_collector_id
        and k.status in ('matched','conflict')))
    and (p_bond_number is null
      or exists (select 1 from public.movement_allocations a join public.sales s on s.id=a.sale_id
        join public.bond_numbers bn on bn.bond_id=s.bond_id
        where a.movement_id=m.id and a.kind='installment' and a.status in ('proposed','applied') and bn.number_value=p_bond_number)
      or exists (select 1 from public.movement_claims k join public.sales s on s.id=k.sale_id
        join public.bond_numbers bn on bn.bond_id=s.bond_id
        where k.movement_id=m.id and k.status in ('matched','conflict') and bn.number_value=p_bond_number))
    and (nullif(btrim(p_search),'') is null
      or (regexp_replace(upper(p_search),'[^A-Z0-9]','','g') <> ''
        and strpos(regexp_replace(upper(coalesce(m.operation_number,'')),'[^A-Z0-9]','','g'),
          regexp_replace(upper(p_search),'[^A-Z0-9]','','g')) > 0)
      or strpos(lower(coalesce(m.concept,'')), lower(btrim(p_search))) > 0
      or (p_search_amount is not null and m.gross_amount=p_search_amount))
$$;
revoke all on function public.movement_inbox_matches(public.received_movements,uuid,integer,text,numeric) from public,anon,authenticated,service_role;

drop function public.movement_inbox(uuid,text,integer,integer);
create function public.movement_inbox(p_campaign_id uuid, p_filter text default 'pending', p_limit integer default 25,
  p_offset integer default 0, p_collector_id uuid default null, p_bond_number integer default null,
  p_search text default null, p_search_amount numeric default null)
returns table(movement_id uuid, status text, needs_review boolean, review_reason text, source text, method text,
  gross_amount numeric, remainder numeric, paid_at timestamptz, paid_at_precision text, registered_at timestamptz,
  waiting_days integer, operation_number text, concept text, collector_name text, bond_numbers integer[],
  weak_match boolean, has_suggestion boolean, reported_collector_name text, total_count bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(public.has_permission('movement.view'),false) then
    raise exception 'permission denied: movement.view is required' using errcode='42501';
  end if;
  if p_filter is null or p_filter not in ('pending','unidentified','identified','partially_applied','review')
    or p_limit is null or p_limit not between 1 and 100 or p_offset is null or p_offset < 0
    or p_bond_number < 0 or char_length(p_search) > 200 then
    raise exception 'invalid inbox filter or page' using errcode='22023';
  end if;
  if not exists (select 1 from public.campaigns where id=p_campaign_id) then
    raise exception 'campaign not found' using errcode='P0002';
  end if;
  return query
  with base as (
    select m.* from public.received_movements m
    where (m.campaign_id=p_campaign_id or m.campaign_id is null) and m.direction='in' and m.reversed_at is null
      and m.status in ('unidentified','identified','partially_applied')
      and case p_filter when 'pending' then true when 'review' then m.needs_review else m.status=p_filter end
      and public.movement_inbox_matches(m,p_collector_id,p_bond_number,p_search,p_search_amount)
  )
  select m.id,m.status,m.needs_review,m.review_reason,m.source,m.method,m.gross_amount,
    m.gross_amount-coalesce((select sum(a.amount) from public.movement_allocations a
      where a.movement_id=m.id and a.status in ('proposed','applied')),0),
    m.paid_at,m.paid_at_precision,m.registered_at,
    ((now() at time zone 'America/Argentina/Buenos_Aires')::date-(m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date)::integer,
    m.operation_number,m.concept,c.display_name,
    array(select distinct bn.number_value from public.movement_allocations a join public.sales s on s.id=a.sale_id
      join public.bond_numbers bn on bn.bond_id=s.bond_id and bn.number_kind='base'
      where a.movement_id=m.id and a.kind='installment' and a.status in ('proposed','applied') order by bn.number_value),
    exists (select 1 from public.movement_allocations a where a.movement_id=m.id and a.status='proposed' and a.method='collector_claim_window'),
    exists (select 1 from public.movement_allocations a where a.movement_id=m.id and a.status='suggested'),
    r.display_name,
    count(*) over ()
  from base m left join public.collectors c on c.id=m.collector_id
    left join public.collectors r on r.id=m.reported_by_collector_id
  order by m.paid_at,m.id
  limit p_limit offset p_offset;
end $$;
revoke all on function public.movement_inbox(uuid,text,integer,integer,uuid,integer,text,numeric) from public,anon,authenticated,service_role;
grant execute on function public.movement_inbox(uuid,text,integer,integer,uuid,integer,text,numeric) to authenticated;

-- Counts per status tab, with the same filters applied.
drop function public.movement_inbox_counts(uuid);
create function public.movement_inbox_counts(p_campaign_id uuid, p_collector_id uuid default null,
  p_bond_number integer default null, p_search text default null, p_search_amount numeric default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v jsonb;
begin
  if not coalesce(public.has_permission('movement.view'),false) then
    raise exception 'permission denied: movement.view is required' using errcode='42501';
  end if;
  if p_bond_number < 0 or char_length(p_search) > 200 then
    raise exception 'invalid inbox filter or page' using errcode='22023';
  end if;
  if not exists (select 1 from public.campaigns where id=p_campaign_id) then
    raise exception 'campaign not found' using errcode='P0002';
  end if;
  select jsonb_build_object('pending',count(*),
      'unidentified',count(*) filter (where m.status='unidentified'),
      'identified',count(*) filter (where m.status='identified'),
      'partially_applied',count(*) filter (where m.status='partially_applied'),
      'review',count(*) filter (where m.needs_review))
    into v from public.received_movements m
    where (m.campaign_id=p_campaign_id or m.campaign_id is null) and m.direction='in' and m.reversed_at is null
      and m.status in ('unidentified','identified','partially_applied')
      and public.movement_inbox_matches(m,p_collector_id,p_bond_number,p_search,p_search_amount);
  return v;
end $$;
revoke all on function public.movement_inbox_counts(uuid,uuid,integer,text,numeric) from public,anon,authenticated,service_role;
grant execute on function public.movement_inbox_counts(uuid,uuid,integer,text,numeric) to authenticated;

-- 4) Latest definition: 20270159000000_movement_inbox_readers.sql. Adds the reported collector.
create or replace function public.movement_detail(p_movement_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare m public.received_movements; v_buyers boolean := coalesce(public.has_permission('buyer.view'),false);
  v_payer boolean := coalesce(public.has_permission('payer.view'),false);
begin
  if not coalesce(public.has_permission('movement.view'),false) then
    raise exception 'permission denied: movement.view is required' using errcode='42501';
  end if;
  select * into m from public.received_movements where id=p_movement_id;
  if not found then raise exception 'movement not found' using errcode='P0002'; end if;
  return jsonb_build_object(
    'movement',jsonb_build_object('id',m.id,'campaign_id',m.campaign_id,'status',m.status,'needs_review',m.needs_review,
      'review_reason',m.review_reason,'review_discrepancy',m.review_discrepancy,'source',m.source,'method',m.method,
      'gross_amount',m.gross_amount,'provider_fee',m.provider_fee,'net_amount',m.net_amount,
      'remainder',m.gross_amount-coalesce((select sum(a.amount) from public.movement_allocations a
        where a.movement_id=m.id and a.status in ('proposed','applied')),0),
      'paid_at',m.paid_at,'paid_at_precision',m.paid_at_precision,'registered_at',m.registered_at,
      'operation_number',m.operation_number,'receiving_account',m.receiving_account,'concept',m.concept,
      'verification',m.verification,'custody',m.custody,'collector_note',m.collector_note,
      'collector_name',(select display_name from public.collectors where id=m.collector_id),
      'reported_collector_id',m.reported_by_collector_id,
      'reported_collector_name',(select display_name from public.collectors where id=m.reported_by_collector_id),
      'reversed_at',m.reversed_at,'reversal_reason',m.reversal_reason),
    'allocations',(select coalesce(jsonb_agg(jsonb_build_object('id',a.id,'kind',a.kind,'status',a.status,'amount',a.amount,
        'method',a.method,'reason',a.reason,'refund_reference',a.refund_reference,'sale_id',a.sale_id,
        'installment_number',i.installment_number,'due_date',i.due_date,
        'bond_numbers',(select coalesce(jsonb_agg(bn.number_value order by bn.number_value),'[]'::jsonb) from public.bond_numbers bn
          where bn.bond_id=s.bond_id and bn.number_kind='base'),
        'buyer_name',case when v_buyers and b.id is not null then coalesce(b.business_name,nullif(btrim(concat_ws(' ',b.first_name,b.last_name)),'')) end,
        'collector_name',c.display_name,'payment_id',a.payment_id,'identified_at',a.identified_at,
        'released_at',a.released_at,'release_reason',a.release_reason)
        order by (a.status='released'),a.identified_at,a.id),'[]'::jsonb)
      from public.movement_allocations a
      left join public.installments i on i.id=a.installment_id
      left join public.sales s on s.id=a.sale_id
      left join public.buyers b on b.id=s.buyer_id
      left join public.collectors c on c.id=s.collector_id
      where a.movement_id=m.id),
    'claims',(select coalesce(jsonb_agg(jsonb_build_object('id',k.id,'status',k.status,'collector_name',c.display_name,
        'operation_number',k.operation_number,'claimed_amount',k.claimed_amount,'claimed_paid_at',k.claimed_paid_at,
        'match_kind',k.match_kind,'match_note',k.match_note,'ambiguous',k.ambiguous,'sale_id',k.sale_id,
        'bond_numbers',(select coalesce(jsonb_agg(bn.number_value order by bn.number_value),'[]'::jsonb) from public.sales s
          join public.bond_numbers bn on bn.bond_id=s.bond_id and bn.number_kind='base' where s.id=k.sale_id))
        order by k.created_at,k.id),'[]'::jsonb)
      from public.movement_claims k left join public.collectors c on c.id=k.collector_id where k.movement_id=m.id),
    'payer_visible',v_payer,
    'payer',case when v_payer then (select jsonb_build_object('holder_name',p.holder_name,'tax_id',p.tax_id,'cbu',p.cbu,
        'alias',p.alias,'status',p.status) from public.payer_accounts p where p.id=m.payer_account_id) end);
end $$;
revoke all on function public.movement_detail(uuid) from public,anon,authenticated,service_role;
grant execute on function public.movement_detail(uuid) to authenticated;
