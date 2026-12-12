-- S1-13 (SAN-214): the collector portal notifies a transfer with the receipt data, and reads its own notices.
--
-- portal_payment_submit already turns a portal transfer into a claim, but only with the amount and the day
-- (midnight). The portal form now sends what the receipt shows: the operation number (preferred) or the
-- time of the transfer, so the matcher (movement_claim_submit, 20270154) can find the movement.

-- Collector: notify a transfer for installments of an own active sale. Same reservation rules as
-- portal_payment_submit_internal (20270156): serialised per sale, every committed claim and proposal counted.
create function public.portal_transfer_claim_submit(p_sale_id uuid, p_amount numeric, p_applications jsonb,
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
    if v_applied > public.movement_installment_open(v_installment) - public.portal_installment_claimed(v_installment) then
      raise exception 'payment applications exceed installment amount' using errcode = '23514';
    end if;
    v_items := v_items || jsonb_build_array(jsonb_build_object('installment_id', v_installment, 'amount', v_applied));
    v_sum := v_sum + v_applied;
  end loop;
  if v_sum <> p_amount then
    raise exception 'payment applications must equal the payment amount' using errcode = '22023';
  end if;
  -- The claim, its audit row and the matcher (movement_claim_submit owns all three).
  return public.movement_claim_submit(p_sale_id, v_items, v_op, p_amount, p_paid_at, p_request_id);
end $$;
revoke all on function public.portal_transfer_claim_submit(uuid,numeric,jsonb,text,timestamptz,text) from public, anon, authenticated, service_role;
grant execute on function public.portal_transfer_claim_submit(uuid,numeric,jsonb,text,timestamptz,text) to authenticated;

-- Collector: own transfer notices of one campaign, with the bond and the installments. Nothing about the
-- movement, the payer or another claimant. 'conflict' reads 'in_review'; a matched notice whose payment was
-- confirmed reads 'confirmed'.
create function public.portal_my_transfer_claims(p_campaign_id uuid)
returns table(claim_id uuid, status text, operation_number text, amount numeric, paid_at timestamptz, sale_id uuid,
  bond_number integer, number_digits integer, installment_numbers integer[], created_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(public.has_permission('movement.view_own'), false) then
    raise exception 'permission denied: movement.view_own is required' using errcode = '42501';
  end if;
  return query
    select c.id,
      case
        when c.status = 'conflict' then 'in_review'
        when c.status = 'matched' and exists (select 1 from public.movement_allocations a join public.payments p on p.id = a.payment_id
          where a.movement_id = c.movement_id and a.sale_id = c.sale_id and a.status = 'applied' and p.status not in ('annulled','adjusted'))
          then 'confirmed'
        else c.status
      end,
      c.operation_number, c.claimed_amount, c.claimed_paid_at, c.sale_id,
      (select min(n.number_value)::integer from public.bond_numbers n where n.bond_id = s.bond_id and n.number_kind = 'base'),
      ca.number_digits,
      array(select i.installment_number from jsonb_array_elements(c.installments) x
        join public.installments i on i.id = (x->>'installment_id')::uuid order by i.installment_number)::integer[],
      c.created_at
    from public.movement_claims c join public.sales s on s.id = c.sale_id join public.campaigns ca on ca.id = s.campaign_id
    where public.is_own_collector(c.collector_id) and s.campaign_id = p_campaign_id
    order by c.created_at desc, c.id;
end $$;
revoke all on function public.portal_my_transfer_claims(uuid) from public, anon, authenticated, service_role;
grant execute on function public.portal_my_transfer_claims(uuid) to authenticated;
