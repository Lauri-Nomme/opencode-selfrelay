# 07 — The dnsserver wildcard-record patch

The zone needs `*.relay.example.com` to point at the relay. The local
`dnsserver` (`~/dev/dnsserver/git.dnsserver`, running from `/var/lib/dnsserver`) could answer
wildcard *queries* (`dig '*.<zone>'`) but a stored `*` record never matched a normal
lookup, so a wildcard A record was inert.

## What changed

`QueryProcessor::findMatches` (`query_processor.cpp`), three commits:

1. `feat(query): answer from RFC 1034 wildcard records` — when a name has no records
   of its own, look for the wildcard at its closest encloser, clone the record under
   the queried name (a DNS answer's owner name must match the question) and hand the
   clone to the caller's cleanup list, like the existing `$DYNAMIC` expansion.
2. `fix(query): stop wildcard synthesis at the closest existing ancestor` — walking
   every ancestor let a high wildcard answer names below an existing intermediate
   name, which RFC 4592 forbids. The walk now stops at the first ancestor that exists.
3. `test(query): cover wildcard records in unit and integration tests` — the tests
   below, wired into `make test` / `make test-integration`.

Guards: NS and SOA questions are never synthesized, a name below a delegation is never
synthesized, and an exact name (of any type) always wins.

## Tests

`test_query_processor.cpp`, six new cases:

- synthesis works and the answer carries the queried owner name;
- the closest ancestor wins when several wildcards exist;
- an existing name is not shadowed by a wildcard;
- NS questions get no wildcard answer;
- a delegation blocks synthesis below it;
- an existing intermediate name blocks a higher wildcard, while a name below a
  non-existent intermediate still matches (RFC 4592 §2.2.1).

`test_wildcard_records.sh` (integration, starts the built binary on a scratch port):

```
  ok   relay.wildcard.test. -> 10.0.0.2
  ok   xyz.relay.wildcard.test. -> 10.0.0.2
  ok   owner name for xyz.relay.wildcard.test.
  ok   xyz.relay.wildcard.test. -> 10.0.0.2   (TCP)
  ok   foo.wildcard.test. -> 10.0.0.1
  ok   nothing.wildcard.test. -> 10.0.0.1
  ok   deep.nested.wildcard.test. -> 10.0.0.1
  ok   NXDOMAIN for below.existing.wildcard.test.
  ok   no A for text.wildcard.test.
  ok   XYZ.relay.wildcard.test. -> 10.0.0.2
passed: 10  failed: 0
```

Validated on `./bin/dnsserver` after `make release-lto` — the same binary that is
deployed.

## Production build

```bash
make release-lto     # -O3 -flto -march=native -DNDEBUG
                     # -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIE
                     # -Wl,-z,relro,-z,now
```

Verified on the artifact: `DYN` (PIE), `GNU_RELRO`, `BIND_NOW`/`FLAGS_1: NOW PIE`,
`__stack_chk_fail` present.

## Deploy and roll back

```bash
# binary (needs a restart: SIGHUP only reloads zones)
sudo cp -a /var/lib/dnsserver/dnsserver /var/lib/dnsserver/dnsserver.bak-$(date -u +%Y%m%dT%H%M%SZ)
sudo install -m0755 ~/dev/dnsserver/git.dnsserver/bin/dnsserver /var/lib/dnsserver/dnsserver
sudo kill -TERM "$(pgrep -x dnsserver)"
sudo bash -c 'cd /var/lib/dnsserver && setsid ./dnsserver -u 114 -g 65534 -d \
  -z my.zone -z s6.arpa.zone -z s6.zone 203.0.113.11 203.0.113.10 10.222.1.1 \
  >>/var/lib/dnsserver/dnsserver.log 2>&1 </dev/null &'

# zone only (no restart)
sudo kill -HUP "$(pgrep -x dnsserver)"
```

The binary swap costs about a second of DNS for every zone on this daemon. That is
the only disruptive step; zone edits are a signal.

## Zone records

`/var/lib/dnsserver/zone`, under `$ORIGIN example.com`:

```
relay                 IN  A  203.0.113.10
*.relay               IN  A  203.0.113.10
notify                IN  A  203.0.113.11
```

Backups: `my.zone.bak-relay`, `my.zone.bak-notify`. Verified after every edit with
`dig @203.0.113.11` for an existing name, the apex, the wildcard and an unknown name
(NXDOMAIN).

## Delegation tests for the ACME names (not used here)

The zone has `$DYNAMIC _acme-challenge.<zone>` records feeding
`/var/lib/dnsserver/acme.txt` for the existing lineages. This project adds no ACME orders, so
no new `$DYNAMIC` record is needed.
