-- SAN-213 (S1-12): narrow readers for the administración screens (inbox, movement detail, identify lookup).
-- Definer functions shaped for the UI, so the pages never join protected tables from the client. Each one checks
-- its permission; payer data only with payer.view and buyer names only with buyer.view (design 7).

-- Pending inbox of a campaign: movements of the campaign plus the ones with no campaign yet (unidentified money
-- is not tied to a campaign until it is identified). Oldest first. remainder = gross - proposed - applied - dispositions.
create function public.movement_inbox(p_campaign_id uuid, p_filter text default 'pending', p_limit integer default 25, p_offset integer default 0)
returns table(movement_id uuid, status text, needs_review boolean, review_reason text, source text, method text,
  gross_amount numeric, remainder numeric, paid_at timestamptz, paid_at_precision text, registered_at timestamptz,
  waiting_days integer, operation_number text, concept text, collector_name text, bond_numbers integer[],
  weak_match boolean, has_suggestion boolean, total_count bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(public.has_permission('movement.view'),false) then
    raise exception 'permission denied: movement.view is required' using errcode='42501';
  end if;
  if p_filter is null or p_filter not in ('pending','unidentified','identified','partially_applied','review')
    or p_limit is null or p_limit not between 1 and 100 or p_offset is null or p_offset < 0 then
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
    count(*) over ()
  from base m left join public.collectors c on c.id=m.collector_id
  order by m.paid_at,m.id
  limit p_limit offset p_offset;
end $$;
revoke all on function public.movement_inbox(uuid,text,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.movement_inbox(uuid,text,integer,integer) to authenticated;

-- Counts for the inbox filter, same scope as movement_inbox.
create function public.movement_inbox_counts(p_campaign_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v jsonb;
begin
  if not coalesce(public.has_permission('movement.view'),false) then
    raise exception 'permission denied: movement.view is required' using errcode='42501';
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
      and m.status in ('unidentified','identified','partially_applied');
  return v;
end $$;
revoke all on function public.movement_inbox_counts(uuid) from public,anon,authenticated,service_role;
grant execute on function public.movement_inbox_counts(uuid) to authenticated;

-- One movement for its detail page: facts, remainder, allocations with their bond and installment, claims, and
-- the payer only with payer.view. Buyer names only with buyer.view.
create function public.movement_detail(p_movement_id uuid) returns jsonb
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

-- Identify: find the active or pending sale of a bond number in the campaign (a pata member maps to its pata, as
-- the roster does) with its pending installments and what is still open on each (live payments and unpaid
-- proposals already deducted). Null when no sale covers that number.
create function public.movement_sale_lookup(p_campaign_id uuid, p_bond_number integer) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s public.sales; v_buyers boolean := coalesce(public.has_permission('buyer.view'),false);
begin
  if not coalesce(public.has_permission('movement.identify'),false) then
    raise exception 'permission denied: movement.identify is required' using errcode='42501';
  end if;
  if p_bond_number is null or p_bond_number < 0 then
    raise exception 'invalid bond number' using errcode='22023';
  end if;
  select sl.* into s from public.bond_numbers bn
    join public.bonds b on b.id=bn.bond_id
    left join public.bond_groups g on g.member_bond_id=b.id and g.ungrouped_at is null
    join public.sales sl on sl.bond_id=coalesce(g.pata_bond_id,b.id) and sl.status in ('active','pending')
    where bn.campaign_id=p_campaign_id and bn.number_value=p_bond_number
    order by sl.status='active' desc,sl.sold_at desc limit 1;
  if not found then return null; end if;
  return jsonb_build_object('sale_id',s.id,'status',s.status,
    'bond_numbers',(select coalesce(jsonb_agg(bn.number_value order by bn.number_value),'[]'::jsonb) from public.bond_numbers bn
      where bn.bond_id=s.bond_id and bn.number_kind='base'),
    'buyer_name',case when v_buyers then (select coalesce(b.business_name,nullif(btrim(concat_ws(' ',b.first_name,b.last_name)),''))
      from public.buyers b where b.id=s.buyer_id) end,
    'collector_name',(select display_name from public.collectors where id=s.collector_id),
    'installments',(select coalesce(jsonb_agg(jsonb_build_object('id',i.id,'number',i.installment_number,'due_date',i.due_date,
        'amount',i.amount,'open',public.movement_installment_open(i.id)) order by i.installment_number),'[]'::jsonb)
      from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
      where pp.sale_id=s.id and pp.status='active' and i.status='pending'));
end $$;
revoke all on function public.movement_sale_lookup(uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.movement_sale_lookup(uuid,integer) to authenticated;
