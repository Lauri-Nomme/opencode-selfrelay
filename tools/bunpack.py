#!/usr/bin/env python3
"""bunpack — inspect and patch the files embedded in a Bun standalone executable.

Layout (Bun 1.4.x, Linux/ELF), reverse-engineered from
bun-v1.4.4/src/standalone_graph/StandaloneModuleGraph.rs and verified on the
opencode binary:

  ELF section ".bun"
    +0x00  u64   payload_len  (not used here; the trailer's byte_count wins)
    +0x28  payload            byte_count bytes
  payload
    modules table at payload + modules_ptr.offset, 52 bytes per file:
      name, contents, sourcemap, bytecode, module_info, bytecode_origin_path
      (six StringPointer = u32 offset, u32 length, offsets relative to payload)
      encoding u8, loader u8, module_format u8, side u8
  trailer (last 49 bytes of the payload): Offsets(32) + "\\n---- Bun! ----\\n"(17)
      byte_count u64, modules_ptr StringPointer, entry_point_id u32,
      compile_exec_argv StringPointer, flags u32

Nothing is recompressed: module contents live uncompressed in the payload, so a
patch is an equal-length in-place byte replacement. That also means a longer
replacement is not possible without rebuilding every offset in the graph, which
this tool deliberately refuses.

Usage:
  bunpack.py list   <exe> [substring]
  bunpack.py cat    <exe> <name-substring>
  bunpack.py patch  <exe> <name-substring> <old> <new> [-o out]
  bunpack.py check  <exe>
"""
import struct
import sys

TRAILER = b"\n---- Bun! ----\n"
REC = 52


class Bun:
    def __init__(self, path):
        self.path = path
        self.data = bytearray(open(path, "rb").read())
        self.section_off, self.section_size = self._find_bun_section()
        self.payload_off, self.payload_len = self._find_payload()
        self.mods = self._mods()

    # -- ELF -----------------------------------------------------------------
    def _find_bun_section(self):
        d = self.data
        assert d[:4] == b"\x7fELF" and d[4] == 2, "not a 64-bit ELF"
        shoff = struct.unpack_from("<Q", d, 0x28)[0]
        shentsize = struct.unpack_from("<H", d, 0x3A)[0]
        shnum = struct.unpack_from("<H", d, 0x3C)[0]
        shstrndx = struct.unpack_from("<H", d, 0x3E)[0]
        at = shoff + shstrndx * shentsize
        strtab_off = struct.unpack_from("<Q", d, at + 24)[0]
        for i in range(shnum):
            at = shoff + i * shentsize
            name_off, _typ = struct.unpack_from("<II", d, at)
            _flags, _addr, off, size = struct.unpack_from("<QQQQ", d, at + 8)
            end = d.index(b"\0", strtab_off + name_off)
            name = d[strtab_off + name_off:end].decode()
            if name == ".bun":
                return off, size
        raise SystemExit("no .bun section (is this a `bun build --compile` binary?)")

    def _find_payload(self):
        # The standalone graph is the .bun payload; its trailer sits at the end
        # of the section's mapped data, which can extend past sh_size.
        start = self.section_off
        t = self.data.find(TRAILER, start)
        if t < 0:
            raise SystemExit("no standalone trailer found")
        byte_count = struct.unpack_from("<Q", self.data, t - 32)[0]
        payload_off = t - byte_count
        return payload_off, byte_count

    def offs(self):
        t = self.payload_off + self.payload_len
        byte_count, mo, ml, entry, ao, al, flags = struct.unpack_from("<QIIIIII", self.data, t - 32)
        return dict(byte_count=byte_count, modules=(mo, ml), entry=entry,
                    argv=(ao, al), flags=flags)

    def _mods(self):
        # Record layout observed in opencode's Bun build (13 u32 per 52-byte
        # record; differs from the v1.4.4 source order):
        #   [0:2]   unknown/zero
        #   [2:4]   name (StringPointer, "$bunfs/root/...")
        #   [4]     encoding/loader/format/side packed
        #   [6]     display name pointer (unused)
        #   [7:9]   contents (JS source)
        #   [9:11]  sourcemap
        #   [11:13] bytecode
        o = self.offs()
        base = self.payload_off + o["modules"][0]
        n = o["modules"][1] // REC
        out = []
        for i in range(n):
            v = struct.unpack_from("<13I", self.data, base + i * REC)
            out.append(dict(index=i,
                            name=(v[2], v[3]),
                            display=(v[5], v[6]),
                            contents=(v[7], v[8]),
                            sourcemap=(v[9], v[10]),
                            bytecode=(v[11], v[12]),
                            flags=v[4]))
        return out

    def slice_of(self, ptr):
        off, ln = ptr
        return self.payload_off + off, ln

    def read(self, ptr):
        off, ln = self.slice_of(ptr)
        return bytes(self.data[off:off + ln])

    def name(self, m):
        raw = self.read(m["name"]).split(b"\0", 1)[0].decode("utf-8", "replace")
        return raw or f"<module {m['index']}>"

    def fields(self, m):
        return dict(
            name=self.name(m),
            contents=len(self.read(m["contents"])),
            sourcemap=len(self.read(m["sourcemap"])),
            bytecode=len(self.read(m["bytecode"])),
        )

    # -- commands ------------------------------------------------------------
    def cmd_list(self, needle=""):
        for m in self.mods:
            f = self.fields(m)
            if needle and needle not in f["name"]:
                continue
            print(f'{m["index"]:4d} {f["contents"]:9d} {f["bytecode"]:9d} '
                  f'{f["name"]}')
        print(f'\n{len(self.mods)} modules; flags=0x{self.offs()["flags"]:x} '
              f'entry={self.offs()["entry"]}')

    def cmd_cat(self, needle):
        hits = [m for m in self.mods if needle in self.name(m)]
        if not hits:
            raise SystemExit(f"no module matching {needle!r}")
        for m in hits:
            f = self.fields(m)
            print(f'== {f["name"]} contents={f["contents"]} bytecode={f["bytecode"]}')
            sys.stdout.buffer.write(self.read(m["contents"]))
            print()

    def cmd_extract(self, outdir):
        import os
        os.makedirs(outdir, exist_ok=True)
        for m in self.mods:
            f = self.fields(m)
            name = f["name"].replace("/$bunfs/root/", "").lstrip("/").replace("/", "_") or f"module-{m['index']}"
            for kind in ("contents", "bytecode"):
                blob = self.read(m[kind])
                if not blob:
                    continue
                with open(os.path.join(outdir, f"{m['index']:03d}-{name}.{kind}"), "wb") as fh:
                    fh.write(blob)
        print(f"extracted {len(self.mods)} modules to {outdir}")

    def cmd_env(self, var, out):
        """Make the bundled client read the API origin from $<var>.

        The compiled entry code keeps `https://opentunnel.xyz` as a bytecode
        string constant, so it cannot be turned into an expression. Instead the
        module(s) whose *source* contains the expression are forced to load from
        source (their bytecode record is zeroed) and the expression is rewritten
        to `e.api ?? process.env.<var>`, padded to the original 31 bytes.
        """
        # Match the literal alone: minification renames the receiver between
        # releases (e.api??… in 2.4.3, n.api??… in 2.4.5).
        expr = b'"https://opentunnel.xyz"'
        new = b"process.env." + var.encode()
        if len(new) > len(expr):
            raise SystemExit(f"env var name too long (max {len(expr) - len('process.env.')})")
        new += b" " * (len(expr) - len(new))
        P = self.payload_off
        d = bytearray(self.data)
        base = P + self.offs()["modules"][0]
        hits = 0
        for i, mod in enumerate(self.mods):
            off, ln = mod["contents"]
            blob = bytes(d[P + off:P + off + ln])
            n = blob.count(expr)
            if not n:
                continue
            d[P + off:P + off + ln] = blob.replace(expr, new)
            struct.pack_into("<II", d, base + i * REC + 44, 0, 0)  # bytecode = empty
            hits += n
            print(f'{self.name(mod)}: {n} expression(s) -> $%s, bytecode disabled' % var)
        if not hits:
            raise SystemExit("expression not found in any module source")
        open(out, "wb").write(d)
        print(f"wrote {out}")

    def cmd_check(self):
        o = self.offs()
        print("section .bun:", hex(self.section_off), self.section_size)
        print("payload:", hex(self.payload_off), self.payload_len)
        print("offsets:", o)
        bad = 0
        for m in self.mods:
            for key in ("name", "contents", "sourcemap", "bytecode"):
                off, ln = m[key]
                if ln and (off < 0 or off + ln > self.payload_len):
                    bad += 1
        print("modules:", len(self.mods), "out-of-range pointers:", bad)
        return 0 if bad == 0 else 1

    def cmd_patch(self, needle, old, new, out, kinds=("contents", "bytecode")):
        assert len(old) == len(new), "in-place patch must keep the same length"
        hits = [m for m in self.mods if needle in self.name(m)]
        if not hits:
            raise SystemExit(f"no module matching {needle!r}")
        payload = bytearray(self.data[self.payload_off:self.payload_off + self.payload_len])
        total = 0
        for m in hits:
            for kind in kinds:
                off, ln = m[kind]
                if not ln:
                    continue
                blob = bytes(payload[off:off + ln])
                n = blob.count(old)
                if n:
                    payload[off:off + ln] = blob.replace(old, new)
                    total += n
                    print(f'{self.name(m)} [{kind}]: {n} replacement(s)')
        if not total:
            raise SystemExit("pattern not found in module contents")
        self.data[self.payload_off:self.payload_off + self.payload_len] = payload
        open(out, "wb").write(self.data)
        print(f"wrote {out}")
        return 0


def main(argv):
    if len(argv) < 3:
        print(__doc__)
        return 2
    cmd, exe = argv[1], argv[2]
    b = Bun(exe)
    if cmd == "list":
        return b.cmd_list(argv[3] if len(argv) > 3 else "")
    if cmd == "cat":
        return b.cmd_cat(argv[3])
    if cmd == "env":
        var = argv[3]
        out = argv[5] if len(argv) > 5 and argv[4] == "-o" else exe + ".env"
        return b.cmd_env(var, out)
    if cmd == "extract":
        return b.cmd_extract(argv[3])
    if cmd == "check":
        return b.cmd_check()
    if cmd == "patch":
        out = None
        args = argv[3:]
        if "-o" in args:
            i = args.index("-o")
            out = args[i + 1]
            del args[i:i + 2]
        kinds = ["contents", "bytecode"]
        if "--kind" in args:
            i = args.index("--kind")
            kinds = [args[i + 1]]
            del args[i:i + 2]
        needle, old, new = args[0], args[1].encode(), args[2].encode()
        return b.cmd_patch(needle, old, new, out or exe + ".patched", kinds)
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv) or 0)
