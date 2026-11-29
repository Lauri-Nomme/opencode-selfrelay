// Verify the Firebase service account can mint an OAuth token and whether the
// FCM v1 API is enabled for the project. Prints no secrets.
import { readFileSync } from "node:fs"
import { createSign } from "node:crypto"

const sa = JSON.parse(readFileSync(process.argv[2], "utf8"))
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString("base64url")
const now = Math.floor(Date.now() / 1000)
const header = b64({ alg: "RS256", typ: "JWT" })
const claims = b64({
  iss: sa.client_email,
  scope: "https://www.googleapis.com/auth/firebase.messaging https://www.googleapis.com/auth/cloud-platform",
  aud: sa.token_uri,
  iat: now,
  exp: now + 3600,
})
const signer = createSign("RSA-SHA256")
signer.update(`${header}.${claims}`)
const assertion = `${header}.${claims}.${signer.sign(sa.private_key).toString("base64url")}`

const tokenRes = await fetch(sa.token_uri, {
  method: "POST",
  headers: { "content-type": "application/x-www-form-urlencoded" },
  body: new URLSearchParams({
    grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
    assertion,
  }),
})
const tokenBody = await tokenRes.json()
console.log("token:", tokenRes.status, tokenRes.ok ? "ok" : JSON.stringify(tokenBody).slice(0, 200))
if (!tokenRes.ok) process.exit(1)
const access = tokenBody.access_token

const h = { authorization: `Bearer ${access}` }

const su = await fetch(
  `https://serviceusage.googleapis.com/v1/projects/${sa.project_id}/services/fcm.googleapis.com`,
  { headers: h },
)
const suBody = await su.json().catch(() => ({}))
console.log(
  "serviceusage fcm.googleapis.com:",
  su.status,
  su.ok ? suBody.state : JSON.stringify(suBody.error ?? suBody).slice(0, 200),
)

const send = await fetch(`https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`, {
  method: "POST",
  headers: { ...h, "content-type": "application/json" },
  body: JSON.stringify({ message: { token: "definitely-not-a-real-token", data: { probe: "1" } } }),
})
const sendBody = await send.text()
console.log("fcm send probe:", send.status, sendBody.slice(0, 300))
