begin;
select plan(62);
set local time zone 'America/Argentina/Buenos_Aires';
insert into auth.users(id,email) select ('a2110000-0000-0000-0000-00000000000'||n)::uuid,'san211-'||n||'@example.com' from generate_series(1,4)n;
insert into public.profiles(id,auth_user_id,full_name,email,status)
select ('b2110000-0000-0000-0000-00000000000'||n)::uuid,('a2110000-0000-0000-0000-00000000000'||n)::uuid,'Corr '||n,'san211-'||n||'@example.com','active' from generate_series(1,4)n;
insert into public.user_roles(user_id,role_id) select ('b2110000-0000-0000-0000-00000000000'||v.n)::uuid,r.id
from (values(1,'admin'),(2,'treasurer'),(3,'operator'),(4,'collector'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['c','ca','buyer','d1','d2','prize','win','award','revert-role']);
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
create function pg_temp.day() returns date language sql stable as $$select (now() at time zone 'America/Argentina/Buenos_Aires')::date$$;
create function pg_temp.act(int) returns void language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2110000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
create function pg_temp.pay(text) returns uuid language sql stable security definer as $$select id from public.payments where received_movement_id=pg_temp.id($1) and status='confirmed' order by created_at desc,id limit 1$$;
create function pg_temp.apps(text) returns jsonb language sql stable as $$select jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id($1),'amount_applied',100))$$;
create function pg_temp.transfer(k text,s text) returns void language plpgsql as $$
begin
  insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision)
  values('manual','211-'||k,'transfer',100,pg_temp.day()::timestamp,'date_only');
  insert into ids select k,id from public.received_movements where source='manual' and source_ref='211-'||k;
  perform pg_temp.act(1);
  perform public.movement_allocate(pg_temp.id(k),pg_temp.id(s),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i'||substr(s,2)),'amount',100)),'211-alloc-'||k);
end $$;
grant select,insert on ids to authenticated;
grant execute on function pg_temp.id(text),pg_temp.day(),pg_temp.act(int),pg_temp.pay(text),pg_temp.apps(text) to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at)
values(pg_temp.id('c'),'SAN211 corrections',100,1,100,'base_number',pg_temp.day()-100,pg_temp.day()+365);
update public.campaigns set status='active' where id=pg_temp.id('c');
insert into public.collectors(id,display_name,user_profile_id) values(pg_temp.id('ca'),'Corr A','b2110000-0000-0000-0000-000000000004');
insert into public.buyers(id,type,first_name,phone,address) values(pg_temp.id('buyer'),'individual','Corr buyer','123','Private');
create function pg_temp.fixture(n int) returns void language plpgsql as $$
declare b uuid; s uuid; pp uuid; i uuid;
begin
  insert into public.bonds(campaign_id,kind,origin,commercial_unit_count,total_value) values(pg_temp.id('c'),'simple','printed',1,100) returning id into b;
  insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),b,n*10,'base');
  update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('ca') where id=b;
  update public.bonds set commercial_status='sold',current_buyer_id=pg_temp.id('buyer') where id=b;
  insert into public.sales(campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,sold_at,created_by)
  values(pg_temp.id('c'),b,pg_temp.id('buyer'),pg_temp.id('ca'),'installments',100,pg_temp.day()-40,'b2110000-0000-0000-0000-000000000001') returning id into s;
  insert into public.payment_plans(sale_id,installment_count,total_amount) values(s,1,100) returning id into pp;
  insert into public.installments(payment_plan_id,installment_number,due_date,amount) values(pp,1,pg_temp.day()-2,100) returning id into i;
  insert into ids values('s'||n,s),('i'||n,i),('b'||n,b);
end $$;
select pg_temp.fixture(n) from generate_series(1,9)n;

-- m1 -> s1, confirmed and counted by a generated roster (d1) and by a frozen roster with an award (d2).
select pg_temp.transfer('m1','s1');
set local role authenticated;
select public.movement_confirm(pg_temp.id('m1'),'211-confirm-m1');
reset role;
insert into public.draws(id,campaign_id,draw_type,name,draw_date,payment_cutoff_at,required_installment_number,created_by)
select pg_temp.id(k),pg_temp.id('c'),'monthly','SAN211 '||k,pg_temp.day()+6,(pg_temp.day()+5)+time '23:59:59',1,'b2110000-0000-0000-0000-000000000001'
from unnest(array['d1','d2'])k;
select pg_temp.act(1); set local role authenticated;
insert into ids values('r1',public.draw_generate_roster(pg_temp.id('d1'),'211-roster-1'));
insert into ids values('r2',public.draw_generate_roster(pg_temp.id('d2'),'211-roster-2'));
select public.draw_freeze_roster(pg_temp.id('d2'),'211-freeze-2');
reset role;
insert into public.prizes(id,draw_id,name,position,created_by) values(pg_temp.id('prize'),pg_temp.id('d2'),'Primer premio',1,'b2110000-0000-0000-0000-000000000001');
insert into public.winning_numbers(id,draw_id,prize_id,number_value,matched_roster_entry_id,result_status,loaded_by,created_by)
select pg_temp.id('win'),pg_temp.id('d2'),pg_temp.id('prize'),10,e.id,'eligible_winner','b2110000-0000-0000-0000-000000000001','b2110000-0000-0000-0000-000000000001'
from public.draw_roster_entries e where e.draw_roster_id=pg_temp.id('r2') and e.bond_id=pg_temp.id('b1');
insert into public.prize_awards(id,prize_id,winning_number_id,bond_id,buyer_id,collector_id,created_by)
values(pg_temp.id('award'),pg_temp.id('prize'),pg_temp.id('win'),pg_temp.id('b1'),pg_temp.id('buyer'),pg_temp.id('ca'),'b2110000-0000-0000-0000-000000000001');
update public.prizes set status='awarded' where id=pg_temp.id('prize');

select pg_temp.act(3); set local role authenticated;
select throws_ok($$select public.payment_correction_impact(pg_temp.pay('m1'))$$,'42501',null,'operator cannot preview a correction');
select throws_ok($$select public.movement_revert_impact(pg_temp.id('m1'))$$,'42501',null,'operator cannot preview a reversal');
select pg_temp.act(2);
select throws_ok($$select public.payment_correction_impact(gen_random_uuid())$$,'P0002',null,'unknown payment impact fails closed');
select is(jsonb_array_length(public.payment_correction_impact(pg_temp.pay('m1'))),2,'impact lists both rosters that counted the payment');
select is((select x->>'action' from jsonb_array_elements(public.payment_correction_impact(pg_temp.pay('m1'))) x where (x->>'draw_id')::uuid=pg_temp.id('d1')),'regenerate','generated roster must be regenerated');
select is((select x->>'action' from jsonb_array_elements(public.payment_correction_impact(pg_temp.pay('m1'))) x where (x->>'draw_id')::uuid=pg_temp.id('d2')),'review_prize','frozen roster with a live award needs a decision');
select is((select count(*)::int from jsonb_array_elements(public.payment_correction_impact(pg_temp.pay('m1'),pg_temp.id('s2'))) x where x->>'side'='destination' and not (x->>'eligible')::boolean),2,'reassociation preview lists the excluded destination bond in both rosters');
select throws_ok($$select public.payment_correction_impact(pg_temp.pay('m1'),gen_random_uuid())$$,'P0002',null,'unknown destination sale fails closed');
select is((select x->'awards'->0->>'prize_name' from jsonb_array_elements(public.movement_revert_impact(pg_temp.id('m1'))) x where (x->>'draw_id')::uuid=pg_temp.id('d2')),'Primer premio','impact names the prize');
-- Annul of an unsettled confirmed payment: no ledger compensation, the allocation is released.
insert into ids values('p1',pg_temp.pay('m1'));
select lives_ok($$select public.payment_annul(pg_temp.id('p1'),'Banco equivocado','211-annul-p1')$$,'treasurer annuls an unsettled movement payment');
reset role;
select is((select status from public.payments where id=pg_temp.id('p1')),'annulled','payment annulled');
select is((select count(*)::int from public.collector_ledger_entries where payment_id=pg_temp.id('p1')),0,'unsettled payment compensates nothing');
select is((select status from public.movement_allocations where payment_id=pg_temp.id('p1')),'released','applied allocation released');
select is((select status from public.received_movements where id=pg_temp.id('m1')),'unidentified','money returns to the inbox');
select is((select status from public.installments where id=pg_temp.id('i1')),'pending','installment pending again');
select is((select (new_value->'new_value'->'payment'->>'received_movement_id')::uuid from public.audit_log where request_id='211-annul-p1' and action='payment.annul'),pg_temp.id('m1'),'correction audit names the movement');
select is((select jsonb_array_length(new_value->'new_value'->'released_allocations') from public.audit_log where request_id='211-annul-p1' and action='payment.annul'),1,'correction audit lists the released allocation');
select is((select jsonb_array_length(new_value->'generated_compensatory_movements') from public.audit_log where request_id='211-annul-p1' and action='payment.annul'),0,'audit has no compensating movements');
select is((select eligible from public.draw_roster_entries where draw_roster_id=pg_temp.id('r2') and bond_id=pg_temp.id('b1')),true,'frozen roster is never touched');
select is((select status from public.prize_awards where id=pg_temp.id('award')),'awarded','award is not changed automatically');

-- Reassociation of a transfer movement payment re-points the allocation and copies the movement facts.
select pg_temp.transfer('m2','s2');
set local role authenticated;
select public.movement_confirm(pg_temp.id('m2'),'211-confirm-m2');
insert into ids values('p2',pg_temp.pay('m2'));
insert into ids values('r2p',public.payment_reassociate_transfer(pg_temp.id('p2'),pg_temp.id('s3'),pg_temp.apps('i3'),'Bono equivocado','211-reassoc-p2'));
reset role;
select is((select status from public.payments where id=pg_temp.id('p2')),'adjusted','original adjusted');
select is((select (sale_id,payment_method,received_movement_id,status) from public.payments where id=pg_temp.id('r2p')),(pg_temp.id('s3'),'transfer'::text,pg_temp.id('m2'),'confirmed'::text),'replacement on the right sale and movement');
select ok((select (n.paid_at,n.confirmed_at,n.confirmed_by,n.counts_from_date,n.payment_date) is not distinct from (o.paid_at,o.confirmed_at,o.confirmed_by,o.counts_from_date,o.payment_date)
  from public.payments n join public.payments o on o.id=n.replaces_payment_id where n.id=pg_temp.id('r2p')),'replacement copies paid, confirmed and draw dates');
select is((select status from public.movement_allocations where payment_id=pg_temp.id('p2')),'released','old allocation released');
select is((select (sale_id,installment_id,status) from public.movement_allocations where payment_id=pg_temp.id('r2p')),(pg_temp.id('s3'),pg_temp.id('i3'),'applied'::text),'new allocation applied to the replacement');
select is((select status from public.received_movements where id=pg_temp.id('m2')),'confirmed','movement stays confirmed');
select is((select count(*)::int from public.collector_ledger_entries where payment_id in (pg_temp.id('p2'),pg_temp.id('r2p'))),0,'unsettled reassociation writes no ledger');
select is((select status from public.installments where id=pg_temp.id('i2')),'pending','old installment pending');
select is((select status from public.installments where id=pg_temp.id('i3')),'paid','new installment paid');

-- Cash movement payments can be reassociated and keep their method; their method cannot be corrected.
select pg_temp.act(4); set local role authenticated;
insert into ids values('m3',public.portal_payment_submit(pg_temp.id('s4'),100,'cash',pg_temp.apps('i4'),pg_temp.day(),'211-cash'));
select pg_temp.act(1);
select public.movement_confirm(pg_temp.id('m3'),'211-confirm-m3');
insert into ids values('p3',pg_temp.pay('m3'));
select throws_ok($$select public.payment_correct_method(pg_temp.id('p3'),'transfer','Era transferencia','211-deny-method')$$,'22023',null,'movement payment method cannot be corrected');
insert into ids values('r3p',public.payment_reassociate_transfer(pg_temp.id('p3'),pg_temp.id('s5'),pg_temp.apps('i5'),'Bono equivocado','211-reassoc-p3'));
select is((select (sale_id,payment_method) from public.payments where id=pg_temp.id('r3p')),(pg_temp.id('s5'),'cash'::text),'cash reassociation keeps the cash method');
-- A destination reserved by another movement's proposal is not available.
reset role;
select pg_temp.transfer('m4','s6');
set local role authenticated;
select throws_ok($$select public.payment_reassociate_transfer(pg_temp.id('r3p'),pg_temp.id('s6'),pg_temp.apps('i6'),'Otro bono','211-deny-reserved')$$,'22023',null,'proposed allocation reserves the destination');
reset role;
-- A destination installment without room is refused, even on a sale the movement already paid (the positive case is in 113).
insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision)
values('manual','211-m7','transfer',200,pg_temp.day()::timestamp,'date_only');
insert into ids select 'm7',id from public.received_movements where source_ref='211-m7';
select pg_temp.act(1); set local role authenticated;
select public.movement_allocate(pg_temp.id('m7'),pg_temp.id(s),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id(i),'amount',100)),'211-alloc-m7-'||s)
from (values('s1','i1'),('s9','i9'))v(s,i);
select public.movement_confirm(pg_temp.id('m7'),'211-confirm-m7');
select throws_ok(format($$select public.payment_reassociate_transfer(%L,pg_temp.id('s1'),pg_temp.apps('i1'),'Duplicado','211-deny-duplicate')$$,
  (select id from public.payments where received_movement_id=pg_temp.id('m7') and sale_id=pg_temp.id('s9'))),
  '22023','invalid destination installment or insufficient remaining amount','SAN-221 (5.8): a sale the movement already paid is a valid destination; what limits it is the open balance');
reset role;
select is((select count(*)::int from public.audit_log where request_id in ('211-deny-method','211-deny-reserved','211-deny-duplicate')),0,'refused corrections write no audit');

-- Reversal (5.7).
set local role authenticated;
select public.movement_confirm(pg_temp.id('m4'),'211-confirm-m4');
insert into ids values('p4',pg_temp.pay('m4'));
select pg_temp.act(3);
select throws_ok($$select public.movement_revert(pg_temp.id('m4'),'Contracargo','211-deny-revert')$$,'42501',null,'operator cannot revert');
select pg_temp.act(1);
select throws_ok($$select public.movement_revert(pg_temp.id('m4'),'  ','211-blank-revert')$$,'22023',null,'reversal needs a reason');
select throws_ok($$select public.movement_revert(gen_random_uuid(),'Contracargo','211-missing-revert')$$,'P0002',null,'unknown movement fails closed');
select is(jsonb_array_length(public.movement_revert_impact(pg_temp.id('m4'))),0,'payment confirmed after the rosters has no impact');
select is(public.movement_revert(pg_temp.id('m4'),'Contracargo','211-revert-m4')->>'status','reverted','movement reverted');
select is(public.movement_revert(pg_temp.id('m4'),'Contracargo','211-revert-m4')->>'status','reverted','reversal replay returns the stored result');
select throws_ok($$select public.movement_revert(pg_temp.id('m4'),'Otra vez','211-revert-again')$$,'22023',null,'a reverted movement cannot be reverted again');
reset role;
select is((select status from public.payments where id=pg_temp.id('p4')),'annulled','reversal annuls the payment');
select is((select count(*)::int from public.audit_log where request_id='211-revert-m4' and action='payment.annul'),1,'reversal uses the audited correction path once');
select is((select count(*)::int from public.audit_log where request_id='211-revert-m4' and action='movement.revert'),1,'reversal audited once');
select ok((select reversed_at is not null and reversed_by='b2110000-0000-0000-0000-000000000001' and reversal_reason='Contracargo' from public.received_movements where id=pg_temp.id('m4')),'reversal facts recorded');
select is((select status from public.installments where id=pg_temp.id('i6')),'pending','reverted installment pending');
-- A movement with only a proposal is reverted by releasing it; a generated roster that counted it is reported stale.
select pg_temp.transfer('m5','s7');
set local role authenticated;
select is(public.movement_revert(pg_temp.id('m5'),'Rebotada','211-revert-m5')->>'status','reverted','unconfirmed movement reverted');
reset role;
select is((select status from public.movement_allocations where movement_id=pg_temp.id('m5')),'released','its proposal is released');
-- Reverting a reassociated movement reports the generated roster of its new bond when it counted.
select pg_temp.act(1); set local role authenticated;
select public.draw_generate_roster(pg_temp.id('d1'),'211-roster-1b');
select is((select jsonb_array_length(public.movement_revert(pg_temp.id('m2'),'Contracargo','211-revert-m2')->'stale_draw_ids')),1,'reversal returns the stale generated roster');
reset role;
select is((select status from public.payments where id=pg_temp.id('r2p')),'annulled','replacement annulled by the reversal');
-- A replacement inherits its root's times (Santi #237): s9 -> s2 -> s9 after a generated roster still lists the roster.
select pg_temp.act(1); set local role authenticated;
select public.draw_generate_roster(pg_temp.id('d1'),'211-roster-1c');
insert into ids values('m7-s9-a',public.payment_reassociate_transfer((select id from public.payments where received_movement_id=pg_temp.id('m7') and sale_id=pg_temp.id('s9') and status='confirmed'),
  pg_temp.id('s2'),pg_temp.apps('i2'),'Bono equivocado','211-chain-1'));
insert into ids values('m7-s9-b',public.payment_reassociate_transfer(pg_temp.id('m7-s9-a'),pg_temp.id('s9'),pg_temp.apps('i9'),'Era el primero','211-chain-2'));
select is((select count(*)::int from jsonb_array_elements(public.payment_correction_impact(pg_temp.id('m7-s9-b'))) x
  where (x->>'draw_id')::uuid=pg_temp.id('d1') and x->>'side'='source'),1,'a replacement created after the roster is listed through its root payment');
reset role;
-- Any status can be reverted (Santi #237): a returned movement releases its disposition.
insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision)
values('manual','211-m8','transfer',100,pg_temp.day()::timestamp,'date_only'),('manual','211-m9','transfer',100,pg_temp.day()::timestamp,'date_only');
insert into ids select substr(source_ref,5),id from public.received_movements where source_ref in ('211-m8','211-m9');
select pg_temp.act(1); set local role authenticated;
select public.movement_dispose(pg_temp.id('m8'),'return',null,'Pago ajeno','TRF-1','211-return-m8');
select is(public.movement_revert(pg_temp.id('m8'),'Contracargo','211-revert-m8')->>'status','reverted','a returned movement can be reverted');
select is(public.movement_revert(pg_temp.id('m9'),'Rebotada','211-revert-m9')->>'status','reverted','a movement without payments can be reverted');
reset role;
select is((select count(*)::int from public.movement_allocations where movement_id=pg_temp.id('m8') and status<>'released'),0,'the reverted movement keeps no live disposition');
-- movement.revert without payment.annul is told up front when the movement has payments.
insert into public.roles(id,name,description) values(pg_temp.id('revert-role'),'san211-revert-only','Test role');
insert into public.role_permissions(role_id,permission_id) select pg_temp.id('revert-role'),id from public.permissions where code='movement.revert';
insert into auth.users(id,email) values('a2110000-0000-0000-0000-000000000005','san211-5@example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status) values('b2110000-0000-0000-0000-000000000005','a2110000-0000-0000-0000-000000000005','Corr 5','san211-5@example.com','active');
insert into public.user_roles(user_id,role_id) values('b2110000-0000-0000-0000-000000000005',pg_temp.id('revert-role'));
select pg_temp.act(5); set local role authenticated;
select throws_ok($$select public.movement_revert(pg_temp.id('m7'),'Contracargo','211-deny-no-annul')$$,'42501',
  'permission denied: reverting a movement with payments also requires payment.annul','movement.revert alone cannot annul payments');
reset role;
-- A payment attached to an open settlement must be detached first.
select pg_temp.transfer('m6','s8');
set local role authenticated;
select public.movement_confirm(pg_temp.id('m6'),'211-confirm-m6');
insert into ids values('set',public.settlement_open(pg_temp.id('c'),pg_temp.id('ca'),'211-open'));
select public.settlement_attach_confirmed_payments(pg_temp.id('set'),array[pg_temp.pay('m6')],'211-attach');
select throws_ok($$select public.movement_revert(pg_temp.id('m6'),'Contracargo','211-deny-open')$$,'55000',null,'attached payment blocks the reversal');
-- Settled cash carries a retained commission: it is annulled and registered again, never reassociated.
select public.settlement_attach_confirmed_payments(pg_temp.id('set'),array[pg_temp.id('r3p')],'211-attach-cash');
select public.settlement_close(pg_temp.id('set'),'211-close');
select throws_ok($$select public.payment_reassociate_transfer(pg_temp.id('r3p'),pg_temp.id('s2'),pg_temp.apps('i2'),'Otro bono','211-deny-settled-cash')$$,
  '22023','settled cash cannot be reassociated: annul it and register the right movement','settled cash cannot be reassociated');
reset role;
select is((select count(*)::int from public.audit_log where request_id in ('211-deny-revert','211-blank-revert','211-missing-revert','211-revert-again','211-deny-open','211-deny-settled-cash')),0,'refused reversals write no audit');
select ok(has_function_privilege('authenticated',f,'EXECUTE') and not has_function_privilege('anon',f,'EXECUTE') and not has_function_privilege('service_role',f,'EXECUTE'),'RPC grant: '||f)
from unnest(array['public.movement_revert(uuid,text,text)','public.movement_revert_impact(uuid)','public.payment_correction_impact(uuid,uuid)'])f;
select ok(not has_function_privilege('authenticated','public.payment_draw_impact(uuid[],uuid)','EXECUTE'),'impact helper is internal');
select * from finish();
rollback;
