# tunnel/

The tunnel sidecar for this host. OpenCode 2.4.1 (and 2.4.3 — verified by looking
for the string in both published bundles) ships a `@opentunnel/client` that
hardcodes `https://opentunnel.xyz`; it has no `OPENTUNNEL_API` support, so
`opencode pair --remote` and `opencode service set env OPENTUNNEL_API …` cannot be
pointed at this relay. Instead:

- this unit keeps one tunnel open for the managed service's port, and
- pairing uses the supported `opencode pair --url https://<tunnel host>`.

## Files

| File | Purpose |
| --- | --- |
| `index.ts` | connects route `0123456789abcdef` → `127.0.0.1:49374`, prints the URL |
| `opencode-relay-tunnel.service` | systemd **user** unit: restarts on failure, starts at login |
| `package.json` | `@opentunnel/client` + `effect` |

## Install

```bash
systemctl --user daemon-reload
systemctl --user enable --now opencode-relay-tunnel
journalctl --user -u opencode-relay-tunnel -n 5
```

The route is fixed so the public hostname is stable:
`https://0123456789abcdef.<tunnel-id>.relay.example.com`. The profile lives
in `~/.local/state/opencodeselfrelay/opentunnel/default/`; deleting it gives a new
`<tunnel-id>` and therefore a new hostname (the phone must re-pair).

`loginctl enable-linger lauri` is needed if the unit should survive logout on a
headless box.

## Pairing

```bash
opencode --server http://127.0.0.1:49374 pair --url https://<host>   # if not the managed service
opencode pair --url https://0123456789abcdef.<id>.relay.example.com
```

The printed link is on our relay and expires in 5 minutes.
