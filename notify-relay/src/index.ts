/**
 * Self-hosted replacement for the OpenCode notification relay.
 *
 *   POST /v2/register        {token, environment, ref} -> {callbackURL, expiresAt}
 *   POST /v2/notify/:sealed  {box} | {box, silent}      -> 200 | 404 | 410
 *   GET  /health
 *
 * The contract is fixed by the OpenCode Android app and the OpenCode server; see
 * docs/03-notifications.md. No dependencies: Bun + node:crypto + fetch.
 */

import { createCipheriv, createDecipheriv, createSign, randomBytes } from "node:crypto"

const PORT = Number(process.env.PORT ?? 8080)
const BASE_URL = required("BASE_URL").replace(/\/+$/, "")
const SEAL_SECRET = Buffer.from(required("SEAL_SECRET"), "base64")
const TTL_DAYS = Number(process.env.TTL_DAYS ?? 30)

const FCM = {
  projectId: required("FCM_PROJECT_ID"),
  clientEmail: required("FCM_CLIENT_EMAIL"),
  privateKey: required("FCM_PRIVATE_KEY").replace(/\\n/g, "\n"),
}

if (SEAL_SECRET.length !== 32) throw new Error("SEAL_SECRET must be 32 bytes, base64")
// The app only accepts https callbacks; anything else is for local testing.
if (!BASE_URL.startsWith("https://")) console.warn("BASE_URL is not https; only local testing will work")

function required(name: string): string {
  const value = process.env[name]
  if (!value) throw new Error(`missing env ${name}`)
  return value
}

/* ------------------------------------------------------------------ sealing */

const AAD = "opencode-notify-v2"

type Sealed = { t: string; e: "fcm"; r: string; x: number }

const b64url = (buf: Buffer) => buf.toString("base64url")

function seal(payload: Sealed): string {
  const nonce = randomBytes(12)
  const cipher = createCipheriv("aes-256-gcm", SEAL_SECRET, nonce)
  cipher.setAAD(Buffer.from(AAD, "utf8"))
  const body = Buffer.concat([cipher.update(JSON.stringify(payload), "utf8"), cipher.final()])
  return b64url(Buffer.concat([nonce, body, cipher.getAuthTag()]))
}

function unseal(token: string): Sealed | null {
  let raw: Buffer
  try {
    raw = Buffer.from(token, "base64url")
  } catch {
    return null
  }
  if (raw.length < 12 + 16 + 2) return null
  try {
    const decipher = createDecipheriv("aes-256-gcm", SEAL_SECRET, raw.subarray(0, 12))
    decipher.setAAD(Buffer.from(AAD, "utf8"))
    decipher.setAuthTag(raw.subarray(raw.length - 16))
    const plain = Buffer.concat([decipher.update(raw.subarray(12, raw.length - 16)), decipher.final()])
    const parsed = JSON.parse(plain.toString("utf8")) as Sealed
    if (typeof parsed.t !== "string" || typeof parsed.r !== "string" || typeof parsed.x !== "number") return null
    return parsed
  } catch {
    return null
  }
}

/* --------------------------------------------------------------- validation */

/** FCM registration tokens; the app's own token, not user data. */
const TOKEN = /^[A-Za-z0-9_:\-]{20,512}$/
const REF = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/
const SEALED = /^[A-Za-z0-9_-]{1,1024}$/
const BOX = /^[A-Za-z0-9+/=_-]{1,4096}$/

/* ------------------------------------------------------------- rate limiting */

const buckets = new Map<string, { tokens: number; at: number }>()
function allow(key: string, burst = 30, perMinute = 60): boolean {
  const now = Date.now()
  const bucket = buckets.get(key)
  if (!bucket || now - bucket.at > 60_000) {
    buckets.set(key, { tokens: burst - 1, at: now })
    return true
  }
  const refill = ((now - bucket.at) / 60_000) * perMinute
  bucket.tokens = Math.min(burst, bucket.tokens + refill)
  bucket.at = now
  if (bucket.tokens < 1) return false
  bucket.tokens -= 1
  return true
}

/* --------------------------------------------------------------------- FCM */

let oauth: { token: string; expiresAt: number } | undefined

async function fcmAccessToken(): Promise<string> {
  if (oauth && oauth.expiresAt > Date.now() + 300_000) return oauth.token

  const now = Math.floor(Date.now() / 1000)
  const header = b64url(Buffer.from(JSON.stringify({ alg: "RS256", typ: "JWT" })))
  const claims = b64url(
    Buffer.from(
      JSON.stringify({
        iss: FCM.clientEmail,
        scope: "https://www.googleapis.com/auth/firebase.messaging",
        aud: "https://oauth2.googleapis.com/token",
        iat: now,
        exp: now + 3600,
      }),
    ),
  )
  const signer = createSign("RSA-SHA256")
  signer.update(`${header}.${claims}`)
  const signature = signer.sign(FCM.privateKey).toString("base64url")

  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: `${header}.${claims}.${signature}`,
    }),
  })
  if (!response.ok) throw new Error(`oauth ${response.status}: ${await response.text()}`)
  const body = (await response.json()) as { access_token: string; expires_in: number }
  oauth = { token: body.access_token, expiresAt: Date.now() + body.expires_in * 1000 }
  return oauth.token
}

type Delivery = "ok" | "gone" | "retry"

async function deliver(device: Sealed, box: string, env: string): Promise<Delivery> {
  const access = await fcmAccessToken()
  const response = await fetch(`https://fcm.googleapis.com/v1/projects/${FCM.projectId}/messages:send`, {
    method: "POST",
    headers: { authorization: `Bearer ${access}`, "content-type": "application/json" },
    body: JSON.stringify({
      message: {
        token: device.t,
        data: { opencode: JSON.stringify({ v: 2, ref: device.r, box }) },
        android: { priority: "HIGH", ttl: "3600s", collapse_key: device.r },
      },
    }),
  })
  if (response.ok) return "ok"

  const text = await response.text()
  if (response.status === 404 || /UNREGISTERED|SENDER_ID_MISMATCH/.test(text)) return "gone"
  if (response.status === 400 && /INVALID_ARGUMENT/.test(text)) return "gone"
  if (response.status === 429 || response.status >= 500) return "retry"
  // Auth/config problems are ours, not the device's: never make the server drop it.
  console.error("fcm failed", response.status, text.slice(0, 300))
  return "retry"
}

/* ------------------------------------------------------------------ server */

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } })

async function readJson(request: Request, limit = 8192): Promise<Record<string, unknown> | null> {
  const length = Number(request.headers.get("content-length") ?? "0")
  if (length > limit) return null
  const text = await request.text()
  if (text.length > limit) return null
  try {
    const value = JSON.parse(text) as unknown
    return value && typeof value === "object" ? (value as Record<string, unknown>) : null
  } catch {
    return null
  }
}

async function register(request: Request, ip: string): Promise<Response> {
  if (!allow(`register:${ip}`)) return json(429, { error: "rate_limited" })
  const body = await readJson(request)
  if (!body) return json(400, { error: "invalid_body" })

  const { token, environment, ref } = body
  if (typeof token !== "string" || !TOKEN.test(token)) return json(400, { error: "invalid_token" })
  if (environment !== "fcm") return json(400, { error: "invalid_environment" })
  if (typeof ref !== "string" || !REF.test(ref)) return json(400, { error: "invalid_ref" })

  const expiresAt = Date.now() + TTL_DAYS * 86_400_000
  const sealed = seal({ t: token, e: "fcm", r: ref, x: expiresAt })
  console.log("register", ref.slice(0, 8), "ok")
  return json(200, { callbackURL: `${BASE_URL}/v2/notify/${sealed}`, expiresAt: new Date(expiresAt).toISOString() })
}

async function notify(request: Request, sealed: string, ip: string): Promise<Response> {
  if (!SEALED.test(sealed)) return json(404, { error: "not_found" })
  if (!allow(`notify:${ip}`, 120, 240)) return json(429, { error: "rate_limited" })

  const device = unseal(sealed)
  if (!device) return json(404, { error: "not_found" })
  if (device.x < Date.now()) return json(410, { error: "expired" })

  const body = await readJson(request)
  if (!body || typeof body.box !== "string" || !BOX.test(body.box)) return json(400, { error: "invalid_body" })

  let outcome: Delivery
  try {
    outcome = await deliver(device, body.box, device.e)
  } catch (error) {
    console.error("deliver failed", device.r.slice(0, 8), String(error).slice(0, 200))
    return json(502, { error: "upstream" })
  }

  // Never log the token, the sealed path or the box. The ref prefix is enough to correlate.
  console.log("notify", device.r.slice(0, 8), outcome)
  if (outcome === "gone") return json(410, { error: "gone" })
  if (outcome === "retry") return json(502, { error: "upstream" })
  return new Response(null, { status: 200 })
}

const server = Bun.serve({
  port: PORT,
  maxRequestBodySize: 16 * 1024,
  async fetch(request) {
    const url = new URL(request.url)
    const ip = request.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ?? server.requestIP(request)?.address ?? "unknown"

    if (url.pathname === "/health") return json(200, { ok: true })

    if (url.pathname === "/v2/register") {
      if (request.method !== "POST") return json(405, { error: "method" })
      return register(request, ip)
    }

    if (url.pathname.startsWith("/v2/notify/")) {
      if (request.method !== "POST") return json(405, { error: "method" })
      return notify(request, url.pathname.slice("/v2/notify/".length), ip)
    }

    return json(404, { error: "not_found" })
  },
})

console.log(`notify-relay listening on :${server.port} for ${BASE_URL}`)
