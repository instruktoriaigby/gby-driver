import nodemailer from "npm:nodemailer@7.0.12";
import { accountingCsv, defaultAccountingColumns, payrollColumns } from "../../../pages/js/keliones-accounting.js";
import { journeyReportHtml } from "../../../pages/js/keliones-pdf.js";
import { driverWarningHtml } from "../../../pages/js/keliones-incident-warnings.js";
import { accountingMailSummary, reportReviewSummary } from "./summaries.js";

type ApprovalType = "personal_expense" | "expense_review" | "fine" | "start_date" | "start_fuel" | "report_review" | "manager_fine";
type Delivery = {
  id: string; lease: string; kind: ApprovalType; recipient: string; cc?: string[]; source_id?: string; manual?: boolean;
};
type PayrollDelivery = {
  id: string;
  lease: string;
  recipient: string;
  fleet: "truck" | "car_transporter";
  reports: Parameters<typeof accountingCsv>[0];
};

const messages: Record<ApprovalType, [string, string]> = {
  personal_expense: [
    "Patvirtinti asmeninėmis lėšomis apmokėtą išlaidą",
    "Kelionės lape pateikta asmeninėmis lėšomis apmokėta išlaida. Peržiūrėkite ją skiltyje „Išlaidų ir baudų tvirtinimas“.",
  ],
  expense_review: [
    "Patvirtinti vairuotojo išlaidą",
    "Kelionės lape pateikta asmeninėmis lėšomis apmokėta išlaida. Peržiūrėkite ją skiltyje „Išlaidų ir baudų tvirtinimas“.",
  ],
  fine: [
    "Patvirtinti vairuotojo baudą",
    "Kelionės lape pateikta bauda. Peržiūrėkite ją skiltyje „Išlaidų ir baudų tvirtinimas“.",
  ],
  manager_fine: [
    "Priimti sprendimą dėl vairuotojo baudos",
    "Atidarykite nuorodą, prisijunkite prie GBY Driver ir patvirtinkite arba atmeskite baudos kompensavimą.",
  ],
  start_date: [
    "Patvirtinti reiso pradžios išimtį",
    "Kelionės lape prašoma patvirtinti reiso pradžios datą. Peržiūrėkite ją skiltyje „Reiso pradžios išimčių tvirtinimas“.",
  ],
  start_fuel: [
    "Patvirtinti pradinio kuro likučio patikslinimą",
    "Vairuotojas pateikė pradinio kuro likučio patikslinimą. Peržiūrėkite jį skiltyje „Pradinio kuro likučio patvirtinimai“.",
  ],
  report_review: [
    "Patvirtinti užbaigto reiso ataskaitą",
    "Vairuotojas užbaigė reisą. Skiltyje „Reisai“ pasirinkite nepatvirtintą ataskaitą ir ją peržiūrėkite.",
  ],
};

const respond = (status: number, payload: object) => Response.json(payload, { status });

async function sameSecret(provided: string, configured: string) {
  const encoder = new TextEncoder();
  const digest = (value: string) => crypto.subtle.digest("SHA-256", encoder.encode(value));
  const [incoming, expected] = await Promise.all([digest(provided), digest(configured)]);
  const first = new Uint8Array(incoming);
  const second = new Uint8Array(expected);
  return first.reduce((diff, byte, index) => diff | (byte ^ second[index]), 0) === 0;
}

function applicationLink(delivery: Delivery) {
  try {
    const url = new URL(Deno.env.get("JOURNEY_APPROVAL_APP_URL") || "");
    if (url.protocol !== "https:" || url.username || url.password) return "";
    if (["personal_expense", "expense_review", "fine", "manager_fine"].includes(delivery.kind) && delivery.source_id) {
      url.searchParams.set("journeyApproval", delivery.source_id);
    } else if (delivery.kind === "report_review") {
      url.searchParams.set("page", "keliones-lapas");
    }
    return url.href;
  } catch {
    return "";
  }
}

function fuelNormFor(mode: string) {
  const key = mode === "truck" ? "JOURNEY_TRUCK_FUEL_NORM_L100"
    : mode === "car_transporter" ? "JOURNEY_CAR_TRANSPORTER_FUEL_NORM_L100" : null;
  const norm = key ? Number(Deno.env.get(key)) : NaN;
  return Number.isFinite(norm) && norm > 0 ? norm : null;
}

function payrollAttachments(delivery: PayrollDelivery) {
  const truck = delivery.fleet === "truck";
  const columns = truck ? [...defaultAccountingColumns, ...payrollColumns] : defaultAccountingColumns;
  const attachments = [{
    filename: "keliones-lapai-buhalterijai.csv",
    content: accountingCsv(delivery.reports, columns),
    contentType: "text/csv; charset=utf-8",
  }];
  if (!truck) {
    const appLink = applicationLink({ id: "", lease: "", recipient: "", kind: "report_review" });
    if (!appLink) throw new Error("approval_link_unconfigured");
    const logo = new URL("assets/gby-letterhead-logo.png", appLink).href;
    const reports = delivery.reports.map((report: PayrollDelivery["reports"][number]) => ({
      ...report,
      journey: { ...report.journey, co_driver_name: report.secondary_driver ?? report.journey.co_driver_name,
        journey_bonus_summary: report.bonuses },
      fuel_purchased: report.expenses.filter((item: { expense_type: string }) => item.expense_type === "fuel")
        .reduce((sum: number, item: { quantity_liters: number | null }) => sum + Number(item.quantity_liters ?? 0), 0),
    }));
    attachments.push({
      filename: "uzdarytu-reisu-ataskaitos.html",
      content: journeyReportHtml(reports, undefined, (journey, name) => name === journey.driver_name
        ? driverWarningHtml({ conduct_comment: journey.conduct_comment }, () => "Pažymėtas sukčiavimo atvejis", true)
        : "", logo),
      contentType: "text/html; charset=utf-8",
    });
  }
  return attachments;
}

Deno.serve(async (request) => {
  if (request.method !== "POST") return respond(405, { code: "method_not_allowed" });
  const secret = Deno.env.get("JOURNEY_APPROVAL_JOB_SECRET") ?? "";
  const supplied = request.headers.get("x-journey-approval-secret") ?? "";
  if (!secret || !supplied || !(await sameSecret(supplied, secret))) {
    return respond(401, { code: "unauthorized" });
  }

  const projectUrl = Deno.env.get("SUPABASE_URL");
  const databaseKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const host = Deno.env.get("SMTP_HOST");
  const user = Deno.env.get("SMTP_USER");
  const pass = Deno.env.get("SMTP_PASSWORD");
  const from = Deno.env.get("SMTP_FROM_EMAIL") || user;
  const configuredPort = Number(Deno.env.get("SMTP_PORT") || "465");
  // Hosted Edge Functions block SMTP ports 25 and 587.
  const port = configuredPort === 25 || configuredPort === 587 ? 465 : configuredPort;
  const secureSetting = Deno.env.get("SMTP_SECURE");
  const secure = port === 465 || ["true", "1"].includes(secureSetting?.toLowerCase() ?? "");
  if (!projectUrl || !databaseKey || !host || !user || !pass || !from?.includes("@")
    || !Number.isInteger(port) || port < 1 || port > 65535) {
    return respond(503, { code: "mail_not_configured" });
  }

  async function rpc(name: string, args: object = {}) {
    const result = await fetch(projectUrl + "/rest/v1/rpc/" + name, {
      method: "POST",
      headers: {
        apikey: databaseKey!,
        Authorization: "Bearer " + databaseKey,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(args),
      signal: AbortSignal.timeout(8000),
    });
    if (!result.ok) throw new Error("approval_mail_rpc_failed");
    const content = await result.text();
    return content ? JSON.parse(content) : null;
  }

  const transport = {
    host, port, secure, requireTLS: !secure, auth: { user, pass },
    connectionTimeout: 5000, greetingTimeout: 5000, socketTimeout: 12000,
  };
  if (request.headers.get("x-journey-approval-action") === "verify-smtp") {
    const mail = nodemailer.createTransport(transport);
    try {
      await mail.verify();
      return respond(200, { verified: true });
    } catch {
      return respond(503, { code: "smtp_unavailable" });
    } finally {
      mail.close();
    }
  }

  let deliveries: Delivery[];
  try {
    deliveries = await rpc("journey_claim_approval_mail");
  } catch {
    return respond(503, { code: "queue_unavailable" });
  }
  let payroll: PayrollDelivery[] = [];
  try {
    payroll = await rpc("journey_payroll_mail_claim");
  } catch {
    console.warn("Payroll email queue unavailable");
  }
  if (!deliveries.length && !payroll.length) return respond(200, { accepted: 0 });

  const mail = nodemailer.createTransport({ ...transport, pool: true, maxConnections: 2 });
  const fromName = Deno.env.get("SMTP_FROM_NAME") || "GBY Driver";
  let accepted = 0;
  let unconfirmed = 0;
  try {
    await Promise.all(deliveries.map(async (delivery) => {
      let sent = false;
      try {
        const [subject, content] = messages[delivery.kind];
        const link = applicationLink(delivery);
        if (delivery.manual && (!link || !delivery.source_id)) throw new Error("approval_link_unconfigured");
        const body = delivery.manual && delivery.kind === "personal_expense"
          ? "Atidarykite nuorodą, prisijunkite prie GBY Driver ir patvirtinkite arba atmeskite išlaidos kompensavimą."
          : content;
        const report = delivery.kind === "report_review"
          ? await rpc("journey_report_review_mail_details", { p_id: delivery.id, p_lease: delivery.lease })
          : null;
        if (delivery.kind === "report_review" && !report) throw new Error("report_mail_details_unavailable");
        const response = await mail.sendMail({
          from: { name: fromName, address: from },
          to: { name: "", address: delivery.recipient },
          cc: delivery.cc?.map(address => ({ name: "", address })),
          subject: "GBY Driver – " + subject,
          text: [report ? reportReviewSummary(report, fuelNormFor(report.journey.transport_mode)) : "", body, link]
            .filter(Boolean).join("\n\n"),
          messageId: "<journey-approval-" + delivery.id + "@" + from.split("@").at(-1) + ">",
        });
        const recipients = [delivery.recipient, ...(delivery.cc ?? [])];
        const acceptedAddresses = new Set(response.accepted.map(address => String(address).toLowerCase()));
        sent = recipients.every(address => acceptedAddresses.has(address.toLowerCase()));
        if (sent) accepted++;
      } catch {
        console.warn("Approval email transport failed", delivery.id);
      }
      try {
        await rpc("journey_complete_approval_mail", { p_id: delivery.id, p_lease: delivery.lease, p_sent: sent });
      } catch {
        unconfirmed++;
        console.warn("Approval email queue update failed", delivery.id);
      }
    }));
    await Promise.all(payroll.map(async (delivery) => {
      let sent = false;
      try {
        const response = await mail.sendMail({
          from: { name: fromName, address: from },
          to: { name: "", address: delivery.recipient },
          subject: "GBY Driver – Uždarytų reisų ataskaitos",
          text: [
            accountingMailSummary(delivery.reports),
            delivery.fleet === "truck" ? "Prisegame uždarytų vilkikų reisų CSV suvestinę."
              : "Prisegame uždarytų autovežių reisų CSV suvestinę ir spausdinamas ataskaitas.",
          ].join("\n\n"),
          messageId: "<journey-payroll-" + delivery.id + "@" + from.split("@").at(-1) + ">",
          attachments: payrollAttachments(delivery),
        });
        sent = response.accepted.some(address => String(address).toLowerCase() === delivery.recipient);
        if (sent) accepted++;
      } catch {
        console.warn("Payroll email transport or attachment generation failed", delivery.id);
      }
      try {
        await rpc("journey_payroll_mail_complete", { p_id: delivery.id, p_lease: delivery.lease, p_sent: sent });
      } catch {
        unconfirmed++;
        console.warn("Payroll email queue update failed", delivery.id);
      }
    }));
  } finally {
    mail.close();
  }
  return respond(unconfirmed ? 503 : 200, { accepted, unconfirmed });
});
