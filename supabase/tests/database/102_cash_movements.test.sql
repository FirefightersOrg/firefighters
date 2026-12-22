begin;
select plan(135);
set local time zone 'America/Argentina/Buenos_Aires';
insert into auth.users(id,email) select ('a2090000-0000-0000-0000-00000000000'||n)::uuid,'san209-'||n||'@example.com' from generate_series(1,6)n;
insert into public.profiles(id,auth_user_id,full_name,email,status)
select ('b2090000-0000-0000-0000-00000000000'||n)::uuid,('a2090000-0000-0000-0000-00000000000'||n)::uuid,'Cash '||n,'san209-'||n||'@example.com','active' from generate_series(1,6)n;
insert into public.user_roles(user_id,role_id) select ('b2090000-0000-0000-0000-00000000000'||v.n)::uuid,r.id
from (values(1,'admin'),(2,'treasurer'),(3,'operator'),(4,'collector'),(5,'collector'),(6,'read-only'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['c','ca','cb','buyer','set','draw','frozen','free1','free2','free3','free4','annulledbuyer']);
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
create function pg_temp.day() returns date language sql stable as $$select (now() at time zone 'America/Argentina/Buenos_Aires')::date$$;
create function pg_temp.act(int) returns void language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2090000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
create function pg_temp.apps(text,numeric default 100) returns jsonb language sql stable as $$select jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id($1),'amount_applied',$2))$$;
create function pg_temp.pay(text) returns uuid language sql stable security definer as $$select id from public.payments where received_movement_id=pg_temp.id($1) and status='confirmed'$$;
grant select,insert on ids to authenticated;
grant execute on function pg_temp.id(text),pg_temp.day(),pg_temp.act(int),pg_temp.apps(text,numeric),pg_temp.pay(text) to authenticated,anon,service_role;
-- SAN-224: «Nueva venta» no longer creates a transfer claim (portal_sale_submit is cash only). Claims created by the old
-- path still exist, so the fixture builds one by direct insert (table guards: open, no movement, items + amount + date).
create function pg_temp.legacy_initial_claim(text,text) returns void language sql as $$
  insert into public.movement_claims(claimed_by,collector_id,claimed_amount,claimed_paid_at,sale_id,installments,request_id)
  select 'b2090000-0000-0000-0000-000000000004'::uuid,pg_temp.id('ca'),i.amount,now(),pg_temp.id($1),
    jsonb_build_array(jsonb_build_object('installment_id',i.id,'amount',i.amount)),$2
  from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
  where pp.sale_id=pg_temp.id($1) and pp.status='active' and i.installment_number=1 $$;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at)
values(pg_temp.id('c'),'SAN209 cash',100,1,100,'base_number',pg_temp.day()-100,pg_temp.day()+365);
update public.campaigns set status='active' where id=pg_temp.id('c');
insert into public.collectors(id,display_name,user_profile_id) values(pg_temp.id('ca'),'Cash A','b2090000-0000-0000-0000-000000000004'),(pg_temp.id('cb'),'Cash B','b2090000-0000-0000-0000-000000000005');
insert into public.buyers(id,type,first_name,phone,address) values(pg_temp.id('buyer'),'individual','Cash buyer','123','Private address'),(pg_temp.id('annulledbuyer'),'individual','Hidden buyer','456','Hidden address');
create function pg_temp.fixture(n int,other_collector boolean default false) returns void language plpgsql as $$
declare b uuid; s uuid; pp uuid; i uuid; v_col uuid := pg_temp.id(case when other_collector then 'cb' else 'ca' end);
begin
  insert into public.bonds(campaign_id,kind,origin,commercial_unit_count,total_value) values(pg_temp.id('c'),'simple','printed',1,100) returning id into b;
  insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),b,n*10,'base');
  update public.bonds set commercial_status='delivered_to_collector',current_collector_id=v_col where id=b;
  update public.bonds set commercial_status='sold',current_buyer_id=pg_temp.id('buyer') where id=b;
  insert into public.sales(campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,sold_at,created_by)
  values(pg_temp.id('c'),b,pg_temp.id('buyer'),v_col,'installments',100,pg_temp.day()-40,'b2090000-0000-0000-0000-000000000001') returning id into s;
  insert into public.payment_plans(sale_id,installment_count,total_amount) values(s,1,100) returning id into pp;
  insert into public.installments(payment_plan_id,installment_number,due_date,amount) values(pp,1,pg_temp.day()-2,100) returning id into i;
  insert into ids values('s'||n,s),('i'||n,i),('b'||n,b);
end $$;
select pg_temp.fixture(n) from generate_series(1,8)n;
select pg_temp.fixture(9,true);
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value)
select id,pg_temp.id('c'),'simple','printed',1,100 from ids where k in ('free1','free2','free3','free4');
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind)
select pg_temp.id('c'),id,1000+row_number() over(order by k),'base' from ids where k in ('free1','free2','free3','free4');
update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('ca') where id in (pg_temp.id('free1'),pg_temp.id('free2'),pg_temp.id('free3'),pg_temp.id('free4'));

select pg_temp.act(6); set local role authenticated;
select throws_ok($$select public.portal_payment_submit(pg_temp.id('s1'),100,'cash',pg_temp.apps('i1'),pg_temp.day(),'209-deny-reader')$$,'42501',null,'reader cannot submit cash');
select throws_ok($$select public.portal_my_cash_in_custody()$$,'42501',null,'reader cannot read custody');
select throws_ok($$select public.movement_cash_in_custody(pg_temp.id('c'))$$,'42501',null,'reader cannot read all custody');
select throws_ok($$select public.payment_eligibility_date_changes(pg_temp.id('c'))$$,'42501',null,'reader cannot read override audit');
select pg_temp.act(4);
select throws_ok($$select public.portal_payment_submit(pg_temp.id('s9'),100,'cash',pg_temp.apps('i9'),pg_temp.day(),'209-deny-foreign')$$,'P0002',null,'foreign sale concealed');
select throws_ok($$select public.portal_payment_submit(pg_temp.id('s1'),100,'cash',pg_temp.apps('i9'),pg_temp.day(),'209-deny-installment')$$,'23514',null,'foreign installment rejected');
select throws_ok($$select public.portal_payment_submit(pg_temp.id('s1'),100,'cash',pg_temp.apps('i1'),pg_temp.day()+1,'209-deny-future')$$,'22023',null,'future declaration rejected');
select throws_ok($$select public.portal_payment_submit(pg_temp.id('s1'),100,'cash',pg_temp.apps('i1'),pg_temp.day()-41,'209-deny-before')$$,'22023',null,'before sale date rejected');
select throws_ok($$select public.portal_payment_submit(pg_temp.id('s1'),0,'cash',pg_temp.apps('i1'),pg_temp.day(),'209-deny-zero')$$,'22023',null,'zero rejected');
select throws_ok($$select public.portal_payment_submit(pg_temp.id('s1'),100,'cash','null',pg_temp.day(),'209-deny-null')$$,'22023',null,'null applications rejected');
insert into ids values('cash',public.portal_payment_submit(pg_temp.id('s1'),100,'cash',pg_temp.apps('i1'),pg_temp.day()-2,'209-cash','  En mano  '));
select is(public.portal_payment_submit(pg_temp.id('s1'),100,'cash',pg_temp.apps('i1'),pg_temp.day()-2,'209-cash'),pg_temp.id('cash'),'cash replay returns movement');
select is((select submitted_amount from public.portal_my_sale_reserved(pg_temp.id('s1'))),100::numeric,'form reserves proposed allocations');
select is((select pending_amount from public.portal_my_sale_installments(pg_temp.id('s1'))),100::numeric,'installments show proposed pending');
select is((select balance from public.portal_my_sale_installments(pg_temp.id('s1'))),0::numeric,'installment cannot be collected twice');
select is((select count(*)::int from public.portal_my_campaign_due_installments(pg_temp.id('c')) where installment_id=pg_temp.id('i1')),0,'fully proposed installment not due to collect');
select throws_ok($$select public.portal_payment_submit(pg_temp.id('s1'),1,'cash',pg_temp.apps('i1',1),pg_temp.day(),'209-deny-over')$$,'23514',null,'proposed reserves open balance');
select is((select status from public.portal_my_sale_submissions(pg_temp.id('s1'))),'draft','unconfirmed movement is Enviado');
select is((select count(*)::int from public.portal_my_cash_in_custody() where campaign_id=pg_temp.id('c')),1,'collector sees own cash');
select throws_ok($$select public.movement_cash_in_custody(pg_temp.id('c'))$$,'42501',null,'collector cannot read all custody');
select throws_ok($$select public.payment_eligibility_date_changes(pg_temp.id('c'))$$,'42501',null,'collector cannot read staff audit');
select pg_temp.act(5);
select is((select count(*)::int from public.portal_my_cash_in_custody() where campaign_id=pg_temp.id('c')),0,'other collector cannot see A cash');
select is((select count(*)::int from public.portal_my_sale_submissions(pg_temp.id('s1'))),0,'foreign movement submission concealed');
insert into ids values('cashB',public.portal_payment_submit(pg_temp.id('s9'),100,'cash',pg_temp.apps('i9'),pg_temp.day(),'209-cash-b'));
reset role;
select is((select count(*)::int from public.payments where sale_id=pg_temp.id('s1')),0,'cash creates no draft payment');
select is((select source||'/'||method||'/'||custody||'/'||verification||'/'||status from public.received_movements where id=pg_temp.id('cash')),'collector_cash/cash/collector/declared/identified','cash facts');
select is((select collector_id from public.received_movements where id=pg_temp.id('cash')),pg_temp.id('ca'),'session determines collector');
select is((select campaign_id from public.received_movements where id=pg_temp.id('cash')),pg_temp.id('c'),'allocation identifies campaign');
select is((select registered_at from public.received_movements where id=pg_temp.id('cash')),now(),'registration time is server-set');
select is((select paid_at_precision from public.received_movements where id=pg_temp.id('cash')),'date_only','cash has date precision');
select is((select paid_at from public.received_movements where id=pg_temp.id('cash')),(pg_temp.day()-2)::timestamp at time zone 'America/Argentina/Buenos_Aires','cash stored at BA start of day');
select is((select collector_note from public.received_movements where id=pg_temp.id('cash')),'En mano','collector note lives on movement');
select is((select count(*)::int from public.movement_allocations where movement_id=pg_temp.id('cash') and status='proposed' and method='manual'),1,'one conservative manual proposal');
select throws_ok($$update public.received_movements set registered_at=now()-interval '1 day' where id=pg_temp.id('cash')$$,'23001',null,'registration immutable even for owner');
select is((select count(*)::int from public.audit_log where request_id='209-cash' and action='payment.collector_submit' and entity_id=pg_temp.id('cash')::text and entity_type='received_movement'),1,'movement submission audit idempotent');
select is((select new_value->>'payment_date' from public.audit_log where request_id='209-cash' and action='payment.collector_submit'),(pg_temp.day()-2)::text,'audit preserves historical declared date');
select is((select count(*)::int from public.audit_log where request_id like '209-deny-%'),0,'denied requests write no audit');
select is((select count(*)::int from public.received_movements where campaign_id=pg_temp.id('c')),2,'denials create no cash');

select pg_temp.act(4); set local role authenticated;
insert into ids values('claim',(public.portal_transfer_claim_submit(pg_temp.id('s2'),60,pg_temp.apps('i2',60),'209-OP1',null,'209-transfer')->>'claim_id')::uuid);
select is(((public.portal_transfer_claim_submit(pg_temp.id('s2'),60,pg_temp.apps('i2',60),'209-OP1',null,'209-transfer'))->>'claim_id')::uuid,pg_temp.id('claim'),'transfer notice is idempotent by request id');
select throws_ok($$select public.portal_payment_submit(pg_temp.id('s2'),60,'transfer',pg_temp.apps('i2',60),pg_temp.day(),'209-deny-legacy-transfer')$$,'22023','transfer payments must be notified with portal_transfer_claim_submit','legacy transfer through the cash RPC is rejected');
set local role authenticated;
select is((select note from public.portal_my_sale_submissions(pg_temp.id('s2'))),null,'transfer notice carries no collector note and no payer data');
select is((select pending_amount from public.portal_my_sale_installments(pg_temp.id('s2'))),60::numeric,'open claim pending');
select is((select submitted_amount from public.portal_my_sale_reserved(pg_temp.id('s2'))),60::numeric,'form reserves open claim');
select throws_ok($$select public.portal_payment_submit(pg_temp.id('s2'),41,'cash',pg_temp.apps('i2',41),pg_temp.day(),'209-deny-claim-over')$$,'23514',null,'open claims reduce cash open balance');
insert into ids values('pending',public.portal_sale_submit(pg_temp.id('c'),pg_temp.id('free1'),null,'full_payment',p_request_id=>'209-initial',p_new_buyer=>'{"first_name":"Pending","last_name":"Prueba","phone":"123"}',p_collect_initial=>true));
insert into ids values('pending-transfer',public.portal_sale_submit(pg_temp.id('c'),pg_temp.id('free2'),null,'full_payment',p_request_id=>'209-initial-transfer',p_new_buyer=>'{"first_name":"Transfer","last_name":"Prueba","phone":"321"}'));
reset role;
insert into ids select 'initial-cash',m.id from public.received_movements m join public.movement_allocations a on a.movement_id=m.id where a.sale_id=pg_temp.id('pending');
select is((select status from public.sales where id=pg_temp.id('pending')),'pending','initial payment leaves sale pending');
select is((select status from public.received_movements where id=pg_temp.id('initial-cash')),'identified','initial pending sale has cash movement');
select pg_temp.legacy_initial_claim('pending-transfer','209-initial-transfer');
select is((select count(*)::int from public.movement_claims where sale_id=pg_temp.id('pending-transfer')),1,'legacy initial transfer claim exists on the pending sale');
select pg_temp.act(2); set local role authenticated;
select throws_ok($$select public.movement_confirm(pg_temp.id('initial-cash'),'209-deny-pending-confirm')$$,'42501',null,'treasurer cannot confirm pending sale without sale.create');
reset role;
select is((select status from public.sales where id=pg_temp.id('pending')),'pending','denial preserves pending sale');
select is((select count(*)::int from public.payments where received_movement_id=pg_temp.id('initial-cash')),0,'denial creates no payment');
select is((select count(*)::int from public.audit_log where request_id='209-deny-pending-confirm'),0,'denial creates no audit');
select pg_temp.act(1); set local role authenticated;
select is((select payment_count from public.dashboard_submitted_payments(pg_temp.id('c')) where collector_id=pg_temp.id('ca')),2::bigint,'SAN179 queue includes pending-sale cash and active cash');
select lives_ok($$select public.movement_confirm(pg_temp.id('initial-cash'),'209-initial-confirm')$$,'admin confirms cash and pending sale atomically');
select is((select collector_id from public.movement_cash_in_custody(pg_temp.id('c'),pg_temp.id('cb'))),pg_temp.id('cb'),'staff can filter other collector');
select is((select count(*)::int from public.movement_cash_in_custody(pg_temp.id('c'))),3,'staff sees both collectors');
select lives_ok($$select public.movement_confirm(pg_temp.id('cash'),'209-confirm')$$,'confirm portal cash');
reset role;
select is((select payment_date from public.payments where id=pg_temp.pay('cash')),pg_temp.day()-2,'confirmed cash preserves declared day');
select is((select counts_from_date from public.payments where id=pg_temp.pay('cash')),pg_temp.day(),'cash eligibility starts at registration');
insert into public.draws(id,campaign_id,draw_type,name,draw_date,payment_cutoff_at,required_installment_number,created_by)
values(pg_temp.id('draw'),pg_temp.id('c'),'monthly','SAN209 cutoff',pg_temp.day(),(pg_temp.day()-1)+time '23:59:59',1,'b2090000-0000-0000-0000-000000000001');
select pg_temp.act(1); set local role authenticated;
insert into ids values('roster-before',public.draw_generate_roster(pg_temp.id('draw'),'209-roster-before'));
select is((select eligible from public.draw_roster_entries where draw_roster_id=pg_temp.id('roster-before') and bond_id=pg_temp.id('b1')),false,'late cash outside generated roster cutoff');
select pg_temp.act(3);
select throws_ok($$select public.payment_override_eligibility_date(pg_temp.pay('cash'),pg_temp.day()-2,'Reason','209-deny-operator')$$,'42501',null,'operator cannot override');
select pg_temp.act(1);
select throws_ok($$select public.payment_override_eligibility_date(pg_temp.pay('cash'),pg_temp.day()-2,' ','209-deny-reason')$$,'22023',null,'reason required');
select throws_ok($$select public.payment_override_eligibility_date(pg_temp.pay('cash'),pg_temp.day()-2,repeat('😀',1001),'209-deny-long')$$,'22023',null,'reason limited to code points');
select throws_ok($$select public.payment_override_eligibility_date(pg_temp.pay('cash'),pg_temp.day()-3,'Reason','209-deny-low')$$,'22023',null,'cannot predate declared day');
select throws_ok($$select public.payment_override_eligibility_date(pg_temp.pay('cash'),pg_temp.day()+1,'Reason','209-deny-high')$$,'22023',null,'cannot postdate registration');
select is((public.payment_override_eligibility_date(pg_temp.pay('cash'),pg_temp.day()-2,'  Late registration  ','209-override')->'stale_draw_ids'),jsonb_build_array(pg_temp.id('draw')),'generated roster warning identifies affected draw');
select is(public.payment_override_eligibility_date(pg_temp.pay('cash'),pg_temp.day()-2,'Late registration','209-override')->>'counts_from_date',(pg_temp.day()-2)::text,'override replay');
insert into ids values('roster-after',public.draw_generate_roster(pg_temp.id('draw'),'209-roster-after'));
select is((select eligible from public.draw_roster_entries where draw_roster_id=pg_temp.id('roster-after') and bond_id=pg_temp.id('b1')),true,'override moves bond inside regenerated roster');
select public.draw_freeze_roster(pg_temp.id('draw'),'209-freeze','SAN-178: motivo de prueba');
select throws_ok($$select public.payment_override_eligibility_date(pg_temp.pay('cash'),pg_temp.day(),'Reason','209-deny-frozen')$$,'55000',null,'frozen affected roster refuses override');
select is((select old_date::text||'/'||new_date::text||'/'||reason from public.payment_eligibility_date_changes(pg_temp.id('c')) where payment_id=pg_temp.pay('cash')),pg_temp.day()::text||'/'||(pg_temp.day()-2)::text||'/Late registration','report reads real audit fields');
reset role;
select is((select count(*)::int from public.audit_log where action='payment.override_eligibility_date' and request_id='209-override'),1,'override audit idempotent');
select is((select counts_from_date_overridden from public.payments where id=pg_temp.pay('cash')),true,'guard override flag persisted');
select is((select count(*)::int from public.audit_log where request_id like '209-deny-%'),0,'all override denials audit-free');
select is((select counts_from_date from public.payments where id=pg_temp.pay('cash')),pg_temp.day()-2,'frozen denial leaves payment unchanged');

-- Transfer confirmation uses payment_date, even when registered later than cutoff.
insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision)
values('manual','209-cutoff-transfer','transfer',100,(pg_temp.day()-2)::timestamp,'date_only');
insert into ids select 'transfer-movement',id from public.received_movements where source='manual' and source_ref='209-cutoff-transfer';
select pg_temp.act(1); set local role authenticated;
select public.movement_allocate(pg_temp.id('transfer-movement'),pg_temp.id('s3'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i3'),'amount',100)),'209-transfer-allocate');
select public.movement_confirm(pg_temp.id('transfer-movement'),'209-transfer-confirm');
reset role;
select is((select counts_from_date from public.payments where id=pg_temp.pay('transfer-movement')),pg_temp.day()-2,'transfer counts from payment day');
insert into public.draws(id,campaign_id,draw_type,name,draw_date,payment_cutoff_at,required_installment_number,created_by)
values(pg_temp.id('frozen'),pg_temp.id('c'),'monthly','SAN209 transfer cutoff',pg_temp.day(),(pg_temp.day()-1)+time '23:59:59',1,'b2090000-0000-0000-0000-000000000001');
select pg_temp.act(1); set local role authenticated;
insert into ids values('roster-transfer',public.draw_generate_roster(pg_temp.id('frozen'),'209-roster-transfer'));
select is((select eligible from public.draw_roster_entries where draw_roster_id=pg_temp.id('roster-transfer') and bond_id=pg_temp.id('b3')),true,'transfer payment_date decides draw cutoff');

-- Settlement parity and rejection preserve legacy drafts as well.
insert into ids values('settlement',public.settlement_open(pg_temp.id('c'),pg_temp.id('ca'),'209-open'));
select public.settlement_attach_confirmed_payments(pg_temp.id('settlement'),array[pg_temp.pay('cash')],'209-attach');
select pg_temp.act(4);
insert into ids values('reject',public.portal_payment_submit(pg_temp.id('s4'),100,'cash',pg_temp.apps('i4'),pg_temp.day(),'209-to-reject'));
select is((select status from public.portal_my_sale_submissions(pg_temp.id('s1'))),'pending_in_settlement','attached cash is En rendición');
select pg_temp.act(1);
select throws_ok($$select public.settlement_close(pg_temp.id('settlement'),'209-deny-close')$$,'FF156',null,'unconfirmed declared cash blocks close');
select pg_temp.act(3);
select throws_ok($$select public.movement_dispose(pg_temp.id('reject'),'not_applicable',null,'No entregado',null,'209-deny-reject')$$,'42501',null,'operator cannot reject declared cash');
select pg_temp.act(1);
select lives_ok($$select public.movement_dispose(pg_temp.id('reject'),'not_applicable',null,'No entregado',null,'209-reject')$$,'treasury rejects declaration through disposition');
select lives_ok($$select public.movement_dispose(pg_temp.id('reject'),'not_applicable',null,'No entregado',null,'209-reject')$$,'rejection replay');
select lives_ok($$select public.settlement_close(pg_temp.id('settlement'),'209-close')$$,'close succeeds after rejection');
select pg_temp.act(4);
select is((select status from public.portal_my_sale_submissions(pg_temp.id('s4'))),'annulled','rejected cash maps to Rechazado');
select is((select rejection_reason from public.portal_my_sale_submissions(pg_temp.id('s4'))),'No entregado','collector sees rejection reason');
select is((select count(*)::int from public.portal_my_cash_in_custody() where movement_id=pg_temp.id('reject')),0,'rejected cash leaves custody');
select is((select status from public.portal_my_sale_submissions(pg_temp.id('s1'))),'confirmed','rendered cash maps to Confirmado');
-- Santi (#236): once the settlement is closed only admin overrides the eligibility date.
select pg_temp.act(2);
select throws_ok($$select public.payment_override_eligibility_date(pg_temp.pay('cash'),pg_temp.day()-2,'Cerrada','209-deny-closed-override')$$,'42501',null,'treasurer cannot override cash in a closed settlement');
select pg_temp.act(1);
select is(public.payment_override_eligibility_date(pg_temp.pay('cash'),pg_temp.day()-2,'Cerrada','209-closed-override')->>'counts_from_date',(pg_temp.day()-2)::text,'admin overrides cash in a closed settlement');
select pg_temp.act(4);
reset role;
select is((select count(*)::int from public.movement_allocations where movement_id=pg_temp.id('reject') and kind='installment' and status='released'),1,'rejection releases reservation');
select is((select count(*)::int from public.audit_log where request_id='209-deny-reject'),0,'rejection denial writes no audit');
select is((select count(*)::int from public.audit_log where request_id='209-reject' and action='movement.not_applicable'),1,'rejection audited once');
-- A cash declaration whose proposal was released is still unresolved cash: it blocks the close and stays queued.
select pg_temp.act(4); set local role authenticated;
insert into ids values('released',public.portal_payment_submit(pg_temp.id('s5'),100,'cash',pg_temp.apps('i5'),pg_temp.day(),'209-released'));
insert into ids values('settled',public.portal_payment_submit(pg_temp.id('s6'),100,'cash',pg_temp.apps('i6'),pg_temp.day(),'209-settled'));
select pg_temp.act(1);
select public.movement_confirm(pg_temp.id('settled'),'209-settled-confirm');
select public.movement_allocation_release((select id from public.movement_allocations where movement_id=pg_temp.id('released') and status='proposed'),'Mal cargado','209-release');
insert into ids values('settlement2',public.settlement_open(pg_temp.id('c'),pg_temp.id('ca'),'209-open-2'));
select public.settlement_attach_confirmed_payments(pg_temp.id('settlement2'),array[pg_temp.pay('settled')],'209-attach-2');
select is((select status from public.received_movements where id=pg_temp.id('released')),'unidentified','released declaration is unidentified');
select throws_ok($$select public.settlement_close(pg_temp.id('settlement2'),'209-deny-close-released')$$,'FF156',null,'released cash declaration still blocks close');
select is((select total_amount from public.dashboard_submitted_payments(pg_temp.id('c')) where collector_id=pg_temp.id('ca')),100::numeric,'released cash declaration stays in the submitted queue');
select lives_ok($$select public.movement_dispose(pg_temp.id('released'),'not_applicable',null,'No entregado',null,'209-dispose-released')$$,'treasury disposes the released declaration');
select lives_ok($$select public.settlement_close(pg_temp.id('settlement2'),'209-close-2')$$,'close succeeds after disposing the released declaration');
-- Released allocations never add up: a wrong proposal is released and the same cash is allocated again.
select pg_temp.act(4);
insert into ids values('realloc',public.portal_payment_submit(pg_temp.id('s7'),100,'cash',pg_temp.apps('i7'),pg_temp.day(),'209-realloc'));
select pg_temp.act(1);
select public.movement_allocation_release((select id from public.movement_allocations where movement_id=pg_temp.id('realloc') and status='proposed'),'Mal cargado','209-realloc-release');
select public.movement_allocate(pg_temp.id('realloc'),pg_temp.id('s7'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i7'),'amount',100)),'209-realloc-allocate');
select pg_temp.act(4);
select is((select amount from public.portal_my_sale_submissions(pg_temp.id('s7'))),100::numeric,'released and reassigned cash counts once');
select is((select installment_numbers from public.portal_my_sale_submissions(pg_temp.id('s7'))),array[1],'one row per declaration with its live installments');
select is((select bond_numbers from public.portal_my_cash_in_custody() where movement_id=pg_temp.id('realloc')),array[70],'custody bond numbers come from live allocations');
select pg_temp.act(1);
select public.movement_allocation_release((select id from public.movement_allocations where movement_id=pg_temp.id('realloc') and status='proposed'),'Otro bono','209-realloc-release-2');
select pg_temp.act(4);
select is((select amount::text||'/'||status from public.portal_my_sale_submissions(pg_temp.id('s7'))),'100.00/draft','a fully released declaration stays listed with its gross amount');
select is((select bond_numbers from public.portal_my_cash_in_custody() where movement_id=pg_temp.id('realloc')),'{}'::integer[],'released bond numbers leave custody');
reset role;
-- Owner-only historical fixture, public callers cannot provide registered_at.
insert into public.received_movements(campaign_id,source,source_ref,method,gross_amount,paid_at,registered_at,paid_at_precision,collector_id,custody)
values(pg_temp.id('c'),'collector_cash','209-old','cash',10,now()-interval '40 days',now()-interval '31 days','date_only',pg_temp.id('ca'),'collector');
select pg_temp.act(1); set local role authenticated;
select is((select overdue from public.movement_cash_in_custody(pg_temp.id('c')) where movement_id=(select id from public.received_movements where source_ref='209-old')),true,'admin flags cash held over 30 BA days');
select pg_temp.act(4);
select is((select days_held from public.portal_my_cash_in_custody() where days_held>30),31,'ageing uses registration BA day');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision) values('collector_cash','209-direct','cash',1,now(),'instant')$$,'42501',null,'direct movement insert blocked');
select throws_ok($$update public.received_movements set registered_at=now() where id=pg_temp.id('cash')$$,'42501',null,'direct movement update blocked');
select throws_ok($$insert into public.movement_allocations(movement_id,kind,amount,status,method) values(pg_temp.id('cash'),'not_applicable',1,'proposed','manual')$$,'42501',null,'direct allocation insert blocked');
reset role;
-- The independent initial-cash fixture permits a treasurer override with a code-point limit.
select pg_temp.act(2); set local role authenticated;
select lives_ok($$select public.payment_override_eligibility_date(pg_temp.pay('initial-cash'),pg_temp.day(),repeat('😀',1000),'209-treasurer-override')$$,'treasurer may override with 1000 Unicode code points');
select throws_ok($$select public.payment_override_eligibility_date(gen_random_uuid(),pg_temp.day(),'Missing','209-deny-missing')$$,'P0002',null,'unknown payment fails closed');
select throws_ok($$select public.payment_override_eligibility_date(pg_temp.pay('transfer-movement'),pg_temp.day()-2,'Transfer','209-deny-transfer-override')$$,'55000',null,'transfer cannot receive cash override');
select pg_temp.act(4);
insert into ids values('reject-pending',public.portal_sale_submit(pg_temp.id('c'),pg_temp.id('free3'),null,'full_payment',p_request_id=>'209-reject-pending',p_new_buyer=>'{"first_name":"Reject pending","last_name":"Prueba","phone":"123"}',p_collect_initial=>true));
-- Santi (#236): whoever may reject the sale (sale.create) rejects it with its declared cash, without movement.reject.
select pg_temp.act(3);
select lives_ok($$select public.sale_reject_collector_submission(pg_temp.id('reject-pending'),'No recibido','209-sale-reject-cash')$$,'sale.create rejects a pending sale and its declared cash atomically');
reset role;
select is((select status from public.sales where id=pg_temp.id('reject-pending')),'rejected','operator rejection rejects the pending sale');
select is((select distinct m.status from public.received_movements m join public.movement_allocations a on a.movement_id=m.id
  where a.sale_id=pg_temp.id('reject-pending') and a.kind='installment'),'not_applicable','declared cash is discarded with the sale');
select is((select count(*)::int from public.audit_log where request_id='209-sale-reject-cash' and action='movement.not_applicable'),1,'internal cash discard keeps its audit');
select is((select count(*)::int from public.audit_log where request_id in ('209-deny-missing','209-deny-transfer-override')),0,'new denials audit-free');
set local role authenticated;
select pg_temp.act(4);
select ok(not exists (select 1 from public.portal_my_cash_in_custody() c where to_jsonb(c) ?| array['payer_account_id','buyer_id','payer','buyer_name','phone','address']),'cash custody contract contains no payer or buyer data');
reset role;
insert into public.received_movements(campaign_id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,collector_id,custody)
values(pg_temp.id('c'),'legacy','209-legacy-custody','cash',1,now(),'instant',pg_temp.id('ca'),'collector');
select pg_temp.act(4); set local role authenticated;
select is((select count(*)::int from public.portal_my_cash_in_custody() where campaign_id=pg_temp.id('c') and amount=1),1,'custody includes own legacy cash, regardless of source');
reset role;
-- Rejecting a pending sale also withdraws a transfer claim that already matched, releasing its proposals.
insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision)
values('manual','209-matched-transfer','transfer',100,pg_temp.day()::timestamp,'date_only');
insert into ids select 'matched-movement',id from public.received_movements where source='manual' and source_ref='209-matched-transfer';
select public.movement_claims_match_open(pg_temp.id('matched-movement'),'209-match');
select is((select status from public.movement_claims where sale_id=pg_temp.id('pending-transfer')),'matched','initial transfer claim matched');
select is((select count(*)::int from public.movement_allocations where movement_id=pg_temp.id('matched-movement') and status='proposed'),1,'matched claim proposes its allocation');
select pg_temp.act(1); set local role authenticated;
select lives_ok($$select public.sale_reject_collector_submission(pg_temp.id('pending-transfer'),'Transferencia ajena','209-sale-reject-matched')$$,'admin rejects a pending sale with a matched claim');
reset role;
select is((select status from public.movement_claims where sale_id=pg_temp.id('pending-transfer')),'withdrawn','matched claim withdrawn with the sale');
select is((select count(*)::int from public.movement_allocations where movement_id=pg_temp.id('matched-movement') and status='proposed'),0,'matched proposals released');
select is((select status from public.received_movements where id=pg_temp.id('matched-movement')),'unidentified','bank movement returns to unidentified');
select is((select count(*)::int from public.audit_log where request_id='209-sale-reject-matched' and action='movement_claim.withdraw'),1,'claim withdrawal audited');
-- A claim in conflict is withdrawn the same way.
select pg_temp.act(4); set local role authenticated;
insert into ids values('pending-conflict',public.portal_sale_submit(pg_temp.id('c'),pg_temp.id('free4'),null,'full_payment',p_request_id=>'209-initial-conflict',p_new_buyer=>'{"first_name":"Conflict","last_name":"Prueba","phone":"322"}'));
reset role;
select pg_temp.legacy_initial_claim('pending-conflict','209-initial-conflict');
insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision)
values('manual','209-conflict-transfer','transfer',100,pg_temp.day()::timestamp,'date_only');
-- The claim may have matched the bank movement left unidentified above; either way it ends in conflict.
update public.movement_claims set status='conflict',match_note='conflict',match_kind=coalesce(match_kind,'amount_window'),matched_at=coalesce(matched_at,now()),
  movement_id=coalesce(movement_id,(select id from public.received_movements where source='manual' and source_ref='209-conflict-transfer'))
  where sale_id=pg_temp.id('pending-conflict');
select pg_temp.act(1); set local role authenticated;
select lives_ok($$select public.sale_reject_collector_submission(pg_temp.id('pending-conflict'),'Transferencia ajena','209-sale-reject-conflict')$$,'admin rejects a pending sale with a claim in conflict');
reset role;
select is((select status from public.movement_claims where sale_id=pg_temp.id('pending-conflict')),'withdrawn','conflict claim withdrawn with the sale');
select is((select count(*)::int from public.audit_log where request_id='209-sale-reject-conflict' and action='movement_claim.withdraw'),1,'conflict claim withdrawal audited');
select is(public.movement_cash_overdue_days(),30,'cash overdue threshold is the private 30-day constant');
select ok(not has_table_privilege('service_role','public.received_movements','INSERT'),'service role cannot write cash');
select ok(not has_table_privilege('authenticated','public.payments','UPDATE'),'direct eligibility update blocked');
select ok(has_function_privilege('authenticated',f,'EXECUTE') and not has_function_privilege('anon',f,'EXECUTE') and not has_function_privilege('service_role',f,'EXECUTE'),'RPC grant: '||f)
from unnest(array['public.payment_override_eligibility_date(uuid,date,text,text)','public.payment_eligibility_date_changes(uuid)','public.portal_my_cash_in_custody()','public.movement_cash_in_custody(uuid,uuid)'])f;
select ok(not has_function_privilege('authenticated',f,'EXECUTE') and not has_function_privilege('anon',f,'EXECUTE') and not has_function_privilege('service_role',f,'EXECUTE'),'internal grant: '||f)
from unnest(array['public.portal_installment_claimed(uuid)','public.portal_installment_pending(uuid,boolean)','public.portal_cash_status(uuid,uuid)','public.movement_cash_overdue_days()','public.movement_cash_custody_rows()'])f;
select * from finish();
rollback;
