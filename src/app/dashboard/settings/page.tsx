"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import { createClient } from "@/lib/supabase/client";

type Connection = {
  id: string;
  name: string;
  scopes: string[];
  created_at: string;
  last_used_at: string | null;
  revoked_at: string | null;
};

const resources = ["contacts", "jobs", "estimates"] as const;

export default function ConnectionsSettingsPage() {
  const supabase = useMemo(() => createClient(), []);
  const [connections, setConnections] = useState<Connection[]>([]);
  const [name, setName] = useState("ACE Command");
  const [scopes, setScopes] = useState<string[]>(resources.flatMap((resource) => [`${resource}:read`]));
  const [token, setToken] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [copied, setCopied] = useState(false);

  const load = useCallback(async () => {
    const { data, error: loadError } = await supabase
      .from("ace_command_connections")
      .select("id,name,scopes,created_at,last_used_at,revoked_at")
      .order("created_at", { ascending: false });
    if (loadError) setError(loadError.message);
    else setConnections((data || []) as Connection[]);
  }, [supabase]);

  useEffect(() => {
    const frame = requestAnimationFrame(() => void load());
    return () => cancelAnimationFrame(frame);
  }, [load]);

  function toggle(scope: string) {
    setScopes((current) => {
      const next = current.includes(scope) ? current.filter((item) => item !== scope) : [...current, scope];
      if (scope.endsWith(":read") && !next.includes(scope)) {
        return next.filter((item) => item !== scope.replace(":read", ":write"));
      }
      if (scope.endsWith(":write") && next.includes(scope)) {
        return [...new Set([...next, scope.replace(":write", ":read")])];
      }
      return next;
    });
  }

  async function issueToken(event: React.FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError("");
    setToken("");
    const { data, error: issueError } = await supabase.rpc("ace_command_issue_token", {
      p_name: name,
      p_scopes: scopes,
    });
    if (issueError) setError(issueError.message);
    else if (typeof data === "string") setToken(data);
    await load();
    setBusy(false);
  }

  async function revoke(id: string) {
    if (!window.confirm("Revoke this ACE Command connection? ACE Command will immediately lose access.")) return;
    setBusy(true);
    setError("");
    const { error: revokeError } = await supabase.rpc("ace_command_revoke_token", { p_connection_id: id });
    if (revokeError) setError(revokeError.message);
    await load();
    setBusy(false);
  }

  return (
    <div className="mx-auto max-w-4xl space-y-8">
      <div>
        <p className="text-sm font-semibold uppercase tracking-wide text-blue-600">Integrations</p>
        <h1 className="mt-1 text-3xl font-bold text-slate-900">ACE Command connection</h1>
        <p className="mt-2 text-slate-600">Issue a revocable token tied to your CRM login. ACE Command never needs your CRM password.</p>
      </div>

      <section className="rounded-xl border border-slate-200 bg-white p-6 shadow-sm">
        <h2 className="text-lg font-semibold text-slate-900">Create a connection</h2>
        <p className="mt-1 text-sm text-slate-600">Read and edit permissions are separate. Edit permission automatically includes read permission.</p>
        <form onSubmit={issueToken} className="mt-5 space-y-5">
          <label className="block text-sm font-medium text-slate-700">
            Connection name
            <input value={name} onChange={(event) => setName(event.target.value)} maxLength={80} required className="mt-1 w-full rounded-lg border border-slate-300 px-3 py-2" />
          </label>
          <div className="grid gap-4 sm:grid-cols-3">
            {resources.map((resource) => (
              <fieldset key={resource} className="rounded-lg border border-slate-200 p-4">
                <legend className="px-1 text-sm font-semibold capitalize text-slate-900">{resource}</legend>
                {["read", "write"].map((permission) => {
                  const scope = `${resource}:${permission}`;
                  return <label key={scope} className="mt-2 flex items-center gap-2 text-sm text-slate-700"><input type="checkbox" checked={scopes.includes(scope)} onChange={() => toggle(scope)} />{permission === "read" ? "Read records" : "Edit approved records"}</label>;
                })}
              </fieldset>
            ))}
          </div>
          <button disabled={busy || scopes.length === 0} className="rounded-lg bg-blue-600 px-4 py-2 text-sm font-semibold text-white hover:bg-blue-700 disabled:opacity-50">Create secure token</button>
        </form>
        {token && <div className="mt-6 rounded-lg border border-amber-300 bg-amber-50 p-4">
          <h3 className="font-semibold text-amber-950">Copy this token now</h3>
          <p className="mt-1 text-sm text-amber-900">It will not be shown again. Paste it only into ACE Command&apos;s secret setup, never into chat or source code.</p>
          <code className="mt-3 block break-all rounded bg-white p-3 text-xs text-slate-800">{token}</code>
          <button onClick={async () => { await navigator.clipboard.writeText(token); setCopied(true); }} className="mt-3 rounded-lg border border-amber-400 px-3 py-2 text-sm font-medium text-amber-950">{copied ? "Copied" : "Copy token"}</button>
        </div>}
        {error && <p role="alert" className="mt-4 rounded-lg bg-red-50 p-3 text-sm text-red-700">{error}</p>}
      </section>

      <section className="rounded-xl border border-slate-200 bg-white p-6 shadow-sm">
        <h2 className="text-lg font-semibold text-slate-900">Your connections</h2>
        <div className="mt-4 space-y-3">
          {connections.map((connection) => <div key={connection.id} className="rounded-lg border border-slate-200 p-4">
            <div className="flex flex-wrap items-center justify-between gap-3">
              <div><h3 className="font-medium text-slate-900">{connection.name}</h3><p className="text-xs text-slate-500">Created {new Date(connection.created_at).toLocaleString()}</p></div>
              <span className={`rounded-full px-2 py-1 text-xs font-medium ${connection.revoked_at ? "bg-red-100 text-red-700" : "bg-green-100 text-green-700"}`}>{connection.revoked_at ? "Revoked" : "Active"}</span>
            </div>
            <p className="mt-3 text-xs text-slate-600">{connection.scopes.join(" · ")}</p>
            <p className="mt-2 text-xs text-slate-500">Last used: {connection.last_used_at ? new Date(connection.last_used_at).toLocaleString() : "Never"}</p>
            {!connection.revoked_at && <button disabled={busy} onClick={() => void revoke(connection.id)} className="mt-3 text-sm font-medium text-red-600 hover:text-red-800">Revoke access</button>}
          </div>)}
          {connections.length === 0 && <p className="text-sm text-slate-500">No ACE Command tokens have been created.</p>}
        </div>
      </section>
    </div>
  );
}
