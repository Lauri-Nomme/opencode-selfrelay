# 05 — Operations

## Bring-up order (first time)

1. **DNS** — `tunnel.example.com` and `*.tunnel.example.com` → `203.0.113.10`;
   `notify.example.org` → `203.0.113.11`. Verify with `dig +short`.
2. **Secrets** — `kubectl -n opentunnel create secret generic relay …` and
   `kubectl -n notify create secret generic notify-relay …` (templates in
   `k8s/*/10-secret.example`).
3. **Images** — `scripts/build-relay.sh`, `scripts/build-notify.sh`.
4. **Deploy** — `scripts/deploy.sh all`, then
   `sudo kubectl -n opentunnel logs deploy/relay -c relay -f` and wait for "listening".
5. **Push relay vhost** — copy `nginx/notify.example.org` into
   `/etc/nginx/sites-enabled/`, `nginx -t && systemctl reload nginx`.
6. **Free the public IP** — `scripts/free-public-ip.sh --stage1`, move DNS, wait,
   `--stage2`, `--dnat` (see `docs/02-relay.md` §6).
7. **Point OpenCode at the relay** — `opencode service set env OPENTUNNEL_API
   https://tunnel.example.com`, `service set remote true`, `service start`,
   `opencode pair --remote`.
8. **Fork** — fill `android/selfrelay.env`, `scripts/android-retarget.sh`, build,
   `adb install -r`.
9. **Verify** — `scripts/smoke-test.sh`.

Steps 1–5 need no downtime. Step 6 is the only one that touches live sites and is
reversible per stage.

## Day-2

| Task | Command |
| --- | --- |
| Health | `scripts/smoke-test.sh` |
| Logs | `sudo kubectl -n opentunnel logs deploy/relay -c relay` (JSON lines) |
| Metrics | `sudo kubectl -n opentunnel port-forward deploy/relay 9091:9091` → `curl localhost:9091/metrics` |
| MySQL | `sudo kubectl -n opentunnel exec deploy/relay -c mysql -- mysql -u opentunnel -p opentunnel` |
| Tunnel inventory | `curl -H "Authorization: Bearer $ADMIN_TOKEN" https://tunnel.example.com/api/admin/stats` (via the DNAT path) |
| Backup | `sudo kubectl -n opentunnel exec deploy/relay -c mysql -- mysqldump -u root -p"$MYSQL_ROOT_PASSWORD" opentunnel` |

Metrics worth alerting on: `opentunnel_visitor_connections_total{outcome=…}`,
`opentunnel_bridge_backpressure_total`, certificate job failures in the logs
(`acme`), and disk on the MySQL PVC.

Import to a fresh pod after a lost PVC: the recorded tunnels are only identities —
losing them makes clients re-provision, which costs one new hostname and a re-pair
on the phone. Prefer a dump restore only if you care about keeping the same
`<id>.tunnel.example.com`.

## Rotation

| Secret | Effect | Procedure |
| --- | --- | --- |
| `SEAL_SECRET` | every outstanding push callback becomes `404` | `kubectl create secret … --dry-run=client -o yaml | kubectl apply -f -`, then `kubectl rollout restart deploy/notify-relay`; phones re-register on their next send |
| `ADMIN_TOKEN` | admin API only | same, rollout is not needed (env read at start, so restart anyway) |
| MySQL password | relay loses the DB until both containers restart | update `MYSQL_PASSWORD` + `DATABASE_URL` together, then `rollout restart` |
| `ACME_ACCOUNT_KEY_JWK` | new ACME account; existing certificates keep renewing until they expire, then issuance fails | only rotate if compromised; re-create and watch the first renewal |
| Firebase key | push breaks with `oauth 400` in the logs | new key from the console, update the Secret, restart |
| `applicationId` / signing key | FCM token invalid (`SENDER_ID_MISMATCH` → relay answers `410`, server drops the device) | re-register by toggling notifications in the app |

## Troubleshooting

| Symptom | Check |
| --- | --- |
| `pair --remote` says "Remote tunnel is not ready" | `kubectl -n opentunnel get pods`; relay logs for ACME errors; DNS for `tunnel.example.com` |
| TLS handshake to `tunnel.example.com` fails | DNAT installed? `iptables -t nat -S PREROUTING | grep 30443`; NodePort reachable: `openssl s_client -connect 10.0.0.10:30443 -servername tunnel.example.com` |
| Certificate issuance loops | `DNS_PROVIDER`/`CLOUDFLARE_API_TOKEN`; the hook must create TXT for `_acme-challenge.<id>.tunnel.example.com` within 60 s; raise `ACME_DNS_PROPAGATION_TIMEOUT_MS` for slow DNS |
| Phone connects, app says 401 | server password changed after pairing; re-pair. Tunnel is not authentication |
| Tunnel drops every few minutes | relay pod restarting (probe too tight?), or `STARTUP_DB_TIMEOUT` exhausted during a MySQL restart |
| `notify` returns 502 | FCM credentials wrong (`oauth 400` in logs) — the device is intentionally not dropped |
| `notify` returns 410 and the phone stops getting pushes | token unregistered (app uninstalled/cleared). Open the app with notifications on |
| Notifications silent | fork built without the four Firebase strings, or built against another project than the relay's service account |
| Push arrives but shows placeholder | box could not be decrypted: the phone was re-keyed (`ref` changed) while the server still holds the old one. Toggle notifications off/on to re-pair |

## Upgrade

```bash
scripts/build-relay.sh                 # prints the new SHA
# bump image tag + opentunnel.io/upstream-commit in k8s/relay/20-deployment.yaml
sudo kubectl apply -f k8s/relay/20-deployment.yaml
sudo kubectl -n opentunnel rollout status deploy/relay
```

Client compatibility is guaranteed by the wire protocol's subprotocol versioning
(`opentunnel` v1); a server upgrade does not require re-pairing. Existing phone
sessions survive a rollout as long as the DNAT and the NodePort stay put.

## Rollback

| Layer | How |
| --- | --- |
| OpenCode client | `opencode service set env OPENTUNNEL_API https://opentunnel.xyz` + `remote true`; re-pair |
| Relay image | `kubectl rollout undo deploy/relay` |
| Public IP / nginx | `scripts/free-public-ip.sh --restore <ts>` (removes the DNAT unit, restores vhosts) |
| Push | rebuild the fork with `RELAY_URL` back to the upstream default — or simply disable notifications, which costs nothing but bells |

## Current cluster state (2026-11-29)

What is actually running, so the next session does not have to rediscover it:

| Thing | State |
| --- | --- |
| `opentunnel/relay` | 2/2 Running, image `registry.example.org/opentunnel/relay:f03dca0` (upstream `f03dca0`), NodePort `30443` |
| relay issuer | **`ISSUER=local`** (built-in test CA, cert for `tunnel.example.com` valid to 2027-02-27). Switch to ZeroSSL once EAB + DNS credentials exist: `kubectl -n opentunnel set env deploy/relay ISSUER=acme ACME_URL-`, then add `ACME_EAB_KID`, `ACME_EAB_HMAC_KEY`, `CLOUDFLARE_ZONE_ID`, `CLOUDFLARE_API_TOKEN` to the `relay` Secret and restart |
| `opentunnel/relay` MySQL | sidecar, PVC `opentunnel-mysql` (10Gi, local-path), database `opentunnel` |
| `notify/notify-relay` | 1/1 Running, image `…/notify-relay:2d574a1`, NodePort `30480`; Secret holds a **dummy** FCM key (`FCM_PROJECT_ID=unconfigured`) |
| nginx | `sites-enabled/notify.example.org` installed, `nginx -t` clean, vhost answers `https://notify.example.org/health` via `--resolve` |
| DNS | **not created yet**: `tunnel.example.com`, `*.tunnel.example.com`, `notify.example.org` |
| DNAT | **not installed**: `.178:443` still serves the old nginx vhosts |
| EAB key | the Secret has placeholder EAB values (`local-test`) so the pod can start |
| `SEAL_SECRET` | real random value in the Secret; rotating it invalidates nothing yet (no phones registered) |

To finish, in order: ZeroSSL EAB credentials + DNS-01 access → `ISSUER=acme` →
DNS records → `free-public-ip.sh --stage1/--stage2/--dnat` → real Firebase service
account → retarget + build the fork.

## Test log (append as you validate)

| Date | What | Result |
| --- | --- | --- |
| 2026-11-29 | `notify-relay` `register`/`notify` handlers run locally with a dummy FCM key | `200` on register (314-char sealed), `404` on tampered sealed, `502` on bad credentials — as designed |
| 2026-11-29 | relay image build (`f03dca0`) and push to `registry.example.org/opentunnel/relay` | ok |
| 2026-11-29 | relay deployed with `ISSUER=local`: DB connect, schema, apex cert, `:8443` listening, metrics on `:9091` | ok (logs show `installed a new certificate for the API domain`) |
| 2026-11-29 | **end-to-end tunnel**: `@opentunnel/client` provisioned `dfpzvkgrmmfx.tunnel.example.com` against the pod, attached a bridge with route `@` → `127.0.0.1:39123`, and `curl --resolve … https://<id>.tunnel.example.com:30443/` returned the local server's body | **ok** — SNI routing, bridge framing, local TLS termination and proxying all work |
| 2026-11-29 | notify relay deployed, `https://notify.example.org/health` through nginx, register mints a 30-day callback | ok (FCM send still unproven — dummy key) |
| 2026-11-29 | `scripts/smoke-test.sh` | all green (public-IP check skipped, DNAT not installed) |
| — | Android fork compile | **not yet** — no SDK on this host |
| — | push to a real phone | **not yet** — needs Firebase project + app build |
