-- Phase 4 / migration 44: Saved OLAP queries (FR-27) and Returns/Stock OLAP summary views.

create table if not exists reporting.saved_olap_query (
  query_id    bigint generated always as identity primary key,
  owner_id    uuid not null references auth.users (id) on delete cascade,
  title       text not null check (length(btrim(title)) between 2 and 120),
  query_spec  jsonb not null check (jsonb_typeof(query_spec) = 'object'),
  is_shared   boolean not null default false,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists saved_olap_query_owner_idx on reporting.saved_olap_query (owner_id, updated_at desc);

alter table reporting.saved_olap_query enable row level security;
grant select on reporting.saved_olap_query to authenticated;

create policy saved_olap_select on reporting.saved_olap_query for select to authenticated
  using (owner_id = (select auth.uid()) or (is_shared and (select app.is_active())));

create or replace view api.v_saved_olap_queries with (security_invoker = true) as
  select q.query_id, q.owner_id, p.full_name as owner_name, q.title, q.query_spec, q.is_shared, q.created_at, q.updated_at
    from reporting.saved_olap_query q
    left join app.profiles p on p.id = q.owner_id;

grant select on api.v_saved_olap_queries to authenticated;

create or replace function api.save_olap_query(p_title text, p_query_spec jsonb, p_is_shared boolean default false)
returns bigint language plpgsql security definer set search_path = '' as $$
declare v_id bigint;
begin
  if not app.is_active() then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  insert into reporting.saved_olap_query (owner_id, title, query_spec, is_shared)
  values ((select auth.uid()), btrim(p_title), p_query_spec, coalesce(p_is_shared, false))
  returning query_id into v_id;
  return v_id;
end $$;

create or replace function api.delete_olap_query(p_query_id bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not app.is_active() then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  delete from reporting.saved_olap_query
   where query_id = p_query_id
     and (owner_id = (select auth.uid()) or app.has_role('super_admin'));
  if not found then raise exception 'QUERY_NOT_FOUND' using errcode = 'PT404'; end if;
end $$;

revoke all on function api.save_olap_query(text, jsonb, boolean), api.delete_olap_query(bigint) from public, anon;
grant execute on function api.save_olap_query(text, jsonb, boolean), api.delete_olap_query(bigint) to authenticated;

-- Returns & Stock OLAP summary view (respects org RLS via underlying tables).
create or replace view api.v_olap_returns_by_org_month with (security_invoker = true) as
  select o.org_code as organization,
         d.year_month as month,
         ch.channel_type as channel,
         sum(r.return_quantity)::int as returned_units,
         sum(r.refund_php) as refund_php,
         sum(r.tax_refunded_php) as tax_refunded_php,
         count(*)::int as return_lines
    from core.fact_returns r
    join org.organization o on o.org_key = r.org_key
    join core.dim_date d on d.date_key = r.date_key
    join core.dim_channel ch on ch.channel_key = r.channel_key
   group by o.org_code, d.year_month, ch.channel_type;

grant select on api.v_olap_returns_by_org_month to authenticated;
