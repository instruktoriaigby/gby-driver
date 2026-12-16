const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Cache-Control": "no-store",
};

const fleetOrigin = "https://integration.fleethand.com";
const normalizePlate = (value: unknown) => String(value ?? "").toUpperCase().replace(/[\s-]/g, "");
const vilniusTime = new Intl.DateTimeFormat("sv-SE", {
  dateStyle: "short", timeStyle: "medium", timeZone: "Europe/Vilnius", hourCycle: "h23",
});

function reply(body: Record<string, unknown>, status = 200) {
  return Response.json(body, { status, headers: cors });
}

function isDate(value: unknown): value is string {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const date = new Date(value);
  return Number.isFinite(date.valueOf()) && date.toISOString().slice(0, 10) === value;
}

function localTimestamp(value: unknown, day: string) {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}T(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d)?$/.test(value)
    || !value.startsWith(day + "T")) return null;
  return value.length === 16 ? value + ":00" : value;
}

function metric(value: unknown) {
  if ((typeof value !== "number" && typeof value !== "string") || String(value).trim() === "") return null;
  const number = Number(value);
  return Number.isFinite(number) && number >= 0 ? number : null;
}

function periodMetrics(payload: {
  entries?: { group?: string; fuelLevelAtStart?: unknown; fuelLevelAtEnd?: unknown }[];
  totals?: Record<string, unknown>;
} | undefined, from: string, till: string) {
  if (!Array.isArray(payload?.entries) || !payload.entries.length || !payload.totals) return null;
  const totals = payload.totals;
  const odometer = metric(totals.totalOdometerDistance);
  const gps = metric(totals.totalGpsDistance);
  const useGps = gps != null && (odometer == null || (odometer === 0 && gps > 0));
  const counterRate = metric(totals.totalOdometerCounterFuelUsage) || null;
  const periodRate = metric(totals.totalOdometerFuelUsage) || null;
  const fuelL100 = counterRate ?? periodRate;
  const distanceKm = useGps ? gps : odometer;
  const odometerStartKm = metric(totals.firstOdometerAtStart);
  const odometerEndKm = metric(totals.lastOdometerAtEnd);
  const startFuelLiters = metric(totals.fuelLevelAtStart)
    ?? metric(payload.entries.find(entry => entry?.group === from)?.fuelLevelAtStart);
  const endFuelLiters = metric(totals.fuelLevelAtEnd)
    ?? metric(payload.entries.findLast(entry => entry?.group === till)?.fuelLevelAtEnd);
  const odometerSpanKm = odometerStartKm != null && odometerStartKm > 0
    && odometerEndKm != null && odometerEndKm >= odometerStartKm ? odometerEndKm - odometerStartKm : null;
  if (distanceKm == null && odometerSpanKm == null && fuelL100 == null && startFuelLiters == null && endFuelLiters == null) return null;
  return {
    distanceKm, distanceSource: useGps ? "gps" : "odometer", startFuelLiters, endFuelLiters, fuelL100,
    odometerStartKm, odometerEndKm, odometerSpanKm,
    consumedFuelLiters: metric(totals.totalConsumedFuel),
    fuelRateSource: counterRate == null ? "period" : "counter",
  };
}

async function fleethandGet(path: string, headers: HeadersInit, params?: URLSearchParams) {
  const url = new URL(path, fleetOrigin);
  if (params) url.search = params.toString();
  const response = await fetch(url, { headers, redirect: "error", signal: AbortSignal.timeout(20_000) });
  if (!response.ok) throw new Error("Fleethand HTTP " + response.status);
  return await response.json();
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (request.method !== "POST") return reply({ code: "methodNotAllowed" }, 405);

  const authorization = request.headers.get("authorization");
  if (!authorization?.startsWith("Bearer ")) return reply({ code: "unauthorized" }, 401);
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const publishableKey = Deno.env.get("SUPABASE_ANON_KEY");
  if (!supabaseUrl || !publishableKey) return reply({ code: "fleetNotConfigured" }, 503);

  try {
    const authHeaders = { authorization, apikey: publishableKey, "Content-Type": "application/json" };
    const access = await fetch(supabaseUrl + "/rest/v1/rpc/journey_is_admin", {
      method: "POST",
      headers: authHeaders,
      body: "{}",
      signal: AbortSignal.timeout(8_000),
    });
    if (access.status === 401 || access.status === 403) return reply({ code: "forbidden" }, 403);
    if (!access.ok) return reply({ code: "fleetNotConfigured" }, 503);
    const isAdmin = await access.json() === true;
    let body = await request.json().catch(() => null);
    if (!isAdmin) {
      const id = body?.journeyId;
      if (typeof id !== "string" || !/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(id)) {
        return reply({ code: "forbidden" }, 403);
      }
      const source = await fetch(supabaseUrl + "/rest/v1/rpc/journey_fleet_review_trip", {
        method: "POST", headers: authHeaders, body: JSON.stringify({ p_id: id }),
        signal: AbortSignal.timeout(8_000),
      });
      if (source.status === 401 || source.status === 403) return reply({ code: "forbidden" }, 403);
      if (!source.ok) return reply({ code: "fleetNotConfigured" }, 503);
      const trip = await source.json();
      if (!trip?.truck_number) return reply({ code: "forbidden" }, 403);
      const fromAt = vilniusTime.format(new Date(trip.started_at)).replace(" ", "T");
      const tillAt = vilniusTime.format(new Date(trip.ended_at ?? Date.now())).replace(" ", "T");
      body = { truck: trip.truck_number, from: fromAt.slice(0, 10), till: tillAt.slice(0, 10), fromAt, tillAt };
    }
    if (typeof body?.truck !== "string" || !/^[A-Z0-9]{2,20}$/.test(body.truck)
      || !isDate(body.from) || !isDate(body.till) || body.from > body.till) {
      return reply({ code: "invalidLookup" }, 400);
    }
    const exactPeriod = body.fromAt != null || body.tillAt != null;
    const fromAt = localTimestamp(body.fromAt, body.from);
    const tillAt = localTimestamp(body.tillAt, body.till);
    if (exactPeriod && (!fromAt || !tillAt || fromAt >= tillAt)) return reply({ code: "invalidLookup" }, 400);
    const tooLong = fromAt && tillAt && (Date.parse(tillAt + "Z") - Date.parse(fromAt + "Z")) > 90 * 86_400_000;

    const apiKey = Deno.env.get("FLEETHAND_API_KEY")?.trim();
    const externalId = Deno.env.get("FLEETHAND_EXTERNAL_ID")?.trim();
    if (!apiKey || !externalId) return reply({ code: "fleetNotConfigured" }, 503);
    const headers = { apiKey, externalId, Accept: "application/json" };

    const vehicles = (await fleethandGet("/api/vehicle", headers))?.payload;
    if (!Array.isArray(vehicles)) return reply({ code: "fleetError" }, 502);
    const matches = vehicles.filter(vehicle => vehicle && vehicle.fakeVehicle !== true
      && [vehicle.licensePlateNumber, vehicle.plateNumber].some(plate => normalizePlate(plate) === body.truck));
    if (!matches.length) return reply({ code: "fleetTruckMissing" }, 404);
    if (matches.length > 1) return reply({ code: "fleetTruckAmbiguous" }, 409);

    const [{ vehicleId, vinCode, imei }] = matches;
    const params = new URLSearchParams({ from: body.from, till: body.till });
    if (vinCode) params.set("vinCode", String(vinCode));
    else if (imei) params.set("deviceKey", String(imei));
    const periodParams = !tooLong && imei && fromAt && tillAt ? new URLSearchParams({
      from: fromAt, till: tillAt, deviceKey: String(imei), groupType: "DAY",
    }) : null;
    const [eco, latest, period] = await Promise.allSettled([
      vinCode || imei ? fleethandGet("/api/eco/vehicle", headers, params) : Promise.resolve(null),
      fleethandGet("/api/latest-position", headers),
      periodParams ? fleethandGet("/api/report/period-summary", headers, periodParams) : Promise.resolve(null),
    ]);
    const total = eco.status === "fulfilled" ? eco.value?.payload?.totalData : null;
    const ecoScore = metric(total?.averageScore);
    const periodData = period.status === "fulfilled" ? periodMetrics(period.value?.payload, body.from, body.till) : null;
    const fuelL100 = periodData?.fuelL100 ?? metric(total?.fuelUsage);
    const fuelRateSource = periodData?.fuelL100 != null ? periodData.fuelRateSource : "eco";
    const periodStatus = tooLong ? "tooLong" : !imei ? "noDevice" : period.status === "rejected"
      ? "requestFailed" : periodData ? "available" : "noData";
    const positions = latest.status === "fulfilled" && Array.isArray(latest.value?.payload)
      ? latest.value.payload : [];
    const position = vehicleId == null ? null : positions.find(row => row && String(row.vehicleId) === String(vehicleId));
    const odometer = metric(position?.odometer);
    const time = position?.time;
    const latestOdometer = odometer != null && odometer > 0 && typeof time === "string"
      && /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:?\d{2})?$/.test(time)
      ? { km: odometer, time } : null;
    if (ecoScore == null && fuelL100 == null && !latestOdometer && !exactPeriod) {
      if (eco.status === "rejected") throw eco.reason;
      if (latest.status === "rejected") throw latest.reason;
      return reply({ code: "fleetNoData" }, 404);
    }
    return reply({ ecoScore, fuelL100, fuelRateSource, latestOdometer, period: periodData, periodStatus });
  } catch (error) {
    if (error instanceof Error && /^Fleethand HTTP \d{3}$/.test(error.message)) console.error(error.message);
    return reply({ code: "fleetError" }, 502);
  }
});
