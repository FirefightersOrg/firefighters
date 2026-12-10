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
  v_dni := case when length(v_cuil) = 11 then substr(v_cuil, 3, 8) end;
  return query
    select 'payer_cuil_other_collector_buyer'::text, b.id,
      case when public.normalize_identification(b.tax_id) = v_cuil then 'tax_id' else 'document_number' end
    from public.buyers b
    where (public.normalize_identification(b.tax_id) = v_cuil
        or (v_dni is not null and (public.normalize_identification(b.document_number) = v_dni
                                or public.normalize_identification(b.tax_id) = v_dni)))
      and exists (select 1 from public.sales s where s.buyer_id = b.id and s.status in ('active','pending')
                  and s.collector_id <> p_collector_id)
      and not exists (select 1 from public.sales s where s.buyer_id = b.id and s.status in ('active','pending')
                  and s.collector_id = p_collector_id)
    order by b.id;
end $$;
revoke all on function public.movement_claim_conflict_signals(uuid, uuid) from public, anon, authenticated, service_role;
