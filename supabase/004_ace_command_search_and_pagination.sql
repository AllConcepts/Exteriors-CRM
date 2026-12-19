-- ACE Command connection: text search and paging for contacts, jobs and estimates.
-- Run AFTER 003_ace_command_connection_tenant_scoped.sql. Adds one read-only function; nothing
-- in 003 is changed. The token is validated by the existing ace_command_request('status') call,
-- so revocation, company membership and role checks stay in exactly one place.

create or replace function public.ace_command_search(
p_token text,
p_resource text,
p_payload jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
v_status jsonb;
v_company_id uuid;
v_limit integer;
v_offset integer;
v_search text;
v_pattern text;
v_total bigint;
v_records jsonb;
begin
  -- Raises ACE_COMMAND_UNAUTHORIZED for a bad, revoked or orphaned token.
v_status := public.ace_command_request(p_token, 'status', '');
v_company_id := (v_status->>'companyId')::uuid;
if v_company_id is null then
    raise exception 'ACE_COMMAND_UNAUTHORIZED';
end if;
if p_resource is null or p_resource not in ('contacts', 'jobs', 'estimates') then
    raise exception 'ACE_COMMAND_INVALID_ACTION';
end if;
if not ((v_status->'scopes') ? (p_resource || ':read')) then
    raise exception 'ACE_COMMAND_FORBIDDEN';
end if;
if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'ACE_COMMAND_INVALID_SEARCH';
end if;
if coalesce(p_payload->>'limit', '50') !~ '^[0-9]{1,4}$'
    or coalesce(p_payload->>'offset', '0') !~ '^[0-9]{1,6}$' then
    raise exception 'ACE_COMMAND_INVALID_SEARCH';
end if;
v_limit := least(100, greatest(1, coalesce((p_payload->>'limit')::integer, 50)));
v_offset := least(100000, coalesce((p_payload->>'offset')::integer, 0));
v_search := nullif(btrim(coalesce(p_payload->>'search', '')), '');
if v_search is not null and char_length(v_search) > 100 then
    raise exception 'ACE_COMMAND_INVALID_SEARCH';
end if;
  -- The search text is matched literally: % and _ typed by a caller are not wildcards.
v_pattern := case when v_search is null then null
    else '%' || replace(replace(replace(v_search, '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
if (p_payload->>'contactId' is not null and p_payload->>'contactId' !~* '^[0-9a-f-]{36}$')
    or (p_payload->>'jobId' is not null and p_payload->>'jobId' !~* '^[0-9a-f-]{36}$') then
    raise exception 'ACE_COMMAND_INVALID_SEARCH';
end if;

if p_resource = 'contacts' then
    select count(*) into v_total from public.contacts c
    where c.company_id = v_company_id
      and (v_pattern is null or c.name ilike v_pattern or c.email ilike v_pattern or c.phone ilike v_pattern
        or c.address ilike v_pattern or c.city ilike v_pattern);
    select coalesce(jsonb_agg(to_jsonb(r) order by r.name asc, r.id asc), '[]'::jsonb) into v_records from (
      select id, name, phone, email, address, city, state, zip, notes, created_at
      from public.contacts c
      where c.company_id = v_company_id
        and (v_pattern is null or c.name ilike v_pattern or c.email ilike v_pattern or c.phone ilike v_pattern
          or c.address ilike v_pattern or c.city ilike v_pattern)
      order by c.name asc, c.id asc
      limit v_limit offset v_offset
    ) r;
elsif p_resource = 'jobs' then
    select count(*) into v_total from public.jobs j
    where j.company_id = v_company_id
      and (p_payload->>'contactId' is null or j.contact_id = (p_payload->>'contactId')::uuid)
      and (p_payload->>'stage' is null or j.stage = p_payload->>'stage')
      and (v_pattern is null or j.customer_name ilike v_pattern or j.address ilike v_pattern or j.city ilike v_pattern
        or j.customer_email ilike v_pattern or j.customer_phone ilike v_pattern or j.assigned_rep ilike v_pattern);
    select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at desc, r.id desc), '[]'::jsonb) into v_records from (
      select id, contact_id, customer_name, customer_phone, customer_email, address,
        city, state, zip, stage, job_value, assigned_rep, notes, created_at
      from public.jobs j
      where j.company_id = v_company_id
        and (p_payload->>'contactId' is null or j.contact_id = (p_payload->>'contactId')::uuid)
        and (p_payload->>'stage' is null or j.stage = p_payload->>'stage')
        and (v_pattern is null or j.customer_name ilike v_pattern or j.address ilike v_pattern or j.city ilike v_pattern
          or j.customer_email ilike v_pattern or j.customer_phone ilike v_pattern or j.assigned_rep ilike v_pattern)
      order by j.created_at desc, j.id desc
      limit v_limit offset v_offset
    ) r;
else
    select count(*) into v_total from public.estimates e
    where e.company_id = v_company_id
      and (p_payload->>'jobId' is null or e.job_id = (p_payload->>'jobId')::uuid)
      and (p_payload->>'status' is null or e.status = p_payload->>'status')
      and (v_pattern is null or e.estimate_number ilike v_pattern or e.customer_name ilike v_pattern
        or e.address ilike v_pattern or e.city ilike v_pattern);
    select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at desc, r.id desc), '[]'::jsonb) into v_records from (
      select id, job_id, estimate_number, customer_name, address, city, state, zip,
        subtotal, tax_rate, tax_amount, total, status, terms_content, created_at, updated_at
      from public.estimates e
      where e.company_id = v_company_id
        and (p_payload->>'jobId' is null or e.job_id = (p_payload->>'jobId')::uuid)
        and (p_payload->>'status' is null or e.status = p_payload->>'status')
        and (v_pattern is null or e.estimate_number ilike v_pattern or e.customer_name ilike v_pattern
          or e.address ilike v_pattern or e.city ilike v_pattern)
      order by e.created_at desc, e.id desc
      limit v_limit offset v_offset
    ) r;
end if;

return jsonb_build_object(
    'records', v_records,
    'page', jsonb_build_object(
      'limit', v_limit, 'offset', v_offset, 'total', v_total,
      'hasMore', v_offset + jsonb_array_length(v_records) < v_total
    )
);
end;
$$;

revoke all on function public.ace_command_search(text, text, jsonb) from public;
grant execute on function public.ace_command_search(text, text, jsonb) to anon, authenticated, service_role;
