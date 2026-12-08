-- SAN-185: campaign_search raises P0002 for an unknown campaign (the API route answers 404) without telling a
-- caller lacking campaign.view which campaigns exist; the domestic phone prefixes keep their documented
-- trade-off; grants and security settings survive the redefinition.
begin;
select plan(11);

insert into auth.users(id, email) values
  ('a9200000-0000-0000-0000-000000000001', 'san185-1@example.com'),
  ('a9200000-0000-0000-0000-000000000002', 'san185-2@example.com');
insert into public.profiles(id, auth_user_id, full_name, email, status) values
  ('b9200000-0000-0000-0000-000000000001', 'a9200000-0000-0000-0000-000000000001', 'SAN185 operator', 'san185-1@example.com', 'active'),
  ('b9200000-0000-0000-0000-000000000002', 'a9200000-0000-0000-0000-000000000002', 'SAN185 none', 'san185-2@example.com', 'active');
insert into public.user_roles(user_id, role_id)
select 'b9200000-0000-0000-0000-000000000001'::uuid, r.id from public.roles r where r.name = 'operator';
insert into public.campaigns(id, name, simple_bond_value, installment_count, installment_value, barcode_mode)
values ('c9200000-0000-0000-0000-000000000001', 'SAN185', 100, 1, 100, 'base_number');

create function pg_temp.act(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"a9200000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true) $$;
grant execute on function pg_temp.act(int) to authenticated;

-- 1. Shape and grants are unchanged.
select ok((select prosecdef from pg_proc where oid = 'public.campaign_search(uuid,text)'::regprocedure),
  'campaign_search is still SECURITY DEFINER');
select ok((select proconfig @> array['search_path=""'] from pg_proc where oid = 'public.campaign_search(uuid,text)'::regprocedure),
  'campaign_search keeps the empty search_path');
select ok(has_function_privilege('authenticated', 'public.campaign_search(uuid,text)', 'execute')
    and not has_function_privilege('anon', 'public.campaign_search(uuid,text)', 'execute')
    and not has_function_privilege('service_role', 'public.campaign_search(uuid,text)', 'execute'),
  'campaign_search is granted to authenticated only');
select ok(not has_function_privilege('authenticated', 'public.campaign_search_phone(text)', 'execute')
    and not has_function_privilege('service_role', 'public.campaign_search_phone(text)', 'execute'),
  'campaign_search_phone stays internal');

-- 2. Domestic prefixes (documented trade-off): full numbers meet, partial queries lose a leading 0 or 15.
select is(public.campaign_search_phone('011 15 2345-6789'), public.campaign_search_phone('+54 9 11 2345 6789'),
  'a domestic and an international mobile number normalise to the same value');
select is(public.campaign_search_phone('0221'), '221', 'a partial query loses its trunk 0');
select is(public.campaign_search_phone('153'), '3', 'a partial query loses a leading 15');
select is(public.campaign_search_phone('4123'), '4123', 'a partial query without a prefix is kept');

-- 3. Unknown campaign.
select pg_temp.act(1);
set local role authenticated;
select throws_ok($$select * from public.campaign_search('c9200000-0000-0000-0000-0000000000ff', 'Stella')$$,
  'P0002', null, 'an unknown campaign raises P0002 for a caller with campaign.view');
select is((select count(*)::int from public.campaign_search('c9200000-0000-0000-0000-000000000001', 'Stella')), 0,
  'an existing campaign with no match is still an empty result');
reset role;

select pg_temp.act(2);
set local role authenticated;
select is((select count(*)::int from public.campaign_search('c9200000-0000-0000-0000-0000000000ff', 'Stella')), 0,
  'a caller without campaign.view gets an empty result, not a hint that the campaign does not exist');
reset role;

select * from finish();
rollback;
