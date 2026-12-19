import { NextRequest, NextResponse } from "next/server";
import { createClient } from "@/lib/supabase/server";

export const ACE_RESOURCES = ["contacts", "jobs", "estimates"] as const;
export type AceResource = (typeof ACE_RESOURCES)[number];

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function bearerToken(request: NextRequest) {
  const authorization = request.headers.get("authorization") || "";
  return authorization.startsWith("Bearer ") ? authorization.slice(7) : "";
}

export async function aceRequest(input: {
  token: string;
  action: "status" | "list" | "get" | "update";
  resource?: string;
  id?: string | null;
  payload?: Record<string, unknown>;
  requestId?: string | null;
}) {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("ace_command_request", {
    p_token: input.token,
    p_action: input.action,
    p_resource: input.resource || "",
    p_id: input.id || null,
    p_payload: input.payload || {},
    p_request_id: input.requestId || null,
  });
  if (error) throw error;
  return data;
}

/** Text search and paging. Token, company and permission checks happen inside the database function. */
export async function aceSearch(input: { token: string; resource: string; payload: Record<string, string> }) {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("ace_command_search", {
    p_token: input.token,
    p_resource: input.resource,
    p_payload: input.payload,
  });
  if (error) throw error;
  return data;
}

export function validUuid(value: unknown): value is string {
  return typeof value === "string" && UUID.test(value);
}

export function aceError(error: unknown) {
  const message = error instanceof Error ? error.message : String(error);
  console.error("ACE Command request rejected:", message);
  if (message.includes("ACE_COMMAND_UNAUTHORIZED")) {
    return NextResponse.json({ error: "The ACE Command token is invalid, revoked, or no longer belongs to an active CRM user." }, { status: 401 });
  }
  if (message.includes("ACE_COMMAND_FORBIDDEN")) {
    return NextResponse.json({ error: "This token does not have the required read or edit permission." }, { status: 403 });
  }
  if (message.includes("ACE_COMMAND_NOT_FOUND")) {
    return NextResponse.json({ error: "The requested CRM record was not found." }, { status: 404 });
  }
  if (message.includes("ACE_COMMAND_REQUEST_CONFLICT")) {
    return NextResponse.json({ error: "This request ID was already used for a different change." }, { status: 409 });
  }
  return NextResponse.json({ error: "The CRM rejected the request. Check the record ID, fields, values, and request ID." }, { status: 400 });
}
