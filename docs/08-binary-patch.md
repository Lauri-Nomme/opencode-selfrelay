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

## The real layout, and a tool

`tools/bunpack.py` parses the standalone graph. Bun 1.4.4 (the runtime inside this
binary) stores it in the ELF section `.bun`: a 40-byte header, then the payload, then
a 32-byte `Offsets` record and the `\n---- Bun! ----\n` trailer. Modules are 52-byte
records with six `(u32 offset, u32 length)` pointers; `opencode` has **750** of them.
Sources are **not** zstd-compressed — every module's `contents` is plain text (183 MB
extracted). The 3 982 zstd frames belong to the runtime, not the program.

```
bunpack.py list   <exe> [substring]     # modules, sizes, names
bunpack.py cat    <exe> <substring>     # print a module's source
bunpack.py extract <exe> <dir>          # 750 × contents + bytecode on disk
bunpack.py patch  <exe> <substring> <old> <new> [-o out] [--kind contents|bytecode]
bunpack.py check  <exe>                 # pointer sanity
```

**What executes is bytecode, not source.** That is why patching the two visible
`e.api??"https://opentunnel.xyz"` sites changed nothing: they belong to module 412's
*contents*. The copy the VM runs is the bytecode of the unnamed entry bundle (module
749), and its 22-byte literal is what decides the relay.

Proof: patching that literal to `https://nope.invalid  ` (same 22 bytes) makes a
scratch service stop connecting to Cloudflare at all — no tunnel, no profile. The
patch lands in the executed copy.

## Reading an env var anyway

The compiled constant cannot become an expression, but the module's *source* can.
Each module record carries both `contents` and `bytecode`; when `bytecode` is empty
the runtime compiles the source instead. So:

1. zero the bytecode pointer/length of the module whose source holds
   `e.api??"https://opentunnel.xyz"` (the 36 KB `chunk-dbm5sc7h.js`),
2. rewrite that expression to `e.api??process.env.OCRELAY` (padded to the original
   31 bytes).

`bunpack.py env <exe> OCRELAY` does both. Verified end to end:

| Run | Result |
| --- | --- |
| `OCRELAY=https://relay.example.com` | connects to `203.0.113.10:443` (this relay), tunnel created: `fwibcr5gkzwf.relay.example.com` |
| `OCRELAY` unset | no connection, no tunnel |

The installed binary is patched (`.../opencode.exe`, backup
`opencode.exe.bak-selfrelay-*`), and `~/.config/opencode/service.json` carries
`env.OCRELAY`. The tunnel domain is unchanged: hostnames remain
`<route>.<id>.relay.example.com`.

**Every `opencode upgrade` replaces the binary**; re-apply with

```bash
tools/bunpack.py env "$(readlink -f "$(command -v opencode)")" OCRELAY
```

(the command writes `<exe>.env`; install that over the binary, keeping a backup).

Then two things that are easy to forget, and each one wastes an evening:

1. **Delete the tunnel identity before restarting.** The profile in
   `~/.local/share/opentunnel/default/` is relay-agnostic: `ensure()` reuses it
   without checking which server issued it, so a profile created against
   `opentunnel.xyz` keeps producing `*.opentunnel.xyz` URLs even after the patch.
   `rm -rf ~/.local/share/opentunnel/default`, then `opencode service restart`.
2. **Check which binary the service actually runs.** The updater can stage a copy
   (`…/@opencode/.cli-*/bin/opencode.exe`) and the service keeps executing that
   inode after the installed file is replaced — `/proc/<pid>/exe` shows it with
   ` (deleted)`. If so, `opencode service stop && opencode service start` from the
   patched install; only then does `pair --remote` print a host on your relay.

## The constraint that no longer applies
