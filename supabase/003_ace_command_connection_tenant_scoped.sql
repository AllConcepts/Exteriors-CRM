-- ACE Command connection: revocable, tenant-bound tokens and narrowly scoped CRM access.
-- Every token belongs to one user AND one company. Every read and edit is filtered to that
-- company, and only owners/admins can issue tokens. A token stops working as soon as its
-- user leaves the company or is demoted below admin.

create extension if not exists pgcrypto;

create table public.ace_command_connections (
id uuid primary key default gen_random_uuid(),
user_id uuid not null references auth.users(id) on delete cascade,
company_id uuid not null references public.companies(id) on delete cascade,
name text not null check (char_length(name) between 1 and 80),
token_hash text not null unique check (token_hash ~ '^[a-f0-9]{64}$'),
scopes text[] not null,
created_at timestamptz not null default now(),
last_used_at timestamptz,
revoked_at timestamptz
);

grant select on public.ace_command_connections to authenticated;
grant all on public.ace_command_connections to service_role;
alter table public.ace_command_connections enable row level security;
create policy "Users can view their own ACE Command connections"
on public.ace_command_connections for select to authenticated
using ((select auth.uid()) = user_id);

create table public.ace_command_requests (
id uuid not null,
connection_id uuid not null references public.ace_command_connections(id) on delete cascade,
request_hash text not null,
response jsonb not null,
created_at timestamptz not null default now(),
primary key (connection_id, id)
);

grant all on public.ace_command_requests to service_role;
alter table public.ace_command_requests enable row level security;

create table public.ace_command_audit (
id uuid primary key default gen_random_uuid(),
connection_id uuid not null references public.ace_command_connections(id) on delete cascade,
user_id uuid not null,
company_id uuid not null references public.companies(id) on delete cascade,
request_id uuid not null,
action text not null,
resource text not null,
record_id uuid not null,
changes jsonb not null,
created_at timestamptz not null default now()
);

grant select on public.ace_command_audit to authenticated;
grant all on public.ace_command_audit to service_role;
alter table public.ace_command_audit enable row level security;
create policy "Users can view their own ACE Command audit events"
on public.ace_command_audit for select to authenticated
using ((select auth.uid()) = user_id);

create index ace_command_connections_user_idx on public.ace_command_connections(user_id, created_at desc);
create index ace_command_connections_company_idx on public.ace_command_connections(company_id);
create index ace_command_audit_company_idx on public.ace_command_audit(company_id, created_at desc);
create index ace_command_audit_user_idx on public.ace_command_audit(user_id, created_at desc);

create or replace function public.ace_command_issue_token(p_name text, p_scopes text[])
returns text
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
v_token text;
v_company_id uuid;
v_role text;
v_allowed text[] := array[
    'contacts:read', 'contacts:write',
    'jobs:read', 'jobs:write',
    'estimates:read', 'estimates:write'
];
begin
if auth.uid() is null then
    raise exception 'ACE_COMMAND_UNAUTHORIZED';
end if;
select m.company_id, m.role into v_company_id, v_role
from public.memberships m
where m.user_id = auth.uid()
limit 1;
if v_company_id is null or v_role is null or v_role not in ('owner', 'admin') then
    raise exception 'ACE_COMMAND_FORBIDDEN';
end if;
if p_name is null or char_length(btrim(p_name)) not between 1 and 80 then
    raise exception 'ACE_COMMAND_INVALID_NAME';
end if;
if p_scopes is null or cardinality(p_scopes) = 0
    or exists (select 1 from unnest(p_scopes) as scope where scope <> all (v_allowed)) then
    raise exception 'ACE_COMMAND_INVALID_SCOPES';
end if;
if exists (
    select 1 from unnest(p_scopes) as scope
    where right(scope, 6) = ':write'
      and not (replace(scope, ':write', ':read') = any(p_scopes))
) then
    raise exception 'ACE_COMMAND_WRITE_REQUIRES_READ';
end if;

v_token := 'acecrm_' || replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
insert into public.ace_command_connections (user_id, company_id, name, token_hash, scopes)
values (auth.uid(), v_company_id, btrim(p_name), encode(digest(v_token, 'sha256'), 'hex'), p_scopes);
return v_token;
end;
$$;

create or replace function public.ace_command_revoke_token(p_connection_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
begin
if auth.uid() is null then
    raise exception 'ACE_COMMAND_UNAUTHORIZED';
end if;
update public.ace_command_connections
set revoked_at = now()
where id = p_connection_id and user_id = auth.uid() and revoked_at is null;
return found;
end;
$$;

create or replace function public.ace_command_request(
p_token text,
p_action text,
p_resource text,
p_id uuid default null,
p_payload jsonb default '{}'::jsonb,
p_request_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
v_connection_id uuid;
v_user_id uuid;
v_company_id uuid;
v_scopes text[];
v_required_scope text;
v_records jsonb;
v_before jsonb;
v_after jsonb;
v_changes jsonb;
v_response jsonb;
v_existing_response jsonb;
v_existing_hash text;
v_request_hash text;
v_key text;
v_allowed_keys text[];
v_numeric_keys text[];
v_required_keys text[];
begin
if p_token is null or p_token !~ '^acecrm_[a-f0-9]{64}$' then
    raise exception 'ACE_COMMAND_UNAUTHORIZED';
end if;

select c.id, c.user_id, c.company_id, c.scopes
    into v_connection_id, v_user_id, v_company_id, v_scopes
from public.ace_command_connections c
where c.token_hash = encode(digest(p_token, 'sha256'), 'hex')
    and c.revoked_at is null;

  -- The issuing user must still be an owner/admin of the token's company.
if not found or not exists (
    select 1 from public.memberships m
    where m.user_id = v_user_id
      and m.company_id = v_company_id
      and m.role in ('owner', 'admin')
) then
    raise exception 'ACE_COMMAND_UNAUTHORIZED';
end if;

update public.ace_command_connections set last_used_at = now() where id = v_connection_id;

if p_action = 'status' then
    return jsonb_build_object('userId', v_user_id, 'companyId', v_company_id, 'scopes', to_jsonb(v_scopes));
end if;

if p_resource not in ('contacts', 'jobs', 'estimates')
    or p_action not in ('list', 'get', 'update') then
    raise exception 'ACE_COMMAND_INVALID_ACTION';
end if;

v_required_scope := p_resource || ':' || case when p_action = 'update' then 'write' else 'read' end;
if not (v_required_scope = any(v_scopes)) then
    raise exception 'ACE_COMMAND_FORBIDDEN';
end if;

if p_action = 'update' then
    if p_id is null or p_request_id is null or p_payload is null or p_payload = '{}'::jsonb
      or jsonb_typeof(p_payload) <> 'object' then
      raise exception 'ACE_COMMAND_INVALID_UPDATE';
    end if;

    v_request_hash := encode(digest(
      concat_ws(':', p_action, p_resource, p_id::text, p_payload::text), 'sha256'
    ), 'hex');
    select r.response, r.request_hash into v_existing_response, v_existing_hash
    from public.ace_command_requests r
    where r.connection_id = v_connection_id and r.id = p_request_id;
    if found then
      if v_existing_hash <> v_request_hash then
        raise exception 'ACE_COMMAND_REQUEST_CONFLICT';
      end if;
      return v_existing_response;
    end if;
end if;

if p_action = 'list' then
    if p_resource = 'contacts' then
      select coalesce(jsonb_agg(to_jsonb(c)), '[]'::jsonb) into v_records from (
        select id, name, phone, email, address, city, state, zip, notes, created_at
        from public.contacts
        where company_id = v_company_id
          and (p_payload->>'search' is null or name ilike '%' || (p_payload->>'search') || '%')
        order by name asc
        limit least(100, greatest(1, coalesce((p_payload->>'limit')::integer, 50)))
      ) c;
    elsif p_resource = 'jobs' then
      select coalesce(jsonb_agg(to_jsonb(j)), '[]'::jsonb) into v_records from (
        select id, contact_id, customer_name, customer_phone, customer_email, address,
          city, state, zip, stage, job_value, assigned_rep, notes, created_at
        from public.jobs
        where company_id = v_company_id
          and (p_payload->>'contactId' is null or contact_id = (p_payload->>'contactId')::uuid)
          and (p_payload->>'stage' is null or stage = p_payload->>'stage')
        order by created_at desc
        limit least(100, greatest(1, coalesce((p_payload->>'limit')::integer, 50)))
      ) j;
    else
      select coalesce(jsonb_agg(to_jsonb(e)), '[]'::jsonb) into v_records from (
        select id, job_id, estimate_number, customer_name, address, city, state, zip,
          subtotal, tax_rate, tax_amount, total, status, terms_content, created_at, updated_at
        from public.estimates
        where company_id = v_company_id
          and (p_payload->>'jobId' is null or job_id = (p_payload->>'jobId')::uuid)
          and (p_payload->>'status' is null or status = p_payload->>'status')
        order by created_at desc
        limit least(100, greatest(1, coalesce((p_payload->>'limit')::integer, 50)))
      ) e;
    end if;
    return jsonb_build_object('records', v_records);
end if;

if p_action = 'get' then
    if p_id is null then
      raise exception 'ACE_COMMAND_INVALID_RECORD';
    end if;
    if p_resource = 'contacts' then
      select to_jsonb(c) into v_after from (
        select id, name, phone, email, address, city, state, zip, notes, created_at
        from public.contacts where id = p_id and company_id = v_company_id
      ) c;
    elsif p_resource = 'jobs' then
      select to_jsonb(j) into v_after from (
        select id, contact_id, customer_name, customer_phone, customer_email, address,
          city, state, zip, stage, job_value, assigned_rep, notes, created_at
        from public.jobs where id = p_id and company_id = v_company_id
      ) j;
    else
      select to_jsonb(e) into v_after from (
        select id, job_id, estimate_number, customer_name, address, city, state, zip,
          subtotal, tax_rate, tax_amount, total, status, terms_content, created_at, updated_at
        from public.estimates where id = p_id and company_id = v_company_id
      ) e;
    end if;
    if v_after is null then
      raise exception 'ACE_COMMAND_NOT_FOUND';
    end if;
    return jsonb_build_object('record', v_after);
end if;

v_allowed_keys := case p_resource
    when 'contacts' then array['name','phone','email','address','city','state','zip','notes']
    when 'jobs' then array['customer_name','customer_phone','customer_email','address','city','state','zip','stage','job_value','assigned_rep','notes']
    else array['customer_name','address','city','state','zip','terms_content','tax_rate']
end;
v_numeric_keys := case p_resource
    when 'jobs' then array['job_value']
    when 'estimates' then array['tax_rate']
    else array[]::text[]
end;
v_required_keys := case p_resource
    when 'contacts' then array['name']
    when 'jobs' then array['customer_name','address','city','stage']
    else array['customer_name','address','city','state']
end;

for v_key in select jsonb_object_keys(p_payload) loop
    if v_key <> all(v_allowed_keys) then
      raise exception 'ACE_COMMAND_FIELD_NOT_ALLOWED: %', v_key;
    end if;
    if jsonb_typeof(p_payload->v_key) = 'null' and v_key = any(v_required_keys) then
      raise exception 'ACE_COMMAND_FIELD_REQUIRED: %', v_key;
    end if;
    if jsonb_typeof(p_payload->v_key) <> 'null' then
      if v_key = any(v_numeric_keys) then
        if jsonb_typeof(p_payload->v_key) <> 'number'
          or (p_payload->>v_key)::numeric < 0
          or (v_key = 'tax_rate' and (p_payload->>v_key)::numeric > 100)
          or (v_key = 'job_value' and (p_payload->>v_key)::numeric > 100000000) then
          raise exception 'ACE_COMMAND_INVALID_NUMBER: %', v_key;
        end if;
      else
        if jsonb_typeof(p_payload->v_key) <> 'string'
          or char_length(p_payload->>v_key) > (case when v_key in ('notes','terms_content') then 20000 else 500 end) then
          raise exception 'ACE_COMMAND_INVALID_TEXT: %', v_key;
        end if;
        if v_key = any(v_required_keys) and char_length(btrim(p_payload->>v_key)) = 0 then
          raise exception 'ACE_COMMAND_FIELD_REQUIRED: %', v_key;
        end if;
        if v_key in ('email','customer_email') and p_payload->>v_key <> ''
          and p_payload->>v_key !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
          raise exception 'ACE_COMMAND_INVALID_EMAIL';
        end if;
      end if;
    end if;
end loop;

  -- Job stage values are validated per company by the existing validate_job_stage trigger.

if p_resource = 'contacts' then
    select to_jsonb(c) into v_before from public.contacts c where c.id = p_id and c.company_id = v_company_id for update;
    if v_before is null then raise exception 'ACE_COMMAND_NOT_FOUND'; end if;
    update public.contacts as c set
      name = case when p_payload ? 'name' then btrim(p_payload->>'name') else c.name end,
      phone = case when p_payload ? 'phone' then nullif(p_payload->>'phone','') else c.phone end,
      email = case when p_payload ? 'email' then nullif(p_payload->>'email','') else c.email end,
      address = case when p_payload ? 'address' then nullif(p_payload->>'address','') else c.address end,
      city = case when p_payload ? 'city' then nullif(p_payload->>'city','') else c.city end,
      state = case when p_payload ? 'state' then nullif(p_payload->>'state','') else c.state end,
      zip = case when p_payload ? 'zip' then nullif(p_payload->>'zip','') else c.zip end,
      notes = case when p_payload ? 'notes' then nullif(p_payload->>'notes','') else c.notes end
    where c.id = p_id and c.company_id = v_company_id
    returning to_jsonb(c) into v_after;
elsif p_resource = 'jobs' then
    select to_jsonb(j) into v_before from public.jobs j where j.id = p_id and j.company_id = v_company_id for update;
    if v_before is null then raise exception 'ACE_COMMAND_NOT_FOUND'; end if;
    update public.jobs as j set
      customer_name = case when p_payload ? 'customer_name' then btrim(p_payload->>'customer_name') else j.customer_name end,
      customer_phone = case when p_payload ? 'customer_phone' then nullif(p_payload->>'customer_phone','') else j.customer_phone end,
      customer_email = case when p_payload ? 'customer_email' then nullif(p_payload->>'customer_email','') else j.customer_email end,
      address = case when p_payload ? 'address' then btrim(p_payload->>'address') else j.address end,
      city = case when p_payload ? 'city' then btrim(p_payload->>'city') else j.city end,
      state = case when p_payload ? 'state' then nullif(p_payload->>'state','') else j.state end,
      zip = case when p_payload ? 'zip' then nullif(p_payload->>'zip','') else j.zip end,
      stage = case when p_payload ? 'stage' then p_payload->>'stage' else j.stage end,
      job_value = case when p_payload ? 'job_value' then (p_payload->>'job_value')::numeric else j.job_value end,
      assigned_rep = case when p_payload ? 'assigned_rep' then nullif(p_payload->>'assigned_rep','') else j.assigned_rep end,
      notes = case when p_payload ? 'notes' then nullif(p_payload->>'notes','') else j.notes end
    where j.id = p_id and j.company_id = v_company_id
    returning to_jsonb(j) into v_after;
else
    select to_jsonb(e) into v_before from public.estimates e where e.id = p_id and e.company_id = v_company_id for update;
    if v_before is null then raise exception 'ACE_COMMAND_NOT_FOUND'; end if;
    update public.estimates as e set
      customer_name = case when p_payload ? 'customer_name' then btrim(p_payload->>'customer_name') else e.customer_name end,
      address = case when p_payload ? 'address' then btrim(p_payload->>'address') else e.address end,
      city = case when p_payload ? 'city' then btrim(p_payload->>'city') else e.city end,
      state = case when p_payload ? 'state' then btrim(p_payload->>'state') else e.state end,
      zip = case when p_payload ? 'zip' then nullif(p_payload->>'zip','') else e.zip end,
      terms_content = case when p_payload ? 'terms_content' then nullif(p_payload->>'terms_content','') else e.terms_content end,
      tax_rate = case when p_payload ? 'tax_rate' then (p_payload->>'tax_rate')::numeric else e.tax_rate end
    where e.id = p_id and e.company_id = v_company_id
    returning to_jsonb(e) into v_after;
end if;

  -- Return only the public connection fields, never internal estimate signature tokens
  -- or unrelated columns that may exist on the underlying tables.
if p_resource = 'contacts' then
    select to_jsonb(c) into v_after from (
      select id, name, phone, email, address, city, state, zip, notes, created_at
      from public.contacts where id = p_id and company_id = v_company_id
    ) c;
elsif p_resource = 'jobs' then
    select to_jsonb(j) into v_after from (
      select id, contact_id, customer_name, customer_phone, customer_email, address,
        city, state, zip, stage, job_value, assigned_rep, notes, created_at
      from public.jobs where id = p_id and company_id = v_company_id
    ) j;
else
    select to_jsonb(e) into v_after from (
      select id, job_id, estimate_number, customer_name, address, city, state, zip,
        subtotal, tax_rate, tax_amount, total, status, terms_content, created_at, updated_at
      from public.estimates where id = p_id and company_id = v_company_id
    ) e;
end if;

select coalesce(jsonb_object_agg(k.key, jsonb_build_object(
    'from', v_before->k.key, 'to', v_after->k.key
)), '{}'::jsonb) into v_changes
from (select jsonb_object_keys(p_payload) as key) k
where v_before->k.key is distinct from v_after->k.key;

v_response := jsonb_build_object('record', v_after, 'changes', v_changes, 'requestId', p_request_id);
insert into public.ace_command_audit (
    connection_id, user_id, company_id, request_id, action, resource, record_id, changes
) values (
    v_connection_id, v_user_id, v_company_id, p_request_id, p_action, p_resource, p_id, v_changes
);
insert into public.ace_command_requests (id, connection_id, request_hash, response)
values (p_request_id, v_connection_id, v_request_hash, v_response);
return v_response;
end;
$$;

revoke all on function public.ace_command_issue_token(text, text[]) from public, anon;
revoke all on function public.ace_command_revoke_token(uuid) from public, anon;
revoke all on function public.ace_command_request(text, text, text, uuid, jsonb, uuid) from public;
grant execute on function public.ace_command_issue_token(text, text[]) to authenticated;
grant execute on function public.ace_command_revoke_token(uuid) to authenticated;
grant execute on function public.ace_command_request(text, text, text, uuid, jsonb, uuid) to anon, authenticated, service_role;

-- Supabase default privileges grant new public tables to anon/authenticated; lock them down
-- explicitly so access never depends on RLS alone.
revoke all on public.ace_command_connections, public.ace_command_requests, public.ace_command_audit from anon;
revoke insert, update, delete, truncate, references, trigger on public.ace_command_connections, public.ace_command_audit from authenticated;
revoke all on public.ace_command_requests from authenticated;
