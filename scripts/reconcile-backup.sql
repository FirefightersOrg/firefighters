-- Post-restoration reconciliation (SAN-90, docs/backup-operations.md).
--
-- Read-only: only SELECTs. Run it against the production database (before the incident, or from
-- the last good export) and against the restored database, then compare the outputs line by line.
--
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -X -A -F $'\t' -f scripts/reconcile-backup.sql
--
-- Local check:
--   docker exec -i supabase_db_firefighters psql -U postgres -v ON_ERROR_STOP=1 -X -A -F $'\t' \
--     < scripts/reconcile-backup.sql
--
-- Sections 1-4b are totals per campaign (bonds, payments, settlements, collector balances).
-- Section 5 lists integrity checks that must return zero rows. Section 6 covers draws and prizes. Section 7 (SAN-216) covers received money:
-- movements, allocations, claims and settings totals (7-7d) and integrity checks 7e-7g. Payer data
-- (payer accounts, payloads, concepts) is never exported, so it is not reconciled here.

\echo '== 1. bonds per campaign and commercial status (count, total_value)'
select campaign_id, commercial_status, count(*) as bonds, coalesce(sum(total_value), 0)::text as total_value
from public.bonds
group by campaign_id, commercial_status
order by campaign_id, commercial_status;

\echo '== 2. payments per campaign and status (count, amount)'
select campaign_id, status, count(*) as payments, coalesce(sum(amount), 0)::text as amount
from public.payments
group by campaign_id, status
order by campaign_id, status;

\echo '== 3. settlements per campaign and status (count, totals)'
select campaign_id, status, count(*) as settlements,
  coalesce(sum(total_cash), 0)::text as total_cash,
  coalesce(sum(total_transfer), 0)::text as total_transfer,
  coalesce(sum(total_amount), 0)::text as total_amount,
  coalesce(sum(commission_amount), 0)::text as commission_amount,
  coalesce(sum(commission_paid_amount), 0)::text as commission_paid_amount,
  coalesce(sum(net_to_firefighters), 0)::text as net_to_firefighters
from public.settlements
group by campaign_id, status
order by campaign_id, status;

\echo '== 4. collector balances per campaign (credits - debits; annulled and reference entries excluded, SAN-107)'
select campaign_id, collector_id, count(*) as entries,
  coalesce(sum(public.ledger_signed_amount(status, direction, amount, affects_balance)), 0)::text as balance
from public.collector_ledger_entries
where status <> 'annulled'
group by campaign_id, collector_id
order by campaign_id, collector_id;

\echo '== 4b. correction links and settlement corrections per campaign (SAN-114)'
select p.campaign_id, 'payments_replacing' as item, count(*)::text as value
from public.payments p
where p.replaces_payment_id is not null
group by p.campaign_id
union all
select campaign_id, 'ledger_entries_correcting_sale', count(*)::text
from public.collector_ledger_entries
where corrects_sale_id is not null
group by campaign_id
union all
select s.campaign_id, 'settlement_corrections', count(*)::text
from public.settlement_corrections sc
join public.settlements s on s.id = sc.settlement_id
group by s.campaign_id
union all
select s.campaign_id, 'commission_delta', coalesce(sum(sc.commission_delta), 0)::text
from public.settlement_corrections sc
join public.settlements s on s.id = sc.settlement_id
group by s.campaign_id
union all
select s.campaign_id, 'cash_retained_delta', coalesce(sum(sc.cash_retained_delta), 0)::text
from public.settlement_corrections sc
join public.settlements s on s.id = sc.settlement_id
group by s.campaign_id
order by 1, 2;

\echo '== 5a. integrity: bonds with a sale-side collector/buyer that no longer exists (expect 0 rows)'
select b.id as bond_id
from public.bonds b
left join public.collectors c on c.id = b.current_collector_id
left join public.buyers y on y.id = b.current_buyer_id
where (b.current_collector_id is not null and c.id is null)
   or (b.current_buyer_id is not null and y.id is null);

\echo '== 5b. integrity: payments whose settlement belongs to another collector (expect 0 rows)'
select p.id as payment_id, p.settlement_id
from public.payments p
join public.settlements s on s.id = p.settlement_id
where s.collector_id <> p.collector_id;

\echo '== 5c. integrity: payment applications exceeding the payment amount (expect 0 rows)'
select pi.payment_id, p.amount::text as payment_amount, sum(pi.amount_applied)::text as applied
from public.payment_installments pi
join public.payments p on p.id = pi.payment_id
group by pi.payment_id, p.amount
having sum(pi.amount_applied) > p.amount;

\echo '== 5d. integrity: number of audit_log rows per entity type (compare with the source)'
select entity_type, count(*) as rows
from public.audit_log
group by entity_type
order by entity_type;

\echo '== 6. frozen rosters: entries per frozen roster (compare with the source; one frozen roster per draw)'
select d.campaign_id, d.id as draw_id, r.id as roster_id, r.frozen_at, count(e.id) as entries
from public.draw_rosters r
join public.draws d on d.id = r.draw_id
left join public.draw_roster_entries e on e.draw_roster_id = r.id
where r.status = 'frozen'
group by d.campaign_id, d.id, r.id, r.frozen_at
order by d.campaign_id, d.draw_date, d.id;

\echo '== 6b. winners and prizes: prizes per draw and status, with winning numbers and awards (compare with the source)'
select d.campaign_id, d.id as draw_id, pr.status as prize_status, count(*) as prizes,
  count(w.id) as winning_numbers,
  count(*) filter (where w.result_status = 'eligible_winner') as eligible_winners,
  coalesce(sum(a.live), 0) as live_awards, coalesce(sum(a.delivered), 0) as delivered_awards,
  coalesce(sum(a.annulled), 0) as annulled_awards
from public.prizes pr
join public.draws d on d.id = pr.draw_id
left join public.winning_numbers w on w.prize_id = pr.id
left join lateral (
  select count(*) filter (where pa.status <> 'annulled') as live,
         count(*) filter (where pa.status = 'delivered') as delivered,
         count(*) filter (where pa.status = 'annulled') as annulled
  from public.prize_awards pa where pa.prize_id = pr.id
) a on true
group by d.campaign_id, d.id, d.draw_date, pr.status
order by d.campaign_id, d.draw_date, d.id, pr.status;

\echo '== 6c. integrity: prizes with more than one live award, or delivered without a delivered award (expect 0 rows)'
select pr.id as prize_id, pr.status,
  count(pa.id) filter (where pa.status <> 'annulled') as live_awards,
  count(pa.id) filter (where pa.status = 'delivered') as delivered_awards
from public.prizes pr
left join public.prize_awards pa on pa.prize_id = pr.id
group by pr.id, pr.status
having count(pa.id) filter (where pa.status <> 'annulled') > 1
  or (pr.status = 'delivered') <> (count(pa.id) filter (where pa.status = 'delivered') = 1);

\echo '== 7. received movements per campaign, status and method (count, gross); campaign is empty while unidentified (SAN-216)'
select campaign_id, status, method, count(*) as movements, coalesce(sum(gross_amount), 0)::text as gross_amount
from public.received_movements
group by campaign_id, status, method
order by campaign_id nulls first, status, method;

\echo '== 7b. movement allocations per status and kind (count, amount)'
select a.status, a.kind, count(*) as allocations, coalesce(sum(a.amount), 0)::text as amount
from public.movement_allocations a
group by a.status, a.kind
order by a.status, a.kind;

\echo '== 7c. movement claims per status'
select status, count(*) as claims
from public.movement_claims
group by status
order by status;

\echo '== 7d. movement settings and legacy cutover state (single row; legacy_cutover_by is a profile id)'
select claim_expiry_days, cash_max_days_without_settlement, match_window_hours, amount_tolerance::text as amount_tolerance,
  legacy_payments_enabled, legacy_cutover_at, legacy_cutover_by
from public.movement_settings;

\echo '== 7e. integrity: live payments of a movement differ from its applied installment allocations (expect 0 rows)'
select m.id as movement_id,
  coalesce(p.amount, 0)::text as live_payments,
  coalesce(a.amount, 0)::text as applied_allocations
from public.received_movements m
left join (
  select received_movement_id, sum(amount) as amount
  from public.payments
  where received_movement_id is not null and status not in ('annulled', 'adjusted')
  group by received_movement_id
) p on p.received_movement_id = m.id
left join (
  select movement_id, sum(amount) as amount
  from public.movement_allocations
  where kind = 'installment' and status = 'applied'
  group by movement_id
) a on a.movement_id = m.id
where coalesce(p.amount, 0) <> coalesce(a.amount, 0);

\echo '== 7e2. integrity: an applied installment allocation whose payment is missing, annulled or of another movement (expect 0 rows)'
select a.id as allocation_id, a.payment_id
from public.movement_allocations a
left join public.payments p on p.id = a.payment_id
where a.kind = 'installment' and a.status = 'applied'
  and (p.id is null or p.status in ('annulled', 'adjusted') or p.received_movement_id is distinct from a.movement_id);

\echo '== 7f. integrity: movement status differs from the status derived from its allocations (expect 0 rows)'
select m.id as movement_id, m.status, d.expected
from public.received_movements m
join lateral (
  select case
      when m.reversed_at is not null then 'reverted'
      when x.applied and (x.reserved < m.gross_amount or x.proposed) then 'partially_applied'
      when x.applied then 'confirmed'
      when x.proposed then 'identified'
      when x.reserved < m.gross_amount and (x.ret or x.na) then 'partially_applied'
      when x.reserved = m.gross_amount and x.ret then 'returned'
      when x.reserved = m.gross_amount and x.na then 'not_applicable'
      else 'unidentified' end as expected
  from (
    select coalesce(sum(amount) filter (where status in ('proposed', 'applied')), 0) as reserved,
      coalesce(bool_or(kind = 'installment' and status = 'proposed'), false) as proposed,
      coalesce(bool_or(kind = 'installment' and status = 'applied'), false) as applied,
      coalesce(bool_or(kind = 'return' and status in ('proposed', 'applied')), false) as ret,
      coalesce(bool_or(kind = 'not_applicable' and status in ('proposed', 'applied')), false) as na
    from public.movement_allocations where movement_id = m.id
  ) x
) d on true
where m.status is distinct from d.expected;

\echo '== 7g. integrity: live allocations (proposed or applied) exceed the movement gross (expect 0 rows)'
select m.id as movement_id, m.gross_amount::text as gross_amount, sum(a.amount)::text as allocated
from public.received_movements m
join public.movement_allocations a on a.movement_id = m.id and a.status in ('proposed', 'applied')
group by m.id, m.gross_amount
having sum(a.amount) > m.gross_amount;
