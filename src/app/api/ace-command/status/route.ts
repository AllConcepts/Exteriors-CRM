import { NextRequest, NextResponse } from "next/server";
import { aceError, aceRequest, bearerToken } from "@/lib/ace-command";

export async function GET(request: NextRequest) {
  try {
    const result = await aceRequest({ token: bearerToken(request), action: "status" });
    return NextResponse.json(result, { headers: { "Cache-Control": "no-store" } });
  } catch (error) {
    return aceError(error);
  }
}
