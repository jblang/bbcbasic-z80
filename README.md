# BBC BASIC+ for Z80

This is modified source code based on [BBC BASIC (Z80)](http://www.bbcbasic.co.uk/bbcbasic/z80basic.html) by R.T. Russell, who [kindly agreed](http://cowlark.com/2019-06-14-bbcbasic-opensource/index.html) to release the original sources under the [zlib](COPYING) license at the request of David Given.  David published the sources as part of his [cpmish](https://github.com/davidgiven/cpmish) project.

The original sources released by R.T. Russell are in the initial commit.  I have made the following modifications:

- Modified sources to assemble with [z88dk](https://github.com/z88dk/z88dk)'s z80asm
- Fixed a [bug](https://github.com/davidgiven/cpmish/issues/20) that causes the RUN command to hang under emulators.
- Moved hardware-specific functions from patch.asm to hardware.asm.
- Implemented CLS, TAB, and COLOUR using ANSI escape codes
- Added a Makefile and this README

Planned modifications:

- Graphics support for the TMS9918A video chip for use with my [video card](https://github.com/jblang/TMS9918A/) for the RC2014.
- Sound support for my SN76489 sound card and/or Ed Brindley's YM2149 sound card
- Joystick support for my Game Controller board supporting ColecoVision, Sega, and Atari controllers.
- Back port additional functionality from modern BBC BASIC.

## Build Instructions

Download and install [z88dk](https://github.com/z88dk/z88dk) (compile if necessary). Make sure z88dk's `bin` directory containing `z80asm` is in your path.

Run `make` to build bbcbasic.com.

If make is not available, run:

```
z80asm -obbcbasic.com -b -d -l -m main.asm exec.asm eval.asm fpp.asm hardware.asm cpm.asm ram.asm
```

## Z80MiniFrame port (this fork, branch `z80miniframe`)

This fork adds a backend for the [Z80MiniFrame](https://github.com/tomeucapo/z80miniframe)
(Z80AIO computer by Tomeu Capo). The core sources (`main.asm`,
`exec.asm`, `eval.asm`, `fpp.asm`, `ram.asm`) are **unmodified**;
the port is entirely:

- `z80mf.asm` — new backend (Tomeu Capo, 2026) replacing
  `cpm.asm` + `hardware.asm`. It implements the OS* and hardware
  interfaces on the Z80MiniFrame firmware services
  (`RST $08/$10/$18` console, `RST $20` VDP/FAT32 services):
  keyboard+serial console with a simple line editor, tokenized
  LOAD/SAVE/CHAIN, random-access files over FAT32 (8 KiB shared
  cache), `MODE`/`COLOUR`/`GCOL`/`PLOT`/`DRAW`/`CLG`/`CLS` on the
  TMS9918, `TIME` from the PIT ticks, and `*DIR`/`*TYPE`/`*ERA`/
  `*LOAD`/`*SAVE`/`*BYE` OS commands. `SOUND`/`ENVELOPE`/`POINT`/
  `ADVAL`/`TIME$` are "Not implemented" stubs, as in the generic
  `hardware.asm`.
- `build.py` — builds the port with `zmac` (the assembler the
  Z80MiniFrame firmware already requires): it converts the
  z88dk-z80asm modules above to a single zmac unit based at
  `$8300`, probes the firmware global addresses from
  `globals.inc`, and emits a CF-safe encoded image. The CP/M
  `make` target above is unchanged.

Build (needs `zmac` and `python3` in PATH):

```
make z80mf    # or: python3 build.py
```

The probe looks for `globals.inc` in `$Z80MF_FIRMWARE_INCLUDE`,
then in a sibling `../z80miniframe` checkout, and otherwise uses
the probed addresses hardcoded in `build.py` (refresh them if the
firmware RAM map moves). Outputs in this directory:

- `BBCBASIC_Z80MF.hex` — runtime image at `$8300`: send it with
  the firmware monitor `R` command over UART, then run `G8300`.
- `BBCZ80.BIN` — CF-safe version (XOR-encoded per page, with a
  decode bootstrap): from the monitor, `F` (mount CF), `L` the
  file at `$8300`, then `G<bootstrap>` (the build prints the
  address; `GC100` in the current build).

Memory map: code `$8300-$C0xx`, user program `PAGE=$C400`,
`HIMEM=$DA00` (the 8 KiB above are the backend file cache, so
files larger than 8 KiB report "File too big"). Phase 1 limits:
no `VDU` graphics driver beyond the statements above, and
`PLOT` takes no mode argument, as in the generic `hardware.asm`.