-- SAN-223: the portal's «Registrar cobro» RPC takes cash only.
-- Since S1-13 (20270160) collectors notify a transfer with portal_transfer_claim_submit, which requires an
-- operation number or a time. portal_payment_submit still accepted 'transfer' and created a weak date+amount
-- claim through movement_claim_submit. That public entry point now rejects it.
-- portal_payment_submit_internal is NOT redefined: portal_sale_submit still reaches it for the initial collection
-- of a new sale. Claims already created by the old path stay as they are (no data migration).
create or replace function public.portal_payment_submit(
  p_sale_id uuid, p_amount numeric, p_payment_method text, p_applications jsonb,
  p_payment_date date default null, p_request_id text default null, p_note text default null
) returns uuid language plpgsql security definer set search_path = '' as $$
begin
  -- Same first guard as portal_payment_submit_internal, so a caller without the permission learns nothing else.
  if public.current_profile_id() is null or not public.has_permission('payment.create_own') then
    raise exception 'permission denied: payment.create_own is required' using errcode = 'insufficient_privilege';
  end if;
  if p_payment_method = 'transfer' then
    raise exception 'transfer payments must be notified with portal_transfer_claim_submit'
      using errcode = 'invalid_parameter_value';
  end if;
  return public.portal_payment_submit_internal(p_sale_id, p_amount, p_payment_method, p_applications,
    p_payment_date, p_request_id, p_note, false);
end $$;

revoke all on function public.portal_payment_submit(uuid, numeric, text, jsonb, date, text, text) from public, anon, authenticated, service_role;
grant execute on function public.portal_payment_submit(uuid, numeric, text, jsonb, date, text, text) to authenticated;
