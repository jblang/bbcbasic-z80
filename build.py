#!/usr/bin/env python3
"""Build BBC BASIC (Z80) v3.00 for the Z80MiniFrame (phase 1 port).

The core sources in this repository (R.T. Russell via J.B. Langston)
are written for z88dk-z80asm and were linked as separate CP/M
modules; z80mf.asm is the Z80MiniFrame backend replacing cpm.asm
and hardware.asm.  This build:

  * converts them mechanically to a single zmac translation unit
    (zmac is the assembler the firmware already requires):
    PUBLIC/EXTERN/SECTION stripped, DEFB/DEFW/DEFM/DEFS -> zmac
    pseudo-ops, EQU -> .EQU, and file-local labels that collide
    across modules renamed with a per-file prefix (__main_...,
    __exec_..., __eval_..., __fpp_..., __z80mf_...).  Public names
    defined in exactly one module keep their name; identical EQUs
    (CR/LF/...) are emitted once.  Operator-named EQUs in eval
    (AND/OR/MOD/...) become TOKxxx because zmac parses those words
    as operators.
  * concatenates, in link order: main, exec, eval, fpp, z80mf
    (the Z80MiniFrame backend replacing cpm.asm+hardware.asm),
    ram -- at .ORG $8300.  ram.asm's ALIGN 256 becomes a zmac
    .ORG page-up expression so ACCS/BUFFER/STAVAR stay page
    aligned as the core requires.
  * probes the firmware global addresses the backend peeks
    (PIT_TICKS, SCR_CUR_X/Y, TEMPSTACK, FNAME/FSIZE/FPTR/FLEN/
    FDIRFOUND) by assembling a probe that includes globals.inc
    from a z80miniframe checkout (see firmware_include_dir()
    below), and substitutes them into the generated source, so
    the build follows the firmware low-RAM map if it moves.
    Without a checkout it falls back to the probed values
    hardcoded in FALLBACK_PROBE.

Outputs (in this directory):
  * BBCBASIC_Z80MF.hex - plain runtime image for monitor R
    (UART), then G8300.
  * BBCZ80.BIN - CF-safe image for monitor L / BASIC BLOAD:
    the runtime image loaded at $8300, XOR-encoded per 256-byte
    page (zero $FF bytes and zero >=6-bit falling bus
    transitions, the pattern that makes CF PIO transfers lose
    bytes), plus a bootstrap page right after the payload that
    decodes it in place and jumps to $8300.  Run the bootstrap
    address printed by this script (G<boot>).
"""
import os
import pathlib
import re
import subprocess
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
SRC = HERE
OUT_HEX = HERE / "BBCBASIC_Z80MF.hex"
OUT_BIN = HERE / "BBCZ80.BIN"


def firmware_include_dir():
    """Directory holding the firmware's globals.inc, or None.

    Order: $Z80MF_FIRMWARE_INCLUDE, then a sibling z80miniframe
    checkout (../z80miniframe).  A candidate may be the include
    directory itself or the repository root.
    """
    candidates = []
    env = os.environ.get("Z80MF_FIRMWARE_INCLUDE")
    if env:
        candidates.append(pathlib.Path(env).expanduser())
    candidates.append(HERE.parent / "z80miniframe" / "source" / "include")
    candidates.append(HERE.parent / "z80miniframe")
    for cand in candidates:
        if (cand / "globals.inc").exists():
            return cand
        if (cand / "include" / "globals.inc").exists():
            return cand / "include"
    return None


FIRMWARE_INCLUDE = firmware_include_dir()

# Firmware global addresses probed from z80miniframe's
# source/include/globals.inc; used only when no checkout is found.
# Refresh them by running this build next to a z80miniframe clone
# whenever the firmware low-RAM map moves.
FALLBACK_PROBE = {
    "ZPIT": 0x80A2, "ZSCRX": 0x804B, "ZSCRY": 0x804C,
    "ZTMPSTK": 0x81F2, "ZPFNAME": 0x80F9, "ZPFSIZE": 0x8104,
    "ZPPTR": 0x8123, "ZPFLEN": 0x8125, "ZPFDIRF": 0x8146,
}

LOAD = 0x8300
ZHIMEM = 0xDA00          # backend cache base == HIMEM (z80mf.asm)
KEYTAB_OFF = 0x30
MODULES = [("main", "main.asm"), ("exec", "exec.asm"),
           ("eval", "eval.asm"), ("fpp", "fpp.asm"),
           ("z80mf", "z80mf.asm"), ("ram", "ram.asm")]
PROBE_WORDS = ["PIT_TICKS", "SCR_CUR_X", "SCR_CUR_Y", "TEMPSTACK",
               "FNAME", "FSIZE", "FPTR", "FLEN", "FDIRFOUND"]
PROBE_NAMES = ["ZPIT", "ZSCRX", "ZSCRY", "ZTMPSTK",
               "ZPFNAME", "ZPFSIZE", "ZPPTR", "ZPFLEN", "ZPFDIRF"]
RESERVED = {"AND", "OR", "MOD", "DIV", "EOR", "XOR", "NOT"}


# ----------------------------------------------------------------
# z80asm -> zmac conversion (single translation unit)
# ----------------------------------------------------------------
def parse_module(text):
    pubs, defined = [], {}
    for line in text.splitlines():
        m = re.match(r"^\s*PUBLIC\s+(.+)$", line)
        if m:
            pubs += [x.strip() for x in m.group(1).split(",") if x.strip()]
            continue
        m = re.match(r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*:\s+EQU\b", line)
        if m:
            defined[m.group(1)] = "equ"
            continue
        m = re.match(r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s+EQU\b", line)
        if m:
            defined[m.group(1)] = "equ"
            continue
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*):", line)
        if m:
            defined[m.group(1)] = "label"
    return pubs, defined


def rename_outside_strings(line, renames):
    if not renames:
        return line
    parts = re.split(r'("(?:[^"\\]|\\.)*")', line)
    for i in range(0, len(parts), 2):
        subs = re.split(r"('(?:[^'\\]|\\.)*')", parts[i])
        for j in range(0, len(subs), 2):
            s = subs[j]
            for old, new in renames.items():
                s = re.sub(r"\b" + re.escape(old) + r"\b", new, s)
            subs[j] = s
        parts[i] = "".join(subs)
    return "".join(parts)


def convert(files):
    """files: [(tag, text)] -> (zmac source, {tag: rename count})."""
    info, definers, kinds = [], {}, {}
    for tag, text in files:
        pubs, defined = parse_module(text)
        info.append((tag, set(pubs), defined))
        for name, kind in defined.items():
            definers.setdefault(name, set()).add(tag)
            kinds.setdefault(name, {})[tag] = kind
    # EQUs defined identically in several modules (CR/LF/tokens):
    # keep the canonical name, emit the first definition only.
    equvals = {}
    for tag, text in files:
        for line in text.splitlines():
            m = re.match(r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*:?\s+EQU\s+(.+?)\s*(?:;.*)?$", line)
            if m:
                equvals.setdefault(m.group(1), set()).add(re.sub(r"\s+", "", m.group(2)))
    shared = {n for n, vals in equvals.items()
              if len(definers.get(n, ())) > 1 and len(vals) == 1
              and all(k == "equ" for k in kinds.get(n, {}).values())}

    renames, tokrn = {}, {}
    for tag, pubset, defined in info:
        rn = {}
        for name in defined:
            if len(definers[name]) == 1 or name in shared:
                continue
            if name in pubset and sum(1 for _, ps, _ in info if name in ps) == 1:
                continue  # canonical: the one public definition
            rn[name] = f"__{tag}_{name}"
        renames[tag] = rn
        tokrn[tag] = {n: "TOK" + n for n, k in defined.items()
                      if k == "equ" and n in RESERVED}

    emitted_equ = set()
    out = ["; BBC BASIC (Z80) v3.00 - generated by build.py; do not edit",
           "        .ORG    $8300"]
    for tag, text in files:
        rn, tk = renames[tag], tokrn[tag]
        out.append(f"; === module {tag} ===")
        for line in text.splitlines():
            if re.match(r"^\s*(PUBLIC|EXTERN|SECTION)\b", line):
                continue
            if re.match(r"^\s*ALIGN\s+256\b", line):
                out.append("        .ORG    (($)+255) & 0FF00H")
                continue
            if re.match(r"^\s*ORG\b", line) or re.match(r"^\s*END\s*$", line):
                continue
            if re.match(r"^\s*\.(XLIST|LIST|TITLE|SBTTL|PG)\b", line):
                continue
            # z80asm char escapes that zmac reads differently
            line = line.replace(r"'\''", "27H").replace(r"'\\'", "5CH")
            # operator-named EQUs: only real references (CP x, data)
            for old, new in tk.items():
                line = re.sub(r"\bCP\s+" + old + r"\b", "CP " + new, line)
                line = re.sub(r"^(\s*(?:[A-Za-z_][A-Za-z0-9_]*:)?\s*"
                              r"\.(BYTE|WORD)\b[^;]*?)\b" + old + r"\b",
                              r"\1" + new, line)
            line = rename_outside_strings(line, rn)
            m = re.match(r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*:?\s+EQU\s+(.*)$", line)
            if m:
                name = rename_outside_strings(m.group(1), tk)
                rest = rename_outside_strings(m.group(2), tk)
                if name in emitted_equ:
                    continue
                emitted_equ.add(name)
                out.append(f"{name} .EQU {rest}")
                continue
            line = re.sub(
                r"^(\s*(?:[A-Za-z_][A-Za-z0-9_]*:)?\s*)(DEFB|DEFW|DEFM|DEFS)\b",
                lambda m: m.group(1) + {"DEFB": ".BYTE", "DEFM": ".BYTE",
                                         "DEFW": ".WORD", "DEFS": ".DS"}[m.group(2)],
                line)
            out.append(line)
    out.append("        .END")
    return "\n".join(out) + "\n", {k: len(v) for k, v in renames.items()}


# ----------------------------------------------------------------
# Firmware probe + hex helpers
# ----------------------------------------------------------------
def probe_addresses(tmp):
    if FIRMWARE_INCLUDE is None:
        print("no z80miniframe globals.inc found; using FALLBACK_PROBE "
              "values (set Z80MF_FIRMWARE_INCLUDE to override)")
        return dict(FALLBACK_PROBE)
    src = tmp / "probe.asm"
    words = "\n".join(f"        .WORD   {w}" for w in PROBE_WORDS)
    src.write_text(
        '        include "globals.inc"\n'
        "        .ORG    $8600\n" + words + "\n        .END\n")
    hexpath = tmp / "probe.hex"
    r = subprocess.run(["zmac", str(src), "-I", str(FIRMWARE_INCLUDE),
                        "-o", str(hexpath)], capture_output=True, text=True)
    if r.returncode != 0 or not hexpath.exists():
        print(r.stdout[-3000:], r.stderr[-3000:], file=sys.stderr)
        sys.exit("zmac probe failed")
    mem = parse_hex(hexpath.read_text())
    return {name: mem[0x8600 + 2 * i] | mem[0x8600 + 2 * i + 1] << 8
            for i, name in enumerate(PROBE_NAMES)}


def apply_probe(asm, addrs):
    for name, value in addrs.items():
        asm, n = re.subn(rf"^({name}\s+\.EQU\s+)\S+",
                         rf"\g<1>${value:04X}", asm, count=1, flags=re.M)
        assert n == 1, f"probe placeholder {name} not found"
    return asm


def parse_hex(text):
    out, base = {}, 0
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith(":"):
            continue
        n, addr, typ = int(line[1:3], 16), int(line[3:7], 16), int(line[7:9], 16)
        data = bytes.fromhex(line[9:9 + 2 * n])
        if typ == 0x00:
            for i, b in enumerate(data):
                a = base + addr + i
                if a in out and out[a] != b:
                    raise ValueError(f"overlapping HEX records at {a:#x}")
                out[a] = b
        elif typ == 0x02:
            base = (data[0] << 8 | data[1]) << 4
        elif typ == 0x04:
            base = (data[0] << 8 | data[1]) << 16
        elif typ == 0x01:
            break
    return out


def hex_record(addr, data):
    n = len(data)
    cks = (-(n + (addr >> 8) + (addr & 0xFF) + sum(data))) & 0xFF
    return ":%02X%04X00%s%02X" % (n, addr, data.hex().upper(), cks)


def emit_hex(image):
    lines, addrs = [], sorted(image)
    start = prev = addrs[0]
    chunk = bytearray()
    for a in addrs:
        if a != prev or len(chunk) == 16:
            lines.append(hex_record(start, bytes(chunk)))
            start, chunk = a, bytearray()
        chunk.append(image[a])
        prev = a + 1
    if chunk:
        lines.append(hex_record(start, bytes(chunk)))
    lines.append(":00000001FF")
    return "\n".join(lines) + "\n"


def falling_bits(prev_byte, next_byte):
    return bin(prev_byte & (~next_byte & 0xFF)).count("1")


def listing_labels(listing, want):
    """Parse zmac -l listing stdout for label addresses (a
    'NAME:' token followed by a
    4-hex-digit address token on the same line)."""
    addrs = {}
    for line in listing.splitlines():
        toks = line.split()
        for lab in want:
            if lab + ":" in toks and lab not in addrs:
                for tok in toks:
                    if len(tok) == 4 and all(c in "0123456789ABCDEFabcdef" for c in tok):
                        addrs[lab] = int(tok, 16)
                        break
    return addrs


# ----------------------------------------------------------------
def main():
    files = [(tag, (SRC / fname).read_text(errors="ignore"))
             for tag, fname in MODULES]
    asm, nren = convert(files)
    print("module renames:", ", ".join(f"{k}={v}" for k, v in nren.items()))

    tmp = pathlib.Path(tempfile.mkdtemp(prefix="bbcbasic-"))
    addrs = probe_addresses(tmp)
    print("firmware probe:", ", ".join(f"{k}=${v:04X}" for k, v in addrs.items()))
    asm = apply_probe(asm, addrs)

    gen = tmp / "bbcbasic_z80mf.asm"
    gen.write_text(asm)
    hexpath = tmp / "bbcbasic.hex"
    r = subprocess.run(["zmac", str(gen), "-l", "-o", str(hexpath)],
                       capture_output=True, text=True)
    if r.returncode != 0 or not hexpath.exists():
        print(r.stdout[-4000:], r.stderr[-4000:], file=sys.stderr)
        sys.exit("zmac failed")
    warns = [l for l in r.stdout.splitlines() if "warning" in l.lower()]
    for w in warns[:10]:
        print("zmac:", w)
    labels = listing_labels(r.stdout, ["START", "ACCS", "BUFFER", "STAVAR", "USER"])
    missing = [w for w in ("START", "ACCS", "BUFFER", "STAVAR", "USER")
               if w not in labels]
    assert not missing, f"labels not found in listing: {missing}"
    assert labels["START"] == LOAD, labels
    for lab in ("ACCS", "BUFFER", "STAVAR"):
        assert labels[lab] % 256 == 0, f"{lab}=${labels[lab]:04X} not page aligned"
    assert labels["USER"] < ZHIMEM, labels

    image = parse_hex(hexpath.read_text())
    lo, hi = min(image), max(image)
    assert lo == LOAD, f"runtime starts at ${lo:04X}, expected ${LOAD:04X}"
    assert image[LOAD] == 0xC3, "entry at $8300 is not JP (cold start)"
    # zmac leaves .DS zero areas out of the HEX; the RAM image
    # must read as zeros there (backend vars, ram.asm scratch).
    holes = [a for a in range(lo, hi + 1) if a not in image]
    for a in holes:
        image[a] = 0
    print(f"zero-filled {len(holes)} bytes of .DS/alignment holes")

    OUT_HEX.write_text(emit_hex(image))

    # CF-safe encoded BIN: payload padded to a page boundary, then
    # one bootstrap page that XOR-decodes it in place and jumps
    # to $8300 (same scheme as the other Z80MiniFrame ports).
    payload_end = (hi + 1 + 255) & ~255
    assert payload_end + 256 <= ZHIMEM, "payload+bootstrap would hit the file cache"
    boot_org = payload_end
    payload_size = payload_end - LOAD
    assert payload_size % 256 == 0
    pages = payload_size // 256
    assert pages <= 256 - KEYTAB_OFF, "too many pages for the key table"

    plain = bytearray(payload_size)
    for a, b in image.items():
        plain[a - LOAD] = b

    boot_code = bytes((
        0xF3,                                       # DI
        0x31, LOAD & 0xFF, LOAD >> 8,               # LD SP,$8300
        0x21, LOAD & 0xFF, LOAD >> 8,               # LD HL,$8300
        0x11, (boot_org + KEYTAB_OFF) & 0xFF,
        (boot_org + KEYTAB_OFF) >> 8,               # LD DE,keytab
        0x0E, pages,                                # LD C,pages
        0x06, 0x00,                                 # LD B,0 (256)
        0x1A,                                       # LD A,(DE)
        0xAE,                                       # XOR (HL)
        0x77,                                       # LD (HL),A
        0x23,                                       # INC HL
        0x10, 0xFA,                                 # DJNZ .-6
        0x13,                                       # INC DE
        0x0D,                                       # DEC C
        0x20, 0xF4,                                 # JR NZ,page loop
        0xC3, LOAD & 0xFF, LOAD >> 8,               # JP $8300
    ))
    assert len(boot_code) <= KEYTAB_OFF

    encoded = bytearray()
    keys = []
    prev_encoded = prev_key = 0x55
    for page_index in range(pages):
        page = plain[page_index * 256:(page_index + 1) * 256]
        is_last = page_index == pages - 1

        def score(k, page=page, pe=prev_encoded, pk=prev_key, last=is_last):
            ff = bad = maxfall = 0
            prev = pe
            for raw in page:
                enc = raw ^ k
                if enc == 0xFF:
                    ff += 1
                fall = falling_bits(prev, enc)
                maxfall = max(maxfall, fall)
                if fall >= 6:
                    bad += 1
                prev = enc
            if last:
                fall = falling_bits(prev, boot_code[0])
                maxfall = max(maxfall, fall)
                if fall >= 6:
                    bad += 1
            kfall = falling_bits(pk, k)
            kbad = kfall >= 6
            if last:
                tfall = falling_bits(k, 0x55)
                kfall = max(kfall, tfall)
                kbad = kbad or tfall >= 6
            return (ff, bad, 1 if kbad else 0, maxfall, kfall, bin(k).count("1"))

        best = min(range(255), key=score)
        keys.append(best)
        enc_page = bytes(b ^ best for b in page)
        encoded.extend(enc_page)
        prev_encoded, prev_key = enc_page[-1], best

    boot_block = bytearray([0x55] * 256)
    boot_block[:len(boot_code)] = boot_code
    boot_block[KEYTAB_OFF:KEYTAB_OFF + len(keys)] = bytes(keys)
    raw_bin = bytes(encoded) + bytes(boot_block)
    assert 0xFF not in raw_bin
    maxfall = max(falling_bits(raw_bin[i], raw_bin[i + 1])
                  for i in range(len(raw_bin) - 1))
    assert maxfall <= 5, maxfall
    OUT_BIN.write_bytes(raw_bin)

    print(f"runtime ${lo:04X}-${hi:04X} ({hi - lo + 1} bytes), USER=${labels['USER']:04X}")
    print(f"wrote {OUT_HEX} (HEX via monitor R, then G{LOAD:04X})")
    print(f"wrote {OUT_BIN} ({len(raw_bin)} bytes, CF-safe; "
          f"max falling bits={maxfall})")
    print(f"CF entry: load at ${LOAD:04X}, then G{boot_org:04X}")


if __name__ == "__main__":
    main()
