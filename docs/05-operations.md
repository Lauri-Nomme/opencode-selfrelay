# 05 — Operations

## Current state (2026-11-29)

| Thing | State |
| --- | --- |
| `opentunnel/relay` | 2/2 Running, image `registry.example.org/opentunnel/relay:f03dca0` (upstream `f03dca0`), NodePort `30443` |
| relay issuer | `ISSUER=local`; CA in MySQL `meta.test_ca`; apex from Secret `relay-apex-tls` (public `*.example.com`) |
| relay DNS | `relay` + `*.relay` → `203.0.113.10` (wildcard records, dnsserver patched) |
| `opentunnel/relay` MySQL | sidecar, PVC `opentunnel-mysql` (10 GiB, local-path), 2 GiB limit (1 GiB OOM-killed it once under node pressure) |
| `notify/notify-relay` | 1/1 Running, image `…/notify-relay:2d574a1`, NodePort `30480`, `BASE_URL=https://notify.example.com` (**dummy FCM key**) |
| nginx | stream router on `203.0.113.10:443`; four sites on `127.0.0.1:8443` with PROXY protocol; `notify.example.com` vhost on `.220` |
| dnsserver | patched (wildcard records), tested, hardened LTO build deployed |
| pending | real Firebase service account; Android build + install; push to a phone |

## Bring-up / redeploy

```bash
scripts/build-relay.sh                 # rootful nerdctl build + push, prints the SHA
$EDITOR k8s/relay/20-deployment.yaml   # bump image tag + upstream-commit annotation
scripts/deploy.sh relay
scripts/build-notify.sh && $EDITOR k8s/notify/20-deployment.yaml && scripts/deploy.sh notify
scripts/smoke-test.sh
```

Secrets are created once, out of band, from `k8s/*/10-secret.example`.

## Day-2

| Task | Command |
| --- | --- |
| Health | `scripts/smoke-test.sh` |
| Relay logs | `sudo kubectl -n opentunnel logs deploy/relay -c relay` (JSON lines) |
| Metrics | `sudo kubectl -n opentunnel port-forward deploy/relay 9091:9091` → `curl localhost:9091/metrics` |
| Notify logs | `sudo kubectl -n notify logs deploy/notify-relay` |
| Tunnel inventory | `curl -H "Authorization: Bearer $ADMIN_TOKEN" https://relay.example.com/api/admin/stats` |

Watch: `opentunnel_visitor_connections_total{outcome=…}`,
`opentunnel_bridge_backpressure_total`, refusal rates, MySQL PVC usage.

## Backups

Two things are worth keeping; everything else rebuilds itself.

```bash
# tunnel records (ids, tokens, certificate jobs)
sudo kubectl -n opentunnel exec deploy/relay -c mysql -- sh -c \
  'mysqldump -uroot -p"$MYSQL_ROOT_PASSWORD" --single-transaction opentunnel' > opentunnel.sql

# the CA — losing it invalidates every tunnel certificate and the app's trust anchor
sudo kubectl -n opentunnel exec deploy/relay -c mysql -- sh -c \
  'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" --raw -N -B -e \
   "select value from opentunnel.meta where name=\"test_ca\""' > test_ca.pem
```

Losing the DB only costs a re-provision (new tunnel hostname, one new pairing code) —
unless the CA is gone, in which case the app must be rebuilt with the new CA.

Push has nothing to back up: the sealed callback URL is the registration.

## Rotation

| Secret | Effect | Procedure |
| --- | --- | --- |
| `SEAL_SECRET` | outstanding push callbacks become `404` | update Secret, `rollout restart`; phones re-mint on next send |
| `ADMIN_TOKEN` | admin API only | update Secret, restart |
| MySQL password | relay loses the DB until both containers restart | update `MYSQL_PASSWORD` and `DATABASE_URL` together, restart |
| apex certificate | none (`*.example.com` renews by itself) | copy the renewed pair into `relay-apex-tls`, restart the pod |
| relay CA | **every** tunnel certificate and the app trust anchor | do not rotate casually; if forced, re-extract, re-run `android-retarget.sh`, rebuild the app, re-pair every phone |
| Firebase key | push fails with `oauth 400` in the logs | new key, update Secret, restart |

## Troubleshooting

| Symptom | Check |
| --- | --- |
| `pair --remote` says "Remote tunnel is not ready" | `kubectl -n opentunnel get pods`; relay logs; `dig relay.example.com` |
| TLS handshake on the tunnel URL fails | `openssl s_client -connect 203.0.113.10:443 -servername <id>.relay…`; is the client's cert from this CA? |
| Phone says certificate invalid | the app was built before the CA was retargeted, or the CA changed — compare `res/raw/relay_ca.pem` with `meta.test_ca` |
| Direct NodePort access fails | expected: `PROXY_PROTOCOL=true`, go through `:443` |
| Web UI on an existing site shows `127.0.0.1` in logs | `conf.d/00-realip.conf` not included, or a vhost missing `proxy_protocol` |
| `notify` returns 502 | FCM credentials wrong (`oauth 400` in logs); the device is intentionally not dropped |
| `notify` returns 410, no pushes | token unregistered (app uninstalled/cleared); open the app with notifications on |
| Push shows the placeholder | the box could not be decrypted: the phone re-keyed (`ref` changed) while the server kept the old one; toggle notifications |

## Rollback

| Layer | How |
| --- | --- |
| OpenCode client | `opencode service set env OPENTUNNEL_API https://opentunnel.xyz` + `remote true`, re-pair |
| Relay image | `kubectl rollout undo deploy/relay` |
| nginx SNI router | restore `/var/backups/opencodeselfrelay/nginx-*` (files also in git history), `nginx -t`, reload |
| DNS records | `cp /var/lib/dnsserver/zone.bak-* /var/lib/dnsserver/zone`, `kill -HUP $(pgrep -x dnsserver)` |
| dnsserver binary | `cp /var/lib/dnsserver/dnsserver.bak-relay-* /var/lib/dnsserver/dnsserver`, restart the daemon (~1 s DNS outage) |
| Push | leave notifications off; nothing else depends on it |

## Test log

| Date | What | Result |
| --- | --- | --- |
| 2026-11-29 | dnsserver wildcard records: 6 new unit tests + integration suite (`test_wildcard_records.sh`, 10 checks) | pass on debug and on the hardened LTO build |
| 2026-11-29 | dnsserver hardened build (`-O3 -flto -fPIE -fstack-protector-strong -D_FORTIFY_SOURCE=2`, RELRO+NOW) deployed | verified: PIE, BIND_NOW, RELRO; `example.com`, `hass`, `relay`, `*.relay` resolve, unknown names NXDOMAIN |
| 2026-11-29 | SNI router: `loljews.com` 200, `dav.loljews.com` 401 (its auth), `umsaywsjuo.dev` 200, real client IP restored via PROXY | pass |
| 2026-11-29 | relay end-to-end: client provisioned `m4qd2xnpcqmn.relay.example.com`, bridge to a local server, `curl --cacert <CA>` returned the body | pass |
| 2026-11-29 | notify: `/health` and `/v2/register` on `notify.example.com` | pass (FCM send still unproven — dummy key) |
| 2026-11-29 | FCM v1 + service account probe (`scripts/fcm-check.mjs`): token 200, `messages:send` with a bogus token → 400 INVALID_ARGUMENT | API enabled and credentials valid (a disabled API answers 403 SERVICE_DISABLED) |
| 2026-11-29 | Android fork compiled (JDK 17 + SDK 37.1), installed on the API 34 AVD, paired through `relay` over public TLS with the CA anchor | pass: sessions from the laptop loaded in the app |
| 2026-11-29 | Notifications enabled in the app: FCM token minted and `POST /v2/register` reached the relay (`register <ref> ok`) | pass |
| 2026-11-29 | notify plugin installed, `relayOrigins` set to `https://notify.example.com`; pairing accepted and a finished run produced `notify <ref> ok` twice at the relay (FCM accepted the message) | pass |
| — | push surfacing on the emulator | not observed (GCM heartbeat/retry only); verify on a physical phone |
| 2026-11-29 | push to a physical phone | pass: phone registered (`register <ref> ok` 23:33), run-end push accepted by FCM (`notify <ref> ok` 23:36), notification shown on the device |
