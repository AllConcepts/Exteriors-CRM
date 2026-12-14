# Connect ACE Command to Exteriors-CRM

This connection gives ACE Command narrow access to contacts, jobs, and estimates without sharing a CRM password or exposing a privileged database key.

## Security model

- A token is created by a signed-in CRM user and is bound to that user.
- Only the token's SHA-256 hash is stored in the CRM database. The raw token is shown once.
- Read and edit scopes are separate. Edit scope also requires read scope.
- Tokens can be revoked at any time from **Dashboard → Connections**.
- Only contacts, jobs, and estimates are available. Deletes, arbitrary fields, sending estimates, signatures, payments, and other tables are not exposed.
- Every edit requires a unique request ID. Reusing that ID with a different change is rejected.
- Every successful edit stores the changed before-and-after values in `ace_command_audit`.
- The API functions use a fixed search path and explicit field allowlists. Public callers cannot read the token table or audit table.

## 1. Apply the database change

Open the SQL editor for the existing database used by Exteriors-CRM. Run the complete contents of:

```text
supabase/002_ace_command_connection.sql
```

Run it once. This creates the token, request, and audit tables plus the narrowly scoped access functions. It does not change existing CRM records.

## 2. Deploy the CRM

Merge the reviewed connection branch into the branch Vercel deploys. Confirm the Vercel deployment finishes successfully. No new Vercel environment variable is needed on the CRM: it continues using its existing public URL and anonymous key, while the database functions enforce token access.

## 3. Create the ACE Command token

1. Sign in to Exteriors-CRM.
2. Open **Dashboard → Connections**.
3. Name the connection `ACE Command`.
4. Select read access for contacts, jobs, and estimates. Add edit access only for the record types ACE Command should change.
5. Select **Create secure token** and copy it immediately. It cannot be recovered later.

## 4. Add the token to ACE Command

Store the copied value as the ACE Command server secret named:

```text
ACE_PLATFORMS_API_TOKEN
```

The CRM address defaults to `https://app.aceplatforms.com`. If that changes, set `ACE_PLATFORMS_CRM_URL` to the new HTTPS origin. Never put either value in browser code, chat, GitHub, or CRM records.

## 5. Verify

ACE Command checks the token status and then reads the three authorized record lists. A successful response is required before the integration is shown as connected.

Every edit follows this sequence:

1. Read the current CRM record.
2. Prepare only the changed allowlisted fields.
3. Show the owner the exact before-and-after values.
4. Wait for an unexpired owner approval.
5. Send the approved change with its stored request ID.
6. Verify the returned record matches the approved values.
7. Record the outcome in both systems.

Revoke the token in the CRM to stop all ACE Command access immediately.
