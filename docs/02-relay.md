# 02 — The tunnel relay

`opentunnel-server` (Rust, one binary) plus MySQL 8. Single instance, no mesh.
Runs in namespace `opentunnel` on `node-a` and owns `203.0.113.10:443`.

## 0. Prerequisites you must supply

1. **A public IP that is not used by host nginx.** Recommended: dedicate
   `203.0.113.10` (currently serving `loljews.com`, `dav.loljews.com`,
   `umsaywsjuo.dev`). The cutover in §6 frees it. If you cannot free an IP, use the
   nginx stream fallback in §7.
2. **A domain you control, with wildcard DNS capability.** Default here:
   `tunnel.example.com`.
   ```
   tunnel.example.com.        A  203.0.113.10
   *.tunnel.example.com.      A  203.0.113.10
   ```
   The relay needs DNS-01 for `<id>.tunnel.example.com` **and** `*.<id>.tunnel.example.com`
   — ACME only issues wildcards through DNS-01, so plain HTTP-01 is not an option.
   Pick one:
   - Cloudflare zone → `DNS_PROVIDER=cloudflare` + `CLOUDFLARE_ZONE_ID` +
     `CLOUDFLARE_API_TOKEN` (DNS:Edit on the zone).
   - Anything else → `DNS_PROVIDER=exec` + `DNS_HOOK` (a script in the pod, §4).
     RFC2136/`nsupdate`, Route 53, PowerDNS, Hetzner, whatever you already have.
3. **ACME with EAB** — mandatory: `acme.rs` refuses to issue without
   `ACME_EAB_KID`/`ACME_EAB_HMAC_KEY` (`"ACME_EAB_KID and ACME_EAB_HMAC_KEY are
   required"`). Let's Encrypt does **not** use EAB and therefore cannot be used.
   Take the free DV90 credentials from ZeroSSL (the default `ACME_URL`) — or Google
   Trust Services, which also supports EAB — and generate an account key with
   `opentunnel-server account-key`.

The relay issues its **own** apex certificate for `tunnel.example.com` (no
`TLS_CERT_FILE`), so certbot is not involved at all. That means the hook must also
be able to write `_acme-challenge.tunnel.example.com`.

## 1. Build and push the image

```bash
# upstream checkout (the server is one crate in the monorepo)
git clone https://github.com/anomalyco/opentunnel ~/dev/opentunnel-src

scripts/build-relay.sh            # nerdctl build + push
# → registry.example.org/opentunnel/relay:<short-sha> and :latest
```

`scripts/build-relay.sh` pins the upstream commit it built from in the image label
and in the git commit message of the manifest bump. The upstream `Dockerfile` needs
no changes: distroless image, `WEBSITE_DIR=/app/website`, `TLS_LISTEN=[::]:8443`,
`HTTP_LISTEN=[::]:8080`.

## 2. Why MySQL is a sidecar

`DATABASE_URL` requires verified TLS unless the host is loopback
(`docs/server.md`, "Configuration"). Running MySQL in the same pod and pointing the
relay at `127.0.0.1:3306` keeps that requirement satisfied without certificates or
a second service, and the database is unreachable from the rest of the cluster.

Trade-off: MySQL restarts take the relay's connection pool down and vice versa.
sqlx reconnects; `STARTUP_DB_TIMEOUT_MS=120000` covers pod start ordering. The
alternative (separate MySQL service + TLS) is documented in `docs/06-decisions.md`.

## 3. Secrets

Create once, never commit (`k8s/relay/secret.example.yaml` is the template):

```bash
kubectl -n opentunnel create secret generic relay \
  --from-literal=DATABASE_URL='mysql://opentunnel:<PW>@127.0.0.1:3306/opentunnel' \
  --from-literal=ADMIN_TOKEN="$(openssl rand -base64 32)" \
  --from-literal=ACME_ACCOUNT_KEY_JWK="$(opentunnel-server account-key)"
# plus one of:
  --from-literal=CLOUDFLARE_API_TOKEN=...
  --from-literal=CLOUDFLARE_ZONE_ID=...
```

`MYSQL_ROOT_PASSWORD` and the `opentunnel` user password live in a second secret
consumed by the MySQL container as `MYSQL_ROOT_PASSWORD` / `MYSQL_PASSWORD`;
`MYSQL_USER=opentunnel`, `MYSQL_DATABASE=opentunnel`.

Rotating `ADMIN_TOKEN` only affects the admin API. Rotating the MySQL password
means restarting both containers with the new secret.

## 4. DNS hook (only with `DNS_PROVIDER=exec`)

The server executes the hook directly (no shell) as
`<hook> create|delete <name> <value>` and kills it after 60 s. Both actions must be
idempotent, and a name can hold two TXT values at once (hostname + wildcard share
`_acme-challenge.<id>`). The hook is mounted from a ConfigMap; it must be executable
(distroless has no shell, so keep it a static binary or run
`DNS_PROVIDER=cloudflare`). Example with `nsupdate`:

```sh
#!/bin/sh
# k8s/relay/dns-hook.sh.example — run nsupdate against our zone
set -eu
action=$1 name=$2 value=$3
case "$action" in
  create) printf 'update add %s 60 TXT "%s"\nsend\n' "$name" "$value" ;;
  delete) printf 'update delete %s TXT "%s"\nsend\n' "$name" "$value" ;;
  *) exit 2 ;;
esac | nsupdate -k /etc/dns/tsig.key
```

Distroless has no `/bin/sh`, so in practice use Cloudflare, or run the hook as a
small static binary, or (simplest) use `DNS_PROVIDER=cloudflare`.

## 5. Deploy

```bash
sudo kubectl apply -f k8s/relay/00-namespace.yaml
sudo kubectl apply -f k8s/relay/10-mysql.yaml        # secret, PVC
sudo kubectl apply -f k8s/relay/20-deployment.yaml   # mysql sidecar + relay
sudo kubectl apply -f k8s/relay/30-service.yaml      # NodePort 30443
sudo kubectl -n opentunnel logs deploy/relay -c relay -f
```

Expected first start: schema created, apex certificate job queued, `:8443`
listening. The first certificate can take a minute (DNS-01 propagation).

Smoke test from the host, before any cutover:

```bash
openssl s_client -connect 10.0.0.10:30443 -servername tunnel.example.com </dev/null 2>/dev/null | openssl x509 -noout -subject -dates
curl -sk https://10.0.0.10:30443/health --resolve tunnel.example.com:30443:10.0.0.10
```

## 6. Cutover: free `203.0.113.10:443`

Currently these vhosts listen on that IP:

| file | server_name | cert |
| --- | --- | --- |
| `loljews.com` | `loljews.com` | `/etc/letsencrypt/live/loljews.com` |
| `dav.loljews.com` | `dav.loljews.com` | `/etc/letsencrypt/live/loljews.com` |
| `umsaywsjuo.dev` | `umsaywsjuo.dev` | `/etc/letsencrypt/live/umsaywsjuo.dev` |
| `umsaywsjuo.dev.plain` | `:80` | — |
| `loljews.com.plain` | `:80` | — |
| `default` | `:80 default_server` | — |
| `mnc015.mcc432.mobile-node.net` | that name | see file |

Their DNS `A` records point **only** at `203.0.113.10`, so move them to
`203.0.113.11` first, then remove the .178 listeners, then DNAT.

`scripts/free-public-ip.sh` does steps 2–3 with a `--dry-run` default and a
timestamped backup of every file it touches:

1. Copy each affected vhost to `203.0.113.11:443` (same cert paths; both IPs are on
   this host). Keep the file names.
2. Change the `A` records for `loljews.com`, `dav.loljews.com`, `umsaywsjuo.dev` to
   `203.0.113.11` (DNS provider API — manual if unknown), wait for TTL.
3. `nginx -t && systemctl reload nginx`, verify each site over `203.0.113.11`.
4. Only then remove the .178 `listen` lines and install the DNAT unit:

```bash
sudo install -m0644 scripts/opentunnel-443-dnat.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now opentunnel-443-dnat
curl -sI --resolve tunnel.example.com:443:203.0.113.10 https://tunnel.example.com/health
```

The DNAT unit:

```
iptables -t nat -A PREROUTING -d 203.0.113.10/32 -p tcp --dport 443 \
  -j DNAT --to-destination 10.0.0.10:30443
```

NodePort with `externalTrafficPolicy: Local` preserves the phone's source address;
the relay therefore logs real visitor IPs and rate limits per client correctly.

## 7. Fallback: no free IP (nginx stream split)

`nginx` here is built with `--with-stream=dynamic` but the module is **not
installed** (`apt-cache policy libnginx-mod-stream` → 1.30.6-4 available). If an IP
cannot be freed:

```bash
sudo apt-get install libnginx-mod-stream
```

then keep nginx on `203.0.113.10:443` only as a stream router and move the HTTP
vhosts on that IP to loopback:

```nginx
# /etc/nginx/stream.d/opentunnel.conf
map $ssl_preread_server_name $backend {
    ~^([a-z0-9]{12}|[a-z0-9]{1,63}\.[a-z0-9]{12})\.tun\.example\.io$  127.0.0.1:30443;
    default                                                         127.0.0.1:8444;
}
server {
    listen 203.0.113.10:443;
    ssl_preread on;
    proxy_pass $backend;
    proxy_protocol on;          # http backend must listen with proxy_protocol
}
```

Every existing vhost on that IP moves to `listen 127.0.0.1:8444 ssl proxy_protocol;`
plus `set_real_ip_from 127.0.0.1; real_ip_header proxy_protocol;` so
`$remote_addr` stays correct. This is more moving parts than §6 and is only worth it
if the IP is genuinely unavailable; it also puts PROXY protocol in front of the
relay (`PROXY_PROTOCOL=true`) if you forward to :30443 that way.

## 8. Point OpenCode at it

```bash
opencode service set env OPENTUNNEL_API https://tunnel.example.com
opencode service set remote true
opencode service start
opencode pair --remote        # prints https://<route>.<id>.tunnel.example.com/auth/connect/<code>
```

This is the SDK's env fallback (`OpenTunnelClient.layer()` → `process.env.OPENTUNNEL_API`),
not an official flag: upstream closed the request for a relay option as "not
planned" (anomalyco/opencode#62073). Pin the opencode version you tested, and keep
`--url` as the fallback if the env path ever breaks:

```bash
opentunnel route add 49374 --name oc            # with OPENTUNNEL_API set
opencode pair --url https://oc.<id>.tunnel.example.com
```

## 9. Rollback

- `opencode service set env OPENTUNNEL_API https://opentunnel.xyz` (or unset) and
  restart; the client re-provisions on the official relay with a new hostname.
- Remove the DNAT unit, restore the vhosts from the `.bak` files written by
  `free-public-ip.sh`, reload nginx.
- The MySQL PVC keeps tunnel records; deleting it loses tunnel identities (clients
  re-create them, which is harmless — the phone re-pairs with a fresh code).
