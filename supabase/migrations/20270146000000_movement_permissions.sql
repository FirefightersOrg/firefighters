-- SAN-202: received-movement permission catalog and role grants.
insert into public.permissions (code, description) values
  ('movement.view', 'See the received-money inbox and movements (no payer data).'),
  ('movement.create', 'Enter a received movement manually.'),
  ('movement.identify', 'Allocate, release, resolve conflicts and claims.'),
  ('movement.confirm', 'Confirm identified movements into payments.'),
  ('movement.reject', 'Return and not-applicable dispositions; reject declared cash.'),
  ('movement.revert', 'Revert a movement (reversal or chargeback).'),
  ('movement.claim_own', 'Collector claims a transfer for an own sale.'),
  ('movement.view_own', 'Collector sees own cash in custody, claims and statuses.'),
  ('movement.override_eligibility_date', 'Override a cash payment''s draw eligibility date with a reason.'),
  ('movement.settings', 'Thresholds and windows of the received-money flow.'),
  ('payer.view', 'See third-party payer data and payer-buyer links.'),
  ('payer.manage', 'Link, unlink and purge payer accounts.'),
  ('ingestion.view', 'See raw ingestion events and verification results.')
on conflict (code) do update set description = excluded.description;

insert into public.role_permissions (role_id, permission_id)
select r.id, p.id
from public.roles r
join public.permissions p on (r.name, p.code) in (
  ('admin', 'movement.view'),
  ('treasurer', 'movement.view'),
  ('operator', 'movement.view'),
  ('admin', 'movement.create'),
  ('treasurer', 'movement.create'),
  ('operator', 'movement.create'),
  ('admin', 'movement.identify'),
  ('treasurer', 'movement.identify'),
  ('operator', 'movement.identify'),
  ('admin', 'movement.confirm'),
  ('treasurer', 'movement.confirm'),
  ('operator', 'movement.confirm'),
  ('admin', 'movement.reject'),
  ('treasurer', 'movement.reject'),
  ('admin', 'movement.revert'),
  ('treasurer', 'movement.revert'),
  ('admin', 'movement.claim_own'),
  ('collector', 'movement.claim_own'),
  ('admin', 'movement.view_own'),
  ('collector', 'movement.view_own'),
  ('admin', 'movement.override_eligibility_date'),
  ('treasurer', 'movement.override_eligibility_date'),
  ('admin', 'movement.settings'),
  ('admin', 'payer.view'),
  ('treasurer', 'payer.view'),
  ('admin', 'payer.manage'),
  ('treasurer', 'payer.manage'),
  ('admin', 'ingestion.view')
)
on conflict do nothing;
