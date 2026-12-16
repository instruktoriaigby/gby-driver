const encoder = new TextEncoder();
const sheetPath = /^\/spreadsheets\/(?:u\/\d+\/)?d\/([\w-]{1,256})(?:\/|$)/;
const timestampPattern = /^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d{1,6})?)?(?:Z|[+-]\d{2}:\d{2})?$/;

function parseSheetLink(value: unknown) {
  if (typeof value !== "string" || value.length > 1024) return null;
  try {
    const url = new URL(value.trim());
    if (url.origin !== "https://docs.google.com" || url.username || url.password) return null;
    const spreadsheetId = url.pathname.match(sheetPath)?.[1];
    const gid = new URLSearchParams(url.hash.slice(1)).get("gid") ?? url.searchParams.get("gid");
    if (!spreadsheetId || !gid || !/^\d{1,10}$/.test(gid)) return null;
    return { spreadsheetId, gid: String(Number(gid)) };
  } catch {
    return null;
  }
}

async function sameSecret(expected: string, received: string) {
  const digest = async (value: string) =>
    new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(value)));
  const [a, b] = await Promise.all([digest(expected), digest(received)]);
  return a.reduce((difference, byte, index) => difference | (byte ^ b[index]), 0) === 0;
}

const respond = (status: number, code: string) => Response.json({ code }, { status });

Deno.serve(async (request) => {
  if (request.method !== "POST") return respond(405, "method_not_allowed");
  const expected = Deno.env.get("TASK_SHEETS_IMPORT_SECRET");
  const received = request.headers.get("x-task-sheets-secret");
  if (!expected || !received || !(await sameSecret(expected, received))) return respond(401, "unauthorized");

  const projectUrl = Deno.env.get("SUPABASE_URL");
  const databaseKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!projectUrl || !databaseKey) return respond(503, "import_not_configured");

  let payload: Record<string, unknown>;
  try {
    const body = await request.text();
    if (body.length > 4096) return respond(413, "payload_too_large");
    payload = JSON.parse(body);
    if (!payload || typeof payload !== "object" || Array.isArray(payload)) return respond(400, "invalid_body");
  } catch {
    return respond(400, "invalid_body");
  }

  const sheet = parseSheetLink(payload.sheet_url);
  const name = typeof payload.driver_name === "string" ? payload.driver_name.trim() : "";
  const timestamp = typeof payload.submitted_at === "string" ? payload.submitted_at.trim() : "";
  const score = typeof payload.score === "string" || typeof payload.score === "number"
    ? String(payload.score).trim()
    : "";
  if (!sheet) return respond(400, "invalid_sheet_url");
  if (!name || name.length > 200) return respond(400, "invalid_driver_name");
  if (!timestampPattern.test(timestamp)) return respond(400, "invalid_timestamp");
  if (score.length > 40 || !/^\d+(?:[.,]\d+)?(?:\s*(?:%|\/\s*\d+(?:[.,]\d+)?))?$/.test(score)) {
    return respond(400, "invalid_score");
  }

  try {
    const response = await fetch(projectUrl + "/rest/v1/rpc/task_sheets_import_result", {
      method: "POST",
      headers: { apikey: databaseKey, Authorization: "Bearer " + databaseKey, "Content-Type": "application/json" },
      body: JSON.stringify({
        p_spreadsheet_id: sheet.spreadsheetId,
        p_worksheet_gid: sheet.gid,
        p_driver_name: name,
        p_submitted_at: timestamp,
        p_score: score,
      }),
      signal: AbortSignal.timeout(8000),
    });
    if (!response.ok) {
      console.error("task_sheets_import_result", response.status);
      return respond(502, "database_error");
    }
    const result = await response.json();
    switch (result) {
      case "imported":
      case "unchanged":
        return respond(200, result);
      case "task_not_found":
        return respond(404, result);
      case "ambiguous_task":
      case "ambiguous_timestamp":
        return respond(409, result);
      case "invalid_timestamp":
        return respond(400, result);
      default:
        return respond(502, "database_error");
    }
  } catch {
    return respond(502, "database_error");
  }
});
