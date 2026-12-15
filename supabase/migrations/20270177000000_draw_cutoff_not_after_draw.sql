-- SAN-183: a draw's payment cutoff can be at most the end of its draw day in Buenos Aires. Accepting payments for a draw
-- that already took place would make eligible buyers who paid after it. draw_create and draw_update both validate with
-- draw_validate_input, so the rule covers creating and editing. It is not retroactive: an existing draw that breaks it
-- keeps working, and editing it requires a valid cutoff.

-- (latest: 20261224000000)
create or replace function public.draw_validate_input(
  p_type text,p_name text,p_date date,p_cutoff timestamptz,p_required integer,p_rule jsonb
) returns void language plpgsql set search_path = '' as $$
begin
  if p_type is null or p_type not in ('monthly','extraordinary_full_payment','final','consolation')
    or p_name is null or btrim(p_name) = '' or char_length(btrim(p_name)) > 200
    or p_date is null or p_cutoff is null
    or (p_required is not null and p_required < 1)
    or (p_type = 'monthly' and p_required is null)
    or p_rule is null or jsonb_typeof(p_rule) <> 'object' then
    raise exception 'invalid draw data' using errcode = '22023';
  end if;
  -- SAN-183: the cutoff's Buenos Aires day is the draw day or earlier.
  if (p_cutoff at time zone 'America/Argentina/Buenos_Aires')::date > p_date then
    raise exception 'payment cutoff is after the draw date' using errcode = '22023';
  end if;
  if p_type = 'consolation' and public.draw_consolation_required(p_required,p_rule) is null then
    raise exception 'consolation draw requires a positive required installment in required_installment_number or eligibility_rule'
      using errcode = '22023';
  end if;
end $$;
revoke all on function public.draw_validate_input(text,text,date,timestamptz,integer,jsonb)
  from public,anon,authenticated,service_role;
