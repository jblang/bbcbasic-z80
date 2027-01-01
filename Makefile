SRCS = main.asm exec.asm eval.asm fpp.asm hardware.asm cpm.asm ram.asm

bbcbasic.com: $(SRCS)
	z88dk-z80asm -obbcbasic.com -b -d -l -m $(SRCS)

# Z80MiniFrame port (z80mf.asm backend): needs zmac in PATH and,
# optionally, a sibling z80miniframe checkout to probe the
# firmware global addresses from (see build.py).  Generates
# BBCBASIC_Z80MF.hex and the CF-safe BBCZ80.BIN in this directory.
.PHONY: z80mf
z80mf: main.asm exec.asm eval.asm fpp.asm z80mf.asm ram.asm build.py
	python3 build.py

clean:
	rm -f *.o *.err *.lis *.map *.com *.bin BBCBASIC_Z80MF.hex BBCZ80.BIN
