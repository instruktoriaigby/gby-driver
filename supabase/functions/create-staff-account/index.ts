const headers = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Cache-Control": "no-store",
};

const roles = new Set(["driver", "master_driver", "instructor", "truck_driver", "truck_master_driver", "truck_instructor"]);
const languages = new Set(["lt", "en", "ru"]);

function reply(code: string, status = 200) {
  return Response.json({ code }, { status, headers });
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response(null, { status: 204, headers });
  if (request.method !== "POST") return reply("failed", 405);

  const authorization = request.headers.get("authorization");
  if (!authorization?.startsWith("Bearer ")) return reply("forbidden", 401);
  const origin = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!origin || !anonKey || !serviceKey) return reply("failed", 503);

  try {
    const access = await fetch(origin + "/rest/v1/rpc/journey_is_admin", {
      method: "POST",
      headers: { authorization, apikey: anonKey, "Content-Type": "application/json" },
      body: "{}",
      signal: AbortSignal.timeout(8000),
    });
    if (access.status === 401 || access.status === 403) return reply("forbidden", 403);
    if (!access.ok) return reply("failed", 503);
    if (await access.json() !== true) return reply("forbidden", 403);

    const body = await request.json().catch(() => null);
    const fullName = typeof body?.full_name === "string" ? body.full_name.trim() : "";
    const email = typeof body?.email === "string" ? body.email.trim().toLowerCase() : "";
    const hiredOn = typeof body?.hired_on === "string" ? body.hired_on : "";
    const lang = body?.lang ?? "lt";
    const date = new Date(hiredOn);
    if (!/^\d{4}-\d{2}-\d{2}$/.test(hiredOn) || !Number.isFinite(date.valueOf())
      || date.toISOString().slice(0, 10) !== hiredOn || hiredOn.startsWith("0000")) return reply("invalidDate", 400);
    if (!fullName || fullName.length > 150 || email.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)
      || typeof body?.password !== "string" || body.password.length < 8 || body.password.length > 72
      || !roles.has(body.role) || !languages.has(lang)) return reply("invalid", 400);

    const created = await fetch(origin + "/auth/v1/admin/users", {
      method: "POST",
      headers: { authorization: "Bearer " + serviceKey, apikey: serviceKey, "Content-Type": "application/json" },
      body: JSON.stringify({
        email,
        password: body.password,
        email_confirm: true,
        user_metadata: { full_name: fullName },
        app_metadata: { gby_staff_account: { full_name: fullName, role: body.role, hired_on: hiredOn, lang } },
      }),
      signal: AbortSignal.timeout(15000),
    });
    if (!created.ok) {
      const error = await created.json().catch(() => null);
      if (["email_exists", "user_already_exists"].includes(error?.code ?? error?.error_code)) return reply("exists", 409);
      if (["weak_password", "validation_failed"].includes(error?.code ?? error?.error_code)) return reply("invalid", 400);
      return reply("failed", 502);
    }
    return reply("created", 201);
  } catch {
    return reply("failed", 502);
  }
});
