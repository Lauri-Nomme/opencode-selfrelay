# nginx on this host

`/etc/nginx` is tracked by the root git repository (`/`), so its history is the
documentation. The relevant commits, oldest first:

| Commit subject | Contents |
| --- | --- |
| `nginx: ignore local backups and credential files` | `.gitignore` for `backups/`, `*.bak-*`, `*.creds` |
| `nginx: materialize enabled sites as regular files` | 16 symlinks → plain copies (the live state) |
| `nginx: drop module configs for packages no longer installed` | 16 stale `modules-enabled/` files |
| `nginx: rate-limit immich authentication` | `limit_req_zone` in `http{}` |
| `nginx: add request-abuse limiter` | `lua/abuse.lua`, `conf.d/00-abuse.conf`, the include |
| `nginx: refresh packaged fastcgi/proxy/scgi/uwsgi params` | Debian 1.30.6 versions |
| `nginx: add remaining site configs and drop the retired blog` | on-disk-only sites |
| `nginx: route relay over an SNI stream router` | **this project**: stream config, realip, 4 vhosts |
| `nginx: add the self-hosted push relay vhost` | first `notify.example.org` vhost |
| `nginx: serve the push relay as notify.example.com` | final push hostname |

Files from this repo:

```
nginx/stream-enabled/opentunnel.conf        ← /etc/nginx/stream-enabled/opentunnel.conf
nginx/conf.d/00-realip.conf                 ← /etc/nginx/conf.d/00-realip.conf
nginx/notify.example.com           ← /etc/nginx/sites-available/notify.example.com
```

`nginx.conf` differs from the package version by two includes: the realip snippet
inside `http{}` and a `stream{}` block including `stream-enabled/*`.

## The routing rule

```
:443 on 203.0.113.10
├── SNI = relay.example.com          → 10.0.0.10:30443   (raw TLS, relay)
├── SNI matches *.<one label>.relay…        → 10.0.0.10:30443   (raw TLS, relay)
├── SNI = *.relay… (two labels, i.e. routes) → relay as well: the second rule is a
│                                                suffix regexp, see the file
└── everything else                           → 127.0.0.1:8443      (existing http sites)
```

`notify.example.com` is deliberately **not** under `relay`: it hits the
default branch, so the router needs no exclusion rule and the name is covered by the
existing `*.example.com` certificate.

`PROXY_PROTOCOL` is on for both branches. The http server reads it through
`conf.d/00-realip.conf`; the relay reads it natively (`PROXY_PROTOCOL=true`). A
service behind this router must therefore either speak PROXY protocol or be an
http vhost that lists `proxy_protocol` on its `listen` line.

## Adding another relay-suffix host

Nothing to do: any name under `relay.example.com` goes to the relay, which
decides by SNI. Adding a *different* service means a normal vhost on
`203.0.113.11:443` (like `notify`) — no changes to the stream router.

## Reverting

```bash
sudo cp /var/backups/opencodeselfrelay/nginx-*/sites-enabled/<file> /etc/nginx/sites-enabled/
sudo nginx -t && sudo systemctl reload nginx
```

Full pre-change state is also in git (`git -C / log -- etc/nginx`). The stream file
and the realip snippet can simply be removed; the four vhosts then need their
`listen` restored to `203.0.113.10:443 ssl`.

## Notes and known sharp edges

- `access_log off` on `notify` is intentional: callback paths are bearer tokens.
- The `default` vhost still serves `203.0.113.10:80`; port 80 is untouched by this
  project (the relay has `HTTP_LISTEN=off`).
- `real_ip_header proxy_protocol` applies to every request, but only the loopback
  vhosts receive a PROXY header; direct requests keep their socket address.
- Sites on `203.0.113.11` are not behind the router and were not touched.
