-- CRUD completeness: update Risk Register items and rename saved OLAP queries.

create or replace function api.admin_update_risk_item(
  p_risk_id bigint,
  p_status text,
  p_mitigation_plan text default null
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org smallint;
begin
  perform app.admin_gate();
  if p_status not in ('open', 'mitigating', 'closed') then
    raise exception 'INVALID_RISK_STATUS' using errcode = 'PT400';
  end if;

  select org_key into v_org from governance.risk_item where risk_id = p_risk_id;
  if not found then
    raise exception 'RISK_NOT_FOUND' using errcode = 'PT404';
  end if;

  update governance.risk_item
     set status = p_status,
         mitigation_plan = coalesce(nullif(btrim(p_mitigation_plan), ''), mitigation_plan),
         updated_at = now()
   where risk_id = p_risk_id;

  perform audit.write_event(
    'governance.risk_updated',
    'governance.risk_item',
    p_risk_id::text,
    v_org,
    'success',
    jsonb_build_object('status', p_status)
  );
end $$;

create or replace function api.rename_olap_query(
  p_query_id bigint,
  p_title text
) returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not app.is_active() then
    raise exception 'FORBIDDEN' using errcode = 'PT403';
  end if;
  if p_title is null or length(btrim(p_title)) < 1 then
    raise exception 'INVALID_TITLE' using errcode = 'PT400';
  end if;

  update reporting.saved_olap_query
     set title = btrim(p_title),
         updated_at = now()
   where query_id = p_query_id
     and (owner_id = (select auth.uid()) or app.has_role('super_admin'));

  if not found then
    raise exception 'QUERY_NOT_FOUND' using errcode = 'PT404';
  end if;
end $$;

revoke all on function api.admin_update_risk_item(bigint, text, text), api.rename_olap_query(bigint, text) from public, anon;
grant execute on function api.admin_update_risk_item(bigint, text, text), api.rename_olap_query(bigint, text) to authenticated;
