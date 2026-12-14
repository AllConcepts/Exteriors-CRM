-- Companies and memberships: the tenant boundary the ACE Command connection depends on.
-- Every contact, job and estimate is tagged with one company, and every user belongs to a
-- company with a role. Run this BEFORE 003_ace_command_connection_tenant_scoped.sql.

create table public.companies (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  created_at timestamptz not null default now()
);
grant select on public.companies to authenticated;
grant all on public.companies to service_role;
alter table public.companies enable row level security;

create table public.memberships (
  user_id uuid not null references auth.users(id) on delete cascade,
  company_id uuid not null references public.companies(id) on delete cascade,
  role text not null check (role in ('owner','admin','member')),
  created_at timestamptz not null default now(),
  primary key (user_id, company_id)
);
grant select on public.memberships to authenticated;
grant all on public.memberships to service_role;
alter table public.memberships enable row level security;

create policy "Users can view their own memberships"
on public.memberships for select to authenticated
using (user_id = (select auth.uid()));

create policy "Members can view their companies"
on public.companies for select to authenticated
using (exists (
  select 1 from public.memberships m
  where m.company_id = companies.id and m.user_id = (select auth.uid())
));

alter table public.contacts add column if not exists company_id uuid;
alter table public.jobs add column if not exists company_id uuid;
alter table public.estimates add column if not exists company_id uuid;

insert into public.companies (id, name)
values ('00000000-0000-4000-8000-000000000001', 'All Concepts Exteriors LLC')
on conflict (id) do nothing;

-- The owner must exist in auth.users under this email, or the migration stops with the fix.
do $$
declare v_user uuid;
begin
  select u.id into v_user from auth.users u
  where lower(u.email) = 'tucker@allconceptsroofing.com'
  limit 1;
  if v_user is null then
    raise exception 'ACE_COMMAND_OWNER_NOT_FOUND: no CRM account with email tucker@allconceptsroofing.com. Add yourself with: insert into public.memberships (user_id, company_id, role) values (your-user-id, ''00000000-0000-4000-8000-000000000001'', ''owner'');';
  end if;
  insert into public.memberships (user_id, company_id, role)
  values (v_user, '00000000-0000-4000-8000-000000000001', 'owner')
  on conflict (user_id, company_id) do nothing;
end $$;

update public.contacts set company_id = '00000000-0000-4000-8000-000000000001' where company_id is null;
update public.jobs set company_id = '00000000-0000-4000-8000-000000000001' where company_id is null;
update public.estimates set company_id = '00000000-0000-4000-8000-000000000001' where company_id is null;

alter table public.contacts alter column company_id set default '00000000-0000-4000-8000-000000000001';
alter table public.jobs alter column company_id set default '00000000-0000-4000-8000-000000000001';
alter table public.estimates alter column company_id set default '00000000-0000-4000-8000-000000000001';

create index if not exists contacts_company_idx on public.contacts(company_id);
create index if not exists jobs_company_idx on public.jobs(company_id);
create index if not exists estimates_company_idx on public.estimates(company_id);
