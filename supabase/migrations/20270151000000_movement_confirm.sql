-- Multiple allocations of the same sale share one payment.
alter table public.movement_allocations drop constraint movement_allocations_payment_id_key;
create index movement_allocations_payment_idx on public.movement_allocations(payment_id) where payment_id is not null;

create function public.movement_confirm(p_movement_id uuid, p_request_id text)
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
  v_result := jsonb_build_object('movement_id',m.id,'status',public.movement_recompute_status(m.id),'payment_ids',v_ids);
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
    values(v_actor,'movement.confirm','received_movement',m.id::text,to_jsonb(m),v_result,p_request_id);
  return v_result;
end $$;
revoke all on function public.movement_confirm(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.movement_confirm(uuid,text) to authenticated;
