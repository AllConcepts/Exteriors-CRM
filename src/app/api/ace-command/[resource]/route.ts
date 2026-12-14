import { NextRequest, NextResponse } from "next/server";
import { ACE_RESOURCES, aceError, aceRequest, bearerToken, validUuid, type AceResource } from "@/lib/ace-command";

type Context = { params: Promise<{ resource: string }> };

function resourceOrError(value: string): AceResource {
  if (!(ACE_RESOURCES as readonly string[]).includes(value)) throw new Error("ACE_COMMAND_INVALID_ACTION");
  return value as AceResource;
}

export async function GET(request: NextRequest, context: Context) {
  try {
    const resource = resourceOrError((await context.params).resource);
    const params = request.nextUrl.searchParams;
    const id = params.get("id");
    if (id && !validUuid(id)) throw new Error("ACE_COMMAND_INVALID_RECORD");
    const result = await aceRequest({
      token: bearerToken(request),
      action: id ? "get" : "list",
      resource,
      id,
      payload: id ? {} : {
        search: params.get("search") || undefined,
        contactId: params.get("contactId") || undefined,
        jobId: params.get("jobId") || undefined,
        stage: params.get("stage") || undefined,
        status: params.get("status") || undefined,
        limit: params.get("limit") || "50",
      },
    });
    return NextResponse.json(result, { headers: { "Cache-Control": "no-store" } });
  } catch (error) {
    return aceError(error);
  }
}

export async function PATCH(request: NextRequest, context: Context) {
  try {
    const resource = resourceOrError((await context.params).resource);
    const body = await request.json() as { id?: unknown; requestId?: unknown; updates?: unknown };
    if (!validUuid(body.id) || !validUuid(body.requestId)
      || !body.updates || typeof body.updates !== "object" || Array.isArray(body.updates)
      || Object.keys(body.updates).length === 0 || Object.keys(body.updates).length > 20) {
      throw new Error("ACE_COMMAND_INVALID_UPDATE");
    }
    const result = await aceRequest({
      token: bearerToken(request),
      action: "update",
      resource,
      id: body.id,
      requestId: body.requestId,
      payload: body.updates as Record<string, unknown>,
    });
    return NextResponse.json(result, { headers: { "Cache-Control": "no-store" } });
  } catch (error) {
    return aceError(error);
  }
}
