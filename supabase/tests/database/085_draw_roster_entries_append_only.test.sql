-- SAN-192: draw_roster_entries is append-only (no UPDATE/DELETE/TRUNCATE, not even for the owner),
-- has no updated_at, and its snapshots must have the documented keys and types.
begin;
select plan(46);

insert into auth.users(id,email) values ('a8500000-0000-0000-0000-000000000001','san192@example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status)
values ('b8500000-0000-0000-0000-000000000001','a8500000-0000-0000-0000-000000000001','SAN192','san192@example.com','active');
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
create function pg_temp.id(k text) returns uuid language sql stable as $$select id from ids where k=$1$$;
insert into ids(k) select unnest(array['c','b1','b2','b3','b4','n1','n2','n3','n4','d','r','e1','e2','d2','r3','r4','e3','e4']);
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode)
values(pg_temp.id('c'),'SAN192',100,2,50,'base_number');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status)
select pg_temp.id('b'||n),pg_temp.id('c'),'simple','printed',1,100,'available' from generate_series(1,4)n;
insert into public.bond_numbers(id,campaign_id,bond_id,number_value,number_kind)
select pg_temp.id('n'||n),pg_temp.id('c'),pg_temp.id('b'||n),n,'base' from generate_series(1,4)n;
insert into public.draws(id,campaign_id,draw_type,name,draw_date,payment_cutoff_at,created_by)
values(pg_temp.id('d'),pg_temp.id('c'),'final','SAN192',current_date,now(),'b8500000-0000-0000-0000-000000000001');
insert into public.draw_rosters(id,draw_id,generated_by,created_by)
values(pg_temp.id('r'),pg_temp.id('d'),'b8500000-0000-0000-0000-000000000001','b8500000-0000-0000-0000-000000000001');

-- Valid entries pass (all values null is a legitimate "unsold" snapshot).
select lives_ok($$insert into public.draw_roster_entries(id,draw_roster_id,bond_id,bond_number_id,number_value,buyer_snapshot,collector_snapshot,eligible,created_by)
values(pg_temp.id('e1'),pg_temp.id('r'),pg_temp.id('b1'),pg_temp.id('n1'),1,
 '{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}',
 '{"id":null,"display_name":null,"user_profile_id":null}',true,'b8500000-0000-0000-0000-000000000001')$$,'null-valued snapshots are valid');
select lives_ok($$insert into public.draw_roster_entries(id,draw_roster_id,bond_id,bond_number_id,number_value,buyer_snapshot,collector_snapshot,eligible,created_by)
values(pg_temp.id('e2'),pg_temp.id('r'),pg_temp.id('b2'),pg_temp.id('n2'),2,
 jsonb_build_object('id',gen_random_uuid()::text,'first_name','Eva','last_name','Paz','business_name',null,'document_number','20-123','tax_id','27-1','extra','tolerated'),
 jsonb_build_object('id',gen_random_uuid()::text,'display_name','Ana','user_profile_id','b8500000-0000-0000-0000-000000000001'),true,'b8500000-0000-0000-0000-000000000001')$$,'full snapshots (extra keys tolerated) are valid');

-- Malformed snapshots are rejected (23514).
create function pg_temp.try_snap(buyer text, collector text) returns void language plpgsql as $$
begin
  insert into public.draw_roster_entries(draw_roster_id,bond_id,bond_number_id,number_value,buyer_snapshot,collector_snapshot,eligible,created_by)
  values(pg_temp.id('r'),pg_temp.id('b3'),pg_temp.id('n3'),3,buyer::jsonb,collector::jsonb,true,'b8500000-0000-0000-0000-000000000001');
end $$;
select throws_ok(format('select pg_temp.try_snap(%L,%L)',b,c),'23514',null,label)
from (values
 ('{}','{"id":null,"display_name":null,"user_profile_id":null}','buyer {} is invalid'),
 ('{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":null}','{"id":null,"display_name":null,"user_profile_id":null}','buyer missing tax_id'),
 ('{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":5,"tax_id":null}','{"id":null,"display_name":null,"user_profile_id":null}','buyer number instead of string'),
 ('{"id":null,"first_name":false,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}','{"id":null,"display_name":null,"user_profile_id":null}','buyer boolean value'),
 ('{"id":null,"first_name":{"a":1},"last_name":null,"business_name":null,"document_number":null,"tax_id":null}','{"id":null,"display_name":null,"user_profile_id":null}','buyer nested object value'),
 ('{"id":"not-a-uuid","first_name":null,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}','{"id":null,"display_name":null,"user_profile_id":null}','buyer id not uuid'),
 ('[]','{"id":null,"display_name":null,"user_profile_id":null}','buyer array'),
 ('{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}','{}','collector {} is invalid'),
 ('{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}','{"id":null,"display_name":null}','collector missing user_profile_id'),
 ('{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}','{"id":null,"display_name":7,"user_profile_id":null}','collector number instead of string'),
 ('{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}','{"id":"zzz","display_name":null,"user_profile_id":null}','collector id not uuid'),
 ('{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}','{"id":null,"display_name":null,"user_profile_id":"nope"}','collector user_profile_id not uuid'),
 ('{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}','null','collector json null')
) v(b,c,label);

-- No updated_at; guards exist.
select hasnt_column('public','draw_roster_entries','updated_at','updated_at is gone');
select has_trigger('public','draw_roster_entries','draw_roster_entries_forbid_update','update guard exists');
select has_trigger('public','draw_roster_entries','draw_roster_entries_forbid_delete','delete guard exists');
select has_trigger('public','draw_roster_entries','draw_roster_entries_forbid_truncate','truncate guard exists');

-- UPDATE/DELETE/TRUNCATE are refused for the owner (this session) on a generated roster...
select throws_ok($$update public.draw_roster_entries set eligible=false,ineligibility_reason='x' where id=pg_temp.id('e1')$$,'23001',null,'update refused on generated roster');
select throws_ok($$update public.draw_roster_entries set id=id where id=pg_temp.id('e1')$$,'23001',null,'even a no-op update is refused');
select throws_ok($$update public.draw_roster_entries set buyer_snapshot='{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}' where id=pg_temp.id('e1')$$,'23001',null,'snapshots cannot be rewritten');
select throws_ok($$delete from public.draw_roster_entries where id=pg_temp.id('e1')$$,'23001',null,'delete refused on generated roster');
select throws_ok($$truncate public.draw_roster_entries,public.winning_numbers,public.prize_awards,public.prize_delivery_reversals$$,'23001',null,'truncate refused');

-- ...and on a frozen one.
update public.draws set status='roster_generated' where id=pg_temp.id('d');
update public.draw_rosters set status='frozen',frozen_at=now(),frozen_by='b8500000-0000-0000-0000-000000000001' where id=pg_temp.id('r');
select throws_ok($$update public.draw_roster_entries set eligible=false,ineligibility_reason='x' where id=pg_temp.id('e1')$$,'23001',null,'update refused on frozen roster');
select throws_ok($$delete from public.draw_roster_entries where id=pg_temp.id('e1')$$,'23001',null,'delete refused on frozen roster');
select throws_ok($$insert into public.draw_roster_entries(draw_roster_id,bond_id,bond_number_id,number_value,buyer_snapshot,collector_snapshot,eligible,created_by)
values(pg_temp.id('r'),pg_temp.id('b4'),pg_temp.id('n4'),4,
 '{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}','{"id":null,"display_name":null,"user_profile_id":null}',true,'b8500000-0000-0000-0000-000000000001')$$,'55000',null,'no insert into a frozen roster');
select is((select count(*)::int from public.draw_roster_entries where draw_roster_id=pg_temp.id('r')),2,'entries are intact after all refused writes');

-- Regeneration never edits entries: the old roster becomes superseded and keeps its rows intact,
-- and the new roster gets its own new entries.
insert into public.draws(id,campaign_id,draw_type,name,draw_date,payment_cutoff_at,required_installment_number,created_by)
values(pg_temp.id('d2'),pg_temp.id('c'),'monthly','SAN192 monthly',current_date,now(),1,'b8500000-0000-0000-0000-000000000001');
insert into public.draw_rosters(id,draw_id,generated_by,created_by)
values(pg_temp.id('r3'),pg_temp.id('d2'),'b8500000-0000-0000-0000-000000000001','b8500000-0000-0000-0000-000000000001');
insert into public.draw_roster_entries(id,draw_roster_id,bond_id,bond_number_id,number_value,buyer_snapshot,collector_snapshot,eligible,created_by)
values(pg_temp.id('e3'),pg_temp.id('r3'),pg_temp.id('b1'),pg_temp.id('n1'),1,
 '{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}','{"id":null,"display_name":null,"user_profile_id":null}',true,'b8500000-0000-0000-0000-000000000001');
create temp table r3_before as select * from public.draw_roster_entries where draw_roster_id=pg_temp.id('r3');
update public.draw_rosters set status='superseded' where id=pg_temp.id('r3');
insert into public.draw_rosters(id,draw_id,generated_by,created_by)
values(pg_temp.id('r4'),pg_temp.id('d2'),'b8500000-0000-0000-0000-000000000001','b8500000-0000-0000-0000-000000000001');
insert into public.draw_roster_entries(id,draw_roster_id,bond_id,bond_number_id,number_value,buyer_snapshot,collector_snapshot,eligible,created_by)
values(pg_temp.id('e4'),pg_temp.id('r4'),pg_temp.id('b1'),pg_temp.id('n1'),1,
 '{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}','{"id":null,"display_name":null,"user_profile_id":null}',true,'b8500000-0000-0000-0000-000000000001');
select is((select status from public.draw_rosters where id=pg_temp.id('r3')),'superseded','regeneration supersedes the old roster');
select results_eq($$select * from public.draw_roster_entries where draw_roster_id=pg_temp.id('r3')$$,$$select * from r3_before$$,'superseded roster keeps its entries byte for byte');
select is((select count(*)::int from public.draw_roster_entries where draw_roster_id=pg_temp.id('r4')),1,'the new roster has its own entries');
select throws_ok($$insert into public.draw_roster_entries(draw_roster_id,bond_id,bond_number_id,number_value,buyer_snapshot,collector_snapshot,eligible,created_by)
values(pg_temp.id('r3'),pg_temp.id('b2'),pg_temp.id('n2'),2,
 '{"id":null,"first_name":null,"last_name":null,"business_name":null,"document_number":null,"tax_id":null}','{"id":null,"display_name":null,"user_profile_id":null}',true,'b8500000-0000-0000-0000-000000000001')$$,'55000',null,'no entries can be added to a superseded roster');

-- API roles hold SELECT only (explicit privileges, independent of the trigger).
select ok(not has_table_privilege(r,'public.draw_roster_entries',p),r||' has no '||p)
from unnest(array['anon','authenticated','service_role'])r cross join unnest(array['INSERT','UPDATE','DELETE','TRUNCATE'])p;
select ok(has_table_privilege('authenticated','public.draw_roster_entries','SELECT'),'authenticated keeps SELECT');
select ok(not has_function_privilege('authenticated','public.draw_roster_entries_forbid_update()','execute'),'guard function is not executable by API roles');

select * from finish();
rollback;
