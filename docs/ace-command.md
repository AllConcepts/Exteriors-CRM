# ACE Command connection

ACE Command talks to this CRM through one narrow, revocable, company-scoped doorway.

## How it works

- A token belongs to one user AND one company. It is stored only as a SHA-256 hash.
- Every read and edit is filtered to that company, so one company can never see another's records.
- Only owners and admins can issue a token, and a token stops working the moment its user
  leaves the company or is demoted below admin.
- Edits are limited to an allowlist of fields per resource, validated server-side, and are
  replay-safe: the same request ID with a different payload is rejected.
- Every edit writes an audit row with the exact before/after values.

## Setup order

1. Run `supabase/002_companies_and_memberships.sql`. It creates `companies` and `memberships`,
   adds a `company_id` column to `contacts`, `jobs` and `estimates`, tags every existing record
   as All Concepts Exteriors LLC, and makes your account the owner.
2. Run `supabase/003_ace_command_connection_tenant_scoped.sql`.
3. Deploy this repository.
4. Open **Dashboard → Connections** and create the ACE Command token. Copy it once.
5. Give that token to ACE Command as `ACE_PLATFORMS_API_TOKEN`.

## Endpoints

- `GET /api/ace-command/status` — confirms the token and its company and scopes.
- `GET /api/ace-command/<resource>?id=...` — read one contact, job or estimate.
- `GET /api/ace-command/<resource>` — list a resource for the token's company.
- `PATCH /api/ace-command/<resource>` — apply an approved edit with a request ID.

## Adding a second company

Insert a row into `public.companies`, add `memberships` rows for its users, and tag its records
with that `company_id`. Tokens issued by an owner of that company can only reach its records.

## Search and paging

Run `supabase/004_ace_command_search_and_pagination.sql` after `003`. It adds one read-only
function, `ace_command_search`, and changes nothing in `003`.

`GET /api/ace-command/{contacts|jobs|estimates}` accepts:

- `search` (up to 100 characters, matched literally against names, addresses, cities, emails,
  phones, assigned rep or estimate number)
- `limit` (1-100, default 50) and `offset`
- `stage` (jobs), `status` (estimates), `contactId` (jobs), `jobId` (estimates)

and returns `{ records, page: { limit, offset, total, hasMore } }`. Every result is limited to
the token's company; the token is validated by the same `ace_command_request` check as before.
