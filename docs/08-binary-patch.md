# 08 — Can the opencode binary be patched to use our relay?

Tested on `opencode 2.4.1` (`/usr/local/lib/node_modules/@opencode/cli/bin/opencode.exe`,
275 MB, Bun standalone). Nothing was installed; the patched copies stayed in `/tmp`.

## What is in the binary

`grep -abo 'https://opentunnel.xyz'` finds three occurrences:

| Offset | What |
| --- | --- |
| 124 899 532 | inside an embedded PEM (a test certificate whose SAN is that URL) |
| 180 833 456 | the client's `new URL(e.api ?? "https://opentunnel.xyz")` |
| 180 838 292 | its `layer({ api: e.api ?? "https://opentunnel.xyz" })` |

The two code sites are 4 836 bytes apart, in the `chunk-na0w2vkf.js` bundle that
`remote-tunnel` imports.

## Patch that works: same-length literal swap

Replacing the literal at the two code sites with `https://opentunnel.xy0`
(unresolvable, same 22 bytes) **stops tunnel creation**: a scratch service with a
fresh home writes no `~/.local/share/opentunnel/default/tunnel.json` and logs
nothing. So the bytes we see are the bytes that execute — the bundle is not
precompiled bytecode.

That also fixes the constraint: a literal patch must stay **exactly 22 bytes**, i.e.
a URL of the form `https://` + 14 characters.

## Patch that did not work: read an env var

`e.api??"https://opentunnel.xyz"` is 31 bytes, so it can be rewritten to a same-length
expression. We used:

```
e.api??process.env.OCRELAY     (26 bytes + 5 spaces = 31)
```

and ran the patched binary as the service with `env.OCRELAY` set in `service.json`
(the service does apply that block — `Object.assign(process.env,…)` exists in the
bundle) and, separately, exported in the shell.

Result: with `OCRELAY=https://relay.example.com` the service still created a
tunnel on `opentunnel.xyz`, and with `OCRELAY` unset it *also* still created one (a
missing var should have made `new URL(undefined)` throw). So the expression is not
evaluated the way it looks in the bundled source — most likely `process` is shadowed
in that module scope, so the lookup silently yields the default. Patching to an env
lookup is therefore **not dependable**.

## What a working literal patch would require

A public origin exactly 22 bytes long, e.g. `https://ocr.example.org` (22), pointing at
the relay, with the relay's own domain and apex certificate switched to that name
(`OPENTUNNEL_DOMAIN=ocr.example.org`, `*.example.org` certificate, `*.ocr.example.org`
DNS). That changes every tunnel hostname and invalidates existing pairings, for a
patch that the next `opencode upgrade` erases.

## Conclusion

The honest fix is the dependency bump: `@opentunnel/client` **0.6.2** (2026-11-04)
reads `OPENTUNNEL_API`; opencode 2.4.1 and 2.4.3, and opencode `main` as of
2026-11-29, still pin **0.6.1**.
