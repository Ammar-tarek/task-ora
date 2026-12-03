// supabase/functions/send-fcm-notification/index.ts
// Sends an FCM push (HTTP v1 API) for every INSERT into public.notifications.
// Called by the notifications_fcm_push trigger (pg_net).
//
// v2 (2026-12):
//  • Sends to EVERY device of the recipient: public.user_push_tokens rows plus
//    the legacy profiles.fcm_token (older app versions still write only that).
//    Before, a user on phone + PC browser got pushes on one device only.
//  • Dead tokens (UNREGISTERED / NOT_FOUND / invalid) are deleted per device
//    instead of wiping the user's only token.
//  • Web: webpush headers (Urgency: high, TTL) so browsers deliver promptly,
//    the TaskOra icon, and a click link back to the app.
//  • The Google OAuth access token is cached while the function stays warm
//    (it was re-signed and re-fetched for every single notification).

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";

interface ServiceAccount {
  project_id: string;
  client_email: string;
  private_key: string;
}

interface NotificationRecord {
  id: string;
  recipient_id: string;
  title: string;
  body: string;
  type?: string;
  reference_type?: string;
  reference_id?: string;
}

interface WebhookPayload {
  type: "INSERT" | "UPDATE" | "DELETE";
  table: string;
  schema: string;
  record: NotificationRecord;
  old_record: NotificationRecord | null;
}

// Public web app (Cloudflare Pages) — used for the web push icon + click link.
const WEB_APP_URL = "https://task-ora.pages.dev";

// ── Google OAuth2 access token (cached while warm) ───────────────────────────

let cachedToken: { value: string; expiresAt: number } | null = null;

async function getAccessToken(serviceAccount: ServiceAccount): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cachedToken && cachedToken.expiresAt - 300 > now) return cachedToken.value;

  const header = { alg: "RS256", typ: "JWT" };
  const claimSet = {
    iss: serviceAccount.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    exp: now + 3600,
    iat: now,
  };

  const base64UrlEncode = (str: string): string =>
    btoa(str).replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");

  const unsignedJwt = `${base64UrlEncode(JSON.stringify(header))}.${base64UrlEncode(
    JSON.stringify(claimSet),
  )}`;

  const pemContents = serviceAccount.private_key
    .replace(/\\n/g, "\n")
    .replace("-----BEGIN PRIVATE KEY-----", "")
    .replace("-----END PRIVATE KEY-----", "")
    .replace(/\s/g, "");
  const binaryDer = Uint8Array.from(atob(pemContents), (c) => c.charCodeAt(0));

  const key = await crypto.subtle.importKey(
    "pkcs8",
    binaryDer.buffer,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    key,
    new TextEncoder().encode(unsignedJwt),
  );
  const signedJwt = `${unsignedJwt}.${base64UrlEncode(
    String.fromCharCode(...new Uint8Array(signature)),
  )}`;

  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: signedJwt,
    }),
  });
  if (!response.ok) {
    throw new Error(`OAuth2 token exchange failed: ${await response.text()}`);
  }
  const data = await response.json();
  cachedToken = {
    value: data.access_token,
    expiresAt: now + (Number(data.expires_in) || 3600),
  };
  return cachedToken.value;
}

// ── Helpers ──────────────────────────────────────────────────────────────────

const HR_TYPES = new Set([
  "attendance_alert",
  "attendance_checkin",
  "attendance_checkout",
  "attendance_approved",
  "penalty_applied",
  "penalty_created",
  "expense_created",
  "expense_approved",
  "expense_rejected",
  "role_changed",
  "team_changed",
  "announcement_created",
]);

function buildMessage(token: string, record: NotificationRecord) {
  const channelId = HR_TYPES.has(record.type || "") ? "cbtodo_hr" : "cbtodo_tasks";
  return {
    message: {
      token,
      notification: {
        title: record.title,
        body: record.body || "",
      },
      data: {
        id: record.id || "",
        type: record.type || "system",
        reference_type: record.reference_type || "",
        reference_id: record.reference_id || "",
        click_action: "FLUTTER_NOTIFICATION_CLICK",
      },
      android: {
        priority: "HIGH",
        notification: {
          sound: "default",
          channel_id: channelId,
          click_action: "FLUTTER_NOTIFICATION_CLICK",
        },
      },
      apns: {
        headers: { "apns-priority": "10" },
        payload: { aps: { sound: "default", "content-available": 1 } },
      },
      webpush: {
        headers: { Urgency: "high", TTL: "86400" },
        notification: {
          icon: `${WEB_APP_URL}/icons/Icon-192.png`,
          badge: `${WEB_APP_URL}/favicon.png`,
          tag: record.id || undefined, // same row never stacks twice
        },
        fcm_options: { link: `${WEB_APP_URL}/` },
      },
    },
  };
}

/** True when FCM says this token will never work again. */
function isDeadToken(status: number, result: any): boolean {
  const code = result?.error?.details?.find?.((d: any) => d?.errorCode)?.errorCode ||
    result?.error?.status;
  return status === 404 || code === "UNREGISTERED" || code === "NOT_FOUND" ||
    (code === "INVALID_ARGUMENT" &&
      String(result?.error?.message || "").toLowerCase().includes("token"));
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });

// ── Entry point ──────────────────────────────────────────────────────────────

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", {
      headers: {
        "Access-Control-Allow-Origin": "*",
        "Access-Control-Allow-Methods": "POST, OPTIONS",
        "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
      },
    });
  }

  try {
    const payload: WebhookPayload = await req.json();
    const record = payload.record || (payload as unknown as NotificationRecord);
    if (!record || !record.recipient_id || !record.title) {
      return json({ error: "Missing required notification fields" }, 400);
    }

    const serviceAccountEnv = Deno.env.get("FIREBASE_SERVICE_ACCOUNT");
    if (!serviceAccountEnv) {
      console.error("FIREBASE_SERVICE_ACCOUNT env variable is missing");
      return json({ error: "FIREBASE_SERVICE_ACCOUNT secret not configured" }, 500);
    }
    const serviceAccount: ServiceAccount = JSON.parse(serviceAccountEnv);
    const supabase = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    );

    // 1. Every device of the recipient (new table) + legacy profile token.
    const tokens = new Set<string>();
    const { data: devices, error: devErr } = await supabase
      .from("user_push_tokens")
      .select("token")
      .eq("user_id", record.recipient_id);
    if (devErr) console.warn("[FCM] user_push_tokens read failed:", devErr.message);
    for (const d of devices || []) if (d.token) tokens.add(d.token);

    const { data: profile } = await supabase
      .from("profiles")
      .select("fcm_token, full_name")
      .eq("id", record.recipient_id)
      .maybeSingle();
    const legacyToken: string | null = profile?.fcm_token || null;
    if (legacyToken) tokens.add(legacyToken);

    if (tokens.size === 0) {
      return json({ message: "No FCM token registered for recipient" });
    }

    // 2. Send to all devices in parallel.
    const accessToken = await getAccessToken(serviceAccount);
    const fcmUrl =
      `https://fcm.googleapis.com/v1/projects/${serviceAccount.project_id}/messages:send`;

    const results = await Promise.all(
      [...tokens].map(async (token) => {
        try {
          const res = await fetch(fcmUrl, {
            method: "POST",
            headers: {
              Authorization: `Bearer ${accessToken}`,
              "Content-Type": "application/json",
            },
            body: JSON.stringify(buildMessage(token, record)),
          });
          const body = await res.json().catch(() => ({}));
          if (res.ok) return { token, ok: true, id: body.name };
          if (isDeadToken(res.status, body)) {
            await supabase.from("user_push_tokens").delete().eq("token", token);
            if (token === legacyToken) {
              await supabase.from("profiles").update({ fcm_token: null })
                .eq("id", record.recipient_id).eq("fcm_token", token);
            }
            return { token, ok: false, dead: true };
          }
          console.error("[FCM Error]", res.status, JSON.stringify(body));
          return { token, ok: false };
        } catch (e) {
          console.error("[FCM send exception]", e);
          return { token, ok: false };
        }
      }),
    );

    const sent = results.filter((r) => r.ok).length;
    const dead = results.filter((r: any) => r.dead).length;
    console.log(
      `[FCM] ${profile?.full_name || record.recipient_id}: sent ${sent}/${results.length}` +
        (dead ? `, removed ${dead} dead token(s)` : ""),
    );
    return json({ success: sent > 0, sent, devices: results.length, dead });
  } catch (err: any) {
    console.error("[Edge Function Exception]", err);
    return json({ error: err?.message || "Internal Server Error" }, 500);
  }
});
