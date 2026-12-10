begin;
select plan(15);

select is((select count(*)::int from public.roles), 5, '5 roles seeded');
select is((select count(*)::int from public.permissions), 71, '71 permissions seeded');
select is(
  (select array_agg(name order by name) from public.roles),
  array['admin', 'collector', 'operator', 'read-only', 'treasurer'],
  'role names match'
);
select is(
  (select count(*)::int from public.permissions where code in ('role.manage')),
  0, 'no role.manage permission'
);

create temp table _rp on commit drop as
select r.name as role_name, p.code
from public.role_permissions rp
join public.roles r on r.id = rp.role_id
join public.permissions p on p.id = rp.permission_id;

select is((select count(*)::int from _rp where role_name = 'admin'), 71, 'admin has all 71 permissions');
select is((select count(*)::int from _rp where role_name = 'operator'), 25, 'operator has 25 permissions (bond.scan in SAN-44; SAN-93 view and matrix decisions)');
select is((select count(*)::int from _rp where role_name = 'treasurer'), 32, 'treasurer has 32 permissions including party reads');
select is((select count(*)::int from _rp where role_name = 'read-only'), 8, 'read-only has 8 permissions including party reads');
select is(
  (select array_agg(code order by code) from _rp where role_name = 'collector'),
  array['bond.view_own', 'campaign.view', 'collector.ledger.view_own', 'movement.claim_own', 'movement.view_own', 'payment.create_own', 'sale.create_own', 'sale.view_own'], 'collector grants match the matrix'
);
select is((select count(*)::int from _rp where role_name = 'collector'), 8, 'collector has 8 permissions (campaign.view in SAN-93; own-scope codes in SAN-143; sale.create_own in SAN-177)');

select ok(exists (select 1 from _rp where role_name = 'treasurer' and code = 'payment.annul'), 'treasurer has payment.annul');
select ok(not exists (select 1 from _rp where role_name = 'operator' and code = 'payment.annul'), 'operator lacks payment.annul');
select is(
  (select array_agg(code order by code) from _rp where role_name = 'read-only'),
  array['bond.view', 'buyer.view', 'campaign.view', 'collector.view', 'commission.view', 'report.export', 'report.view_financial', 'report.view_operational'],
  'read-only grants match the matrix'
);
select is(
  (select array_agg(code order by code) from _rp where role_name = 'operator'),
  array['bond.assign', 'bond.create', 'bond.import', 'bond.return', 'bond.scan', 'bond.view', 'buyer.manage', 'buyer.view',
        'campaign.view', 'collector.view', 'draw.load_winner', 'draw.view', 'movement.confirm', 'movement.create', 'movement.identify', 'movement.view', 'payment.create', 'payment.view',
        'report.export', 'report.view_operational', 'sale.create', 'sale.view', 'settlement.create', 'settlement.update_open', 'settlement.view'],
  'operator grants match the matrix (bond.return, not bond.mark_lost)'
);
select is(
  (select array_agg(code order by code) from _rp where role_name = 'treasurer'),
  array['audit.view', 'bond.view', 'buyer.view', 'campaign.view', 'collector.ledger.view', 'collector.view', 'commission.adjust',
        'commission.view', 'draw.freeze_roster', 'draw.load_winner', 'draw.view', 'movement.confirm', 'movement.create', 'movement.identify', 'movement.override_eligibility_date', 'movement.reject', 'movement.revert', 'movement.view', 'payer.manage', 'payer.view', 'payment.annul',
        'payment.create', 'payment.view', 'report.export', 'report.view_financial', 'report.view_operational', 'sale.mark_uncollectible', 'sale.view', 'settlement.close', 'settlement.correct',
        'settlement.create', 'settlement.view'],
  'treasurer grants match the matrix'
);

select * from finish();
rollback;
