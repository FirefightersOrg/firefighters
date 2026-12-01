-- SAN-174 / B2. No policies or existing functions are changed.
-- Parties are global: campaign membership is their current assignment on a campaign bond.
-- Definer only to check that membership independently of bond.view; each returned kind is
-- explicitly gated. This never exposes another field of the bond or the party.
create function public.campaign_search_text(p_value text) returns text
language sql immutable security invoker set search_path = '' as $$
  select translate(lower(coalesce(p_value, '')),
    'áàäâãåéèëêíìïîóòöôõúùüûñç', 'aaaaaaeeeeiiiiooooouuuunc')
$$;

create function public.campaign_search_phone(p_value text) returns text
language plpgsql immutable security invoker set search_path = '' as $$
declare v text := regexp_replace(coalesce(p_value, ''), '[^0-9]', '', 'g');
begin
  if length(v) > 10 then v := regexp_replace(v, '^(0054|54)', ''); end if;
  if length(v) = 11 and left(v, 1) = '9' then v := substr(v, 2); end if;
  v := regexp_replace(v, '^0', '');
  if length(v) = 12 then v := regexp_replace(v, '^([0-9]{2,4})15([0-9]{6,8})$', '\1\2'); end if;
  v := regexp_replace(v, '^15', '');
  return v;
end $$;

create function public.campaign_search(p_campaign_id uuid, p_query text)
returns table (kind text, id uuid, label text, detail text)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_query text := public.campaign_search_text(btrim(regexp_replace(p_query, '\s+', ' ', 'g')));
  v_phone text := public.campaign_search_phone(p_query);
begin
  if p_query is null or v_query = '' then return; end if;
  if char_length(p_query) > 100 then
    raise exception 'search query exceeds 100 characters' using errcode = '22023';
  end if;
  if not public.has_permission('campaign.view') then return; end if;
  return query
  with found_bonds as (
    select 'bond'::text kind, b.id,
      'Bono ' || array_to_string(array(select lpad(n::text, c.number_digits, '0') from unnest(b.base_numbers) n), ' / ') label,
      null::text detail, b.sort_number
    from public.bond_list b join public.campaigns c on c.id = b.campaign_id
    where public.has_permission('bond.view') and b.campaign_id = p_campaign_id
      and v_query ~ '^[0-9]{1,10}$'
      and (case when v_query ~ '^[0-9]{1,10}$' then v_query::numeric end) = any(b.base_numbers)
    order by b.sort_number, b.id limit 10
  ), found_buyers as (
    select 'buyer'::text kind, b.id,
      coalesce(b.business_name, concat_ws(' ', b.first_name, b.last_name)) label, b.phone detail
    from public.buyers b
    where (public.has_permission('buyer.view') or public.has_permission('buyer.manage'))
      and exists (select 1 from public.bonds x where x.campaign_id = p_campaign_id and x.current_buyer_id = b.id)
      and (not exists (
        select 1 from regexp_split_to_table(v_query, '\s+') word
        where strpos(public.campaign_search_text(concat_ws(' ', b.first_name, b.last_name, b.business_name)), word) = 0
      ) or (v_phone <> '' and p_query ~ '^[+0-9 ()/.-]+$'
        and strpos(public.campaign_search_phone(b.phone), v_phone) > 0))
    order by public.campaign_search_text(coalesce(b.business_name, concat_ws(' ', b.first_name, b.last_name))), b.id limit 10
  ), found_collectors as (
    select 'collector'::text kind, c.id, c.display_name label, null::text detail
    from public.collectors c
    where public.has_permission('collector.view')
      and exists (select 1 from public.bonds x where x.campaign_id = p_campaign_id and x.current_collector_id = c.id)
      and not exists (select 1 from regexp_split_to_table(v_query, '\s+') word
        where strpos(public.campaign_search_text(c.display_name), word) = 0)
    order by public.campaign_search_text(c.display_name), c.id limit 10
  )
  select x.kind, x.id, x.label, x.detail from (
    select 1 rank, b.kind, b.id, b.label, b.detail, b.sort_number from found_bonds b
    union all select 2, b.kind, b.id, b.label, b.detail, null::integer from found_buyers b
    union all select 3, c.kind, c.id, c.label, c.detail, null::integer from found_collectors c
  ) x order by x.rank, x.sort_number, public.campaign_search_text(x.label), x.id;
end $$;

revoke all on function public.campaign_search_text(text) from public, anon, authenticated, service_role;
revoke all on function public.campaign_search_phone(text) from public, anon, authenticated, service_role;
revoke all on function public.campaign_search(uuid, text) from public, anon, service_role;
grant execute on function public.campaign_search(uuid, text) to authenticated;
