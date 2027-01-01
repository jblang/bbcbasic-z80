;TITLE BBC BASIC (C) R.T.RUSSELL 1984
;
;BACKEND Z80MINiframe PARA BBC BASIC (Z80) VERSION 3.0
;Sustituye a cpm.asm (CP/M BDOS) y hardware.asm (ANSI/VDP RC2014)
;de la distribucion de J.B. Langston, implementando la misma
;interfaz OS* del nucleo usando los servicios del firmware
;(RST 08H/10H/18H y RST 20H) y los globales FAT32 documentados.
;
;(C) Copyright R.T.Russell 1987 (nucleo, ver COPYING)
;Modulo de soporte: Tomeu Capo, 2026. Licencia zlib (COPYING).
;
;FASE 1 (esta version):
;- Consola unificada teclado+serie (RST 10H/18H), GETKEY con
;  timeout por PIT_TICKS, TRAP/ESC/Ctrl-C/Ctrl-S, editor de linea simple.
;- LOAD/SAVE/CHAIN enteros via F32LOAD/F32SAVE.
;- OPENIN/OPENOUT/OPENUP/BGET#/BPUT#/PTR#/EXT#/EOF# con cache
;  de un fichero de 8 KiB compartida entre canales (memoria
;  $DA00-$F9FF; HIMEM=$DA00 en OSINIT). Ficheros >8 KiB: error.
;- OSCLI: BYE/CPM, DIR, ERASE/ERA, LOAD, SAVE, TYPE, ESC, OPT,
;  RESET. EXEC/SPOOL/DRIVE/RENAME: "Bad command".
;- Grafico: MODE (0-3), COLOUR, GCOL, PLOT, DRAW, MOVE, CLG,
;  CLS y TAB/POS/VPOS via servicios VDP. POINT/SOUND/ENVEL/
;  ADVAL/TIME$/GETIMS: stub "Not implemented" (como el generico).
;- TIME/TIME=: reloj en centisegundos desde PIT_TICKS+offset.
;
;IMPORTANTE (ABI firmware): RST 20H restaura AF/B/HL del
;llamante (ver source/main.asm $0020), asi que el carry/A de
;F32LOAD/F32SAVE/F32DEL no llegan aqui. El exito se detecta
;por los globales FDIRFOUND/FSIZE/FLEN (ver LOADF/SAVEF).

	PUBLIC	OSINIT
	PUBLIC	OSRDCH
	PUBLIC	OSWRCH
	PUBLIC	OSLINE
	PUBLIC	OSSAVE
	PUBLIC	OSLOAD
	PUBLIC	OSOPEN
	PUBLIC	OSSHUT
	PUBLIC	OSBGET
	PUBLIC	OSBPUT
	PUBLIC	OSSTAT
	PUBLIC	GETEXT
	PUBLIC	GETPTR
	PUBLIC	PUTPTR
	PUBLIC	PROMPT
	PUBLIC	RESET
	PUBLIC	LTRAP
	PUBLIC	TRAP
	PUBLIC	OSCLI
	PUBLIC	OSKEY
	PUBLIC	OSCALL
	PUBLIC	CLG
	PUBLIC	COLOUR
	PUBLIC	DRAW
	PUBLIC	ENVEL
	PUBLIC	GCOL
	PUBLIC	MODE
	PUBLIC	MOVE
	PUBLIC	PLOT
	PUBLIC	SOUND
	PUBLIC	ADVAL
	PUBLIC	POINT
	PUBLIC	GETIMS
	PUBLIC	PUTIMS
	PUBLIC	CLRSCN
	PUBLIC	PUTCSR
	PUBLIC	GETCSR
	PUBLIC	PUTIME
	PUBLIC	GETIME

	EXTERN	EXTERR
	EXTERN	ESCAPE
	EXTERN	ERROR
	EXTERN	EXPRI
	EXTERN	COMMA
	EXTERN	XEQ
	EXTERN	USER
	EXTERN	PAGE
	EXTERN	TOP

CR	EQU	0DH
LF	EQU	0AH
ESC	EQU	1BH
BEL	EQU	07H

;Servicios RST 20H (ABI: source/include/svcroutine.inc)
ZSVCCOL		EQU	10		;VDSETCOL
ZSVCPOS		EQU	12		;VDSETPOS
ZSVCMODE	EQU	13		;VDMODE
ZSVPLOT		EQU	17		;VDPLOT
ZSVLINE		EQU	18		;VDLINE
ZSVCWAIT	EQU	30		;KBWAITKEY (no usado en fase 1)
ZSVCDIR		EQU	31		;F32DIRSVC
ZSVLOAD		 EQU	34		;F32LOADSVC
ZSVSAVE		EQU	35		;F32SAVESVC
ZSVDEL		EQU	36		;F32DELSVC
ZSVMOUNT	EQU	37		;F32MOUNTSVC

;Direcciones firmware (probe de build.py sobre globals.inc;
;valores dummy aqui - build.py los sustituye en la copia
;generada. No mover la cadena de globales (ver globals.inc).
ZPIT		EQU	0		;PIT_TICKS
ZSCRX		EQU	0		;SCR_CUR_X
ZSCRY		EQU	0		;SCR_CUR_Y
ZTMPSTK		EQU	0		;TEMPSTACK
ZPFNAME		EQU	0		;FNAME (11 bytes 8.3)
ZPFSIZE		EQU	0		;FSIZE (4 bytes)
ZPPTR		EQU	0		;FPTR (2 bytes)
ZPFLEN		EQU	0		;FLEN (2 bytes)
ZPFDIRF		EQU	0		;FDIRFOUND (1 byte)

ZHIMEM		EQU	0DA00H		;HIMEM devuelto por OSINIT
ZCACHE		EQU	0DA00H		;cache de fichero (8 KiB)
ZCACHESZ	EQU	8192

;Entradas de canal (18 bytes): mode,dirty,name11,ptr,size
EMODE	EQU	0
EDIRTY	EQU	1
ENAME	EQU	2
EPTR	EQU	13
ESIZE	EQU	15
ESZS		EQU	18

;FLAGS bits (como cpm.asm): 0 EXEC,1 SPOOL,2 PRINTER,
;3 EDIT (sin uso en fase 1), 6 ESC desactivado, 7 ESCAPE
FLAGS:		DEFB	0
INKEY:		DEFB	0
INKEY2:		DEFB	0		;segundo char sondeado (cola TEST)
TRPCNT:		DEFB	10
TSTCNT:		DEFB	16
OPTVAL:		DEFB	0
CFOK:		DEFB	0
FCURR:		DEFB	0		;canal en cache (0=ninguno)
CHN:		DEFB	0		;canal scratch
ZTGT:		DEFB	0
ENTPTR:		DEFW	0		;entrada de CHN
ZBYTE:		DEFB	0
ZCSZ:		DEFW	0		;size de PTRSIZE (DE se machaca)
GKW:		DEFW	0		;espera GETKEY (ticks PIT)
GKS:		DEFW	0		;tick inicial GETKEY
EDSTART:	DEFW	0
EDC:		DEFB	0
ZIO_DST:	DEFW	0		;destino/origen LOADF/SAVEF
ZIO_LEN:	DEFW	0		;capacidad/longitud LOADF/SAVEF
ZOPMODE:	DEFB	0
ZX1:		DEFW	0
ZY1:		DEFW	0
ZX2:		DEFW	0
ZY2:		DEFW	0
ZHEXOK:		DEFB	0
ZSRC:		DEFW	0		;puntero comando OSCLI
ZTAB:		DEFW	0
ZTAB0:		DEFW	0
ZCLIP:		DEFW	0
CMODE:		DEFB	2
CGCOL:		DEFB	70H		;color celda GCOL (fg<<4|bg, TMS)
ZFG:		DEFB	7		;color texto BBC (0-7)
ZBG:		DEFB	0
ZBDROP:		DEFB	5		;backdrop TMS (default firmware)
ZSETCOL:	DEFB	0F5H		;byte VDSETCOL (fg<<4|bg TMS)
TEXTX:		DEFW	0
TEXTY:		DEFW	0
ZTIMEOFF:	DEFS	4		;offset TIME (cs, little-endian)
ZTMV:		DEFS	4
ZTKHI:		DEFB	0
FTAB:		DEFS	7*ESZS		;canales 1..7

;----------------------------------------------------------------
;OSINIT - inicializar backend, montar CF, devolver HIMEM/PAGE
;         Z=1 (sin auto-arranque: no hay cola CP/M)
;----------------------------------------------------------------
OSINIT:		XOR	A
		LD	(FLAGS),A
		LD	(INKEY),A
		LD	(INKEY2),A
		LD	(OPTVAL),A
		LD	(FCURR),A
		LD	(CFOK),A
		LD (ZFG),A		;0 -> ajustado abajo
		LD (ZBG),A
		LD	A,10
		LD	(TRPCNT),A
		LD	A,16
		LD	(TSTCNT),A
		LD	A,7
		LD	(ZFG),A
		LD	A,2
		LD	(CMODE),A
		LD	A,70H
		LD	(CGCOL),A
		LD	A,5
		LD	(ZBDROP),A
		LD	A,0F5H
		LD	(ZSETCOL),A
		LD	HL,ZTIMEOFF
		LD	B,4
ZTIO1:		LD	(HL),0
		INC	HL
		DJNZ	ZTIO1
		LD	HL,FTAB
		LD	B,7*ESZS
ZTIO2:		LD	(HL),0
		INC	HL
		DJNZ	ZTIO2
		CALL	TRYMOUNT
		XOR	A			;Z=1 sin autorun
		LD	DE,ZHIMEM
		LD	HL,USER
		RET

;TRYMOUNT - montar si CFOK=0; no fatal. Preserva todo
TRYMOUNT:	PUSH	AF
		PUSH	BC
		PUSH	DE
		PUSH	HL
		LD	A,(CFOK)
		OR	A
		JR	NZ,TMOK
		LD	B,ZSVMOUNT
		RST	20H
		JR	C,TMX
		LD	A,1
		LD	(CFOK),A
TMX:		POP	HL
		POP	DE
		POP	BC
		POP	AF
		RET
TMOK:		POP	HL
		POP	DE
		POP	BC
		POP	AF
		RET

;ENSUREMNT - montar o error fatal. Preserva BC,DE,HL
ENSUREMNT:	PUSH	AF
		LD	A,(CFOK)
		OR	A
		JR	NZ,ENOK
		POP	AF
		PUSH	AF
		PUSH	BC
		PUSH	DE
		PUSH	HL
		LD	B,ZSVMOUNT
		RST	20H
		POP	HL
		POP	DE
		POP	BC
		JR	C,ENFAIL
		LD	A,1
		LD	(CFOK),A
ENOK:		POP	AF
		RET
ENFAIL:		POP	AF
		LD	A,200
		CALL	EXTERR
		DEFM	"Disc error"
		DEFB	0

;----------------------------------------------------------------
;Consola
;----------------------------------------------------------------
;FASTOUT - A=char; preserva todo (salvo flags)
;FASTOUT - A=char. $07 (BEL) suena en el PSG y no se imprime:
;sin esto, el VDP lo pinta como el glifo 7 (un punto).
;Periodo 142 (~880 Hz), 5 ticks PIT (100 ms). Si PIT_TICKS==0
;no hay PIT (Z80FRAME): el tono no caducaria nunca, se omite.
FASTOUT:	CP	07H
		JR	NZ,FASTOUT_PUTC
		PUSH	AF
		PUSH	BC
		PUSH	DE
		PUSH	HL
		LD	HL,(ZPIT)
		LD	A,H
		OR	L
		JR	Z,FASTOUT_BX
		LD	DE,142
		LD	HL,5
		LD	B,33			;PSGSND
		RST	20H
FASTOUT_BX:	POP	HL
		POP	DE
		POP	BC
		POP	AF
		RET
FASTOUT_PUTC:	PUSH	AF
		PUSH	BC
		PUSH	DE
		PUSH	HL
		RST	08H
		POP	HL
		POP	DE
		POP	BC
		POP	AF
		RET

;TEST - sondeo ESC/Ctrl-C/Ctrl-S (diezmado: 1 de cada 16 llamadas).
;Preserva BC,DE,HL. Consume un char si hay: Ctrl-S pausa,
;ESC y Ctrl-C (RUN/STOP) marcan FLAGS.7 (salvo FLAGS.6), resto
;va a la cola INKEY/INKEY2. Con la cola llena no se sondea
;(el char sondeado se perderia al guardarlo).
TEST:		LD	A,(INKEY)
		OR	A
		JR	Z,TSTPOLL
		LD	A,(INKEY2)
		OR	A
		RET	NZ
TSTPOLL:	PUSH	DE
		PUSH	HL
		PUSH	BC
		LD	A,(TSTCNT)
		DEC	A
		LD	(TSTCNT),A
		JR	NZ,TSTX
		LD	A,16
		LD	(TSTCNT),A
		RST	18H
		OR	A
		JR	Z,TSTX
		RST	10H
		LD	B,A			;B = char sondeado
		CP	13H			;Ctrl-S: pausa
		JR	Z,TSTPAUSE
		CP	ESC
		JR	Z,TSTESC
		CP	03H			;Ctrl-C (RUN/STOP): break como ESC
		JR	Z,TSTESC
		LD	HL,INKEY
		LD	A,(HL)
		OR	A
		JR	Z,TSTSTO
		INC	HL			;INKEY lleno: va a INKEY2
TSTSTO:		LD	(HL),B
		JR	TSTX
TSTPAUSE:	RST	10H			;esperar tecla de seguir (sin consumir la cola)
TSTX:		POP	BC
		POP	HL
		POP	DE
		RET
TSTESC:		LD	HL,FLAGS
		BIT	6,(HL)
		JR	NZ,TSTX2
		SET	7,(HL)
TSTX2:		JR	TSTX

;TEST20 - sondeo inmediato (lo llama TRAP cada 20)
TEST20:		LD	HL,TRPCNT
		LD	(HL),20
		LD	A,1
		LD	(TSTCNT),A		;fuerza sondeo en TEST
		JP	TEST

;TRAP/LTRAP - abortar si ESCAPE marcado (contrato cpm.asm)
TRAP:		LD	HL,TRPCNT
		DEC	(HL)
		CALL	Z,TEST20
LTRAP:		LD	A,(FLAGS)
		OR	A
		RET	P
ABORT:		LD	HL,FLAGS
		RES	7,(HL)
		JP	ESCAPE

;OSWRCH - A=char. No destruye (TEST + RST 08H)
OSWRCH:		PUSH	AF
		CALL	TEST
		POP	AF
		JP	FASTOUT

;SETESC - marca FLAGS.7 (salvo FLAGS.6). Preserva todo salvo flags.
SETESC:		PUSH	HL
		LD	HL,FLAGS
		BIT	6,(HL)
		JR	NZ,SETESCX
		SET	7,(HL)
SETESCX:	POP	HL
		RET

;OSRDCH - A=char bloqueante (teclado o serie via RST 10H).
;Destruye A,F. La cola INKEY/INKEY2 tiene prioridad. Como en
;cpm.asm, ESC y Ctrl-C marcan ademas el flag de escape.
OSRDCH:		LD	A,(INKEY)
		OR	A
		JR	Z,OSRD2
		LD	B,A
		LD	A,(INKEY2)
		LD	(INKEY),A
		XOR	A
		LD	(INKEY2),A
		LD	A,B
		JR	OSRDX
OSRD2:		LD	A,(INKEY2)
		OR	A
		JR	Z,OSRD1
		LD	B,A
		XOR	A
		LD	(INKEY2),A
		LD	A,B
		JR	OSRDX
OSRD1:		RST	10H
OSRDX:		CP	ESC
		JR	Z,OSRDESC
		CP	03H			;Ctrl-C (RUN/STOP)
		RET	NZ
OSRDESC:	JP	SETESC

;RDPTICK - HL = PIT_TICKS
RDPTICK:	LD	HL,(ZPIT)
		RET

;GETKEY - HL=timeout cs (0=infinito). Carry=1 si char (A),
;carry=0 si timeout (A=0). Preserva BC.
GETKEY:		PUSH	BC
		LD	A,H
		OR	L
		JR	Z,GKINF
		SRL	H
		RR	L			;cs -> ticks (20 ms)
		LD	A,H
		OR	L
		JR	NZ,GK1
		LD	L,1			;minimo 1 tick
GK1:		LD	(GKW),HL
		CALL	RDPTICK
		LD	(GKS),HL
GKLP:		RST	18H
		OR	A
		JR	NZ,GKGOT
		CALL	RDPTICK
		LD	DE,(GKS)
		OR	A
		SBC	HL,DE			;HL=transcurrido
		LD	DE,(GKW)
		OR	A
		SBC	HL,DE
		JR	C,GKLP
		XOR	A
		POP	BC
		RET			;carry=0 timeout
GKGOT:		RST	10H
		SCF
		POP	BC
		RET
GKINF:		RST	18H
		OR	A
		JR	Z,GKINF
		RST	10H
		SCF
		POP	BC
		RET

;OSKEY - HL=timeout cs. Carry=1 char en A, 0 timeout.
;Como en cpm.asm, ESC y Ctrl-C marcan ademas el flag de escape
;(el char se devuelve igualmente).
OSKEY:		LD	A,(INKEY)
		OR	A
		JR	Z,OSK2
		LD	B,A
		LD	A,(INKEY2)
		LD	(INKEY),A
		XOR	A
		LD	(INKEY2),A
		LD	A,B
		JR	OSKX
OSK2:		LD	A,(INKEY2)
		OR	A
		JR	Z,OSK1
		LD	B,A
		XOR	A
		LD	(INKEY2),A
		LD	A,B
		JR	OSKX
OSK1:		CALL	GETKEY
		RET	NC
OSKX:		CP	ESC
		JR	Z,OSKESC
		CP	03H			;Ctrl-C (RUN/STOP)
		JR	NZ,OSKRET
OSKESC:		CALL	SETESC
OSKRET:		SCF
		RET

;PROMPT - '>' sin TEST (como WRCH en cpm.asm)
PROMPT:		LD	A,'>'
		JP	FASTOUT

;RESET - *OPT 0
RESET:		XOR	A
		LD	(OPTVAL),A
		RET

;----------------------------------------------------------------
;OSLINE - HL=buffer (L=0). Rellena terminado en CR, A=0.
;Editor simple: CR termina, BKSP/DEL borra, Ctrl-U cancela
;linea, ESC y Ctrl-C abortan via ESCAPE. Cursores y resto de controles
;se ignoran. Eco via OSWRCH.
;----------------------------------------------------------------
OSLINE:		LD	(EDSTART),HL
EDLP:		CALL	OSRDCH
		LD	(EDC),A
		CP	CR
		JP	Z,EDEND
		CP	LF
		JR	Z,EDLP
		CP	ESC
		JR	Z,EDESC
		CP	03H			;Ctrl-C (RUN/STOP)
		JR	Z,EDESC
		CP	15H			;Ctrl-U
		JR	Z,EDKILL
		CP	08H
		JR	Z,EDBS
		CP	7FH
		JR	Z,EDBS
		CP	01H
		JR	Z,EDLP
		CP	02H
		JR	Z,EDLP
		CP	04H
		JR	Z,EDLP
		CP	05H
		JR	Z,EDLP
		CP	' '
		JR	C,EDLP
		LD	A,(EDC)
		LD	(HL),A
		INC	HL
		LD	A,L
		OR	A
		JR	Z,EDFULL
		LD	A,(EDC)
		CALL	OSWRCH
		JR	EDLP
EDFULL:		DEC	HL
		LD	A,BEL			;FASTOUT lo convierte en pitido PSG
		CALL	FASTOUT
		JR	EDEND
EDBS:		LD	DE,(EDSTART)
		LD	A,L
		SUB	E
		JR	NZ,EDDEL	;byte bajo distinto: no esta vacia
		LD	A,H
		SUB	D
		JR	Z,EDBELL	;HL==EDSTART: linea vacia
EDDEL:		DEC	HL
		LD	A,08H
		CALL	OSWRCH
		LD	A,' '
		CALL	OSWRCH
		LD	A,08H
		CALL	OSWRCH
		JP	EDLP
EDBELL:		LD	A,BEL			;pitido PSG via FASTOUT, sin imprimir
		CALL	FASTOUT
		JP	EDLP
EDKILL:		LD	A,CR
		CALL	OSWRCH
		LD	A,LF
		CALL	OSWRCH
		LD	HL,(EDSTART)
		JP	EDLP
EDESC:		LD	HL,FLAGS
		SET	7,(HL)
		JP	ABORT
EDEND:		LD	(HL),CR
		LD	A,CR
		CALL	OSWRCH
		LD	A,LF
		CALL	OSWRCH
		XOR	A
		RET

;----------------------------------------------------------------
;Nombre de fichero: CVTNAME
;HL = nombre terminado en CR (admite "comillas", unidad X:,
;extension .EXT; sin extension -> .BBC). Escribe ZPFNAME
;(11 bytes). Devuelve HL al terminador tras el nombre.
;Destruye A,B,C,D,E,H,L.
;----------------------------------------------------------------
CVTNAME:	LD	DE,ZPFNAME
		LD	B,11
		LD	A,' '
CVFILL:		LD	(DE),A
		INC	DE
		DJNZ	CVFILL
		LD	DE,ZPFNAME
CVSKIPSP:	LD	A,(HL)
		CP	' '
		JR	NZ,CVSK1
		INC	HL
		JR	CVSKIPSP
CVSK1:		CP	'"'
		JR	NZ,CVSK2
		INC	HL
CVSK2:		LD	A,(HL)
		INC	HL
		LD	C,A
		LD	A,(HL)
		CP	':'
		JR	NZ,CVSK3
		LD	A,C
		CP	'A'
		JR	C,CVSK3
		CP	'z'+1
		JR	NC,CVSK3
		INC	HL			;salta unidad X:
		JR	CVSK2
CVSK3:		DEC	HL
		LD	B,8
CVNM:		LD	A,(HL)
		CALL	CVTERM
		JR	Z,CVDONE
		CP	'.'
		JR	Z,CVEXT
		CALL	CVUPR
		LD	(DE),A
		INC	DE
		INC	HL
		DJNZ	CVNM
		;nombre lleno: saltar resto hasta terminador o '.'
CVNM2:		LD	A,(HL)
		CALL	CVTERM
		JR	Z,CVDONE
		CP	'.'
		JR	Z,CVEXT
		INC	HL
		JR	CVNM2
CVEXT:		INC	HL
		LD	DE,ZPFNAME+8
		LD	B,3
CVEX:		LD	A,(HL)
		CALL	CVTERM
		JR	Z,CVDONE
		CALL	CVUPR
		LD	(DE),A
		INC	DE
		INC	HL
		DJNZ	CVEX
		JR	CVSKIP2
CVSKIP2:	LD	A,(HL)
		CALL	CVTERM
		JR	Z,CVDONE
		INC	HL
		JR	CVSKIP2
CVDONE:		LD	A,(ZPFNAME+8)
		CP	' '
		JR	NZ,CVRET
		LD	DE,ZPFNAME+8
		LD	A,'B'
		LD	(DE),A
		INC	DE
		LD	(DE),A
		INC	DE
		LD	A,'C'
		LD	(DE),A
CVRET:		RET
CVTERM:		CP	CR
		RET	Z
		CP	' '
		RET	Z
		CP	'"'
		RET	Z
		CP	'='
		RET
CVUPR:		CP	'a'
		RET	C
		CP	'z'+1
		RET	NC
		AND	5FH
		RET

;NOTA: CVTNAME devuelve HL solo de forma aproximada (los
;llamantes que necesitan seguir parseando, OSCLI LOAD/SAVE,
;usan CVTNAME2 que devuelve HL al terminador real).
CVTNAME2:	;HL=nombre -> ZPFNAME, HL=tras nombre (terminador)
		PUSH	HL
		CALL	CVTNAME
		POP	HL
		LD	B,0
CV2LP:		LD	A,(HL)
		INC	HL
		CALL	CVTERM
		JR	Z,CV2RET
		CP	'.'
		JR	Z,CV2LP
		DJNZ	CV2LP
		JR	CV2LP
CV2RET:		DEC	HL
		RET

;HEXPARSE - HL=text. DE=valor (0 si no hay digitos), ZHEXOK=1
;si hubo digitos. HL al primer no-hex (sin saltar espacios
;finales: el llamante usa SKIPSPHL). Destruye A,B,C,H,L.
HEXPARSE:	LD	DE,0
		LD	A,0
		LD	(ZHEXOK),A
		CALL	SKIPSPHL
HEXLP:		LD	A,(HL)
		CALL	HEXDIG
		JR	C,HEXRET
		LD	A,1
		LD	(ZHEXOK),A
		EX	DE,HL
		ADD	HL,HL
		ADD	HL,HL
		ADD	HL,HL
		ADD	HL,HL
		EX	DE,HL
		OR	E
		LD	E,A
		INC	HL
		JR	HEXLP
HEXRET:		RET
HEXDIG:		CP	'0'
		JR	C,HEXBADD
		CP	'9'+1
		JR	C,HEXDIG1
		CP	'A'
		JR	C,HEXBADD
		CP	'F'+1
		JR	NC,HEXBADD
		SUB	'A'-10
		OR	A
		RET
HEXDIG1:	SUB	'0'
		OR	A
		RET
HEXBADD:	SCF
		RET

SKIPSPHL:	LD	A,(HL)
		CP	' '
		RET	NZ
		INC	HL
		JR	SKIPSPHL

;----------------------------------------------------------------
;LOADF - carga ZPFNAME en ZIO_DST con capacidad ZIO_LEN.
;Carry=1 error (A=1 no encontrado,2 sin espacio,3 disco),
;carry=0 ok (HL=longitud real). Destruye todo salvo BC.
;----------------------------------------------------------------
LOADF:		PUSH	BC
		LD	HL,(ZIO_DST)
		LD	(ZPPTR),HL
		LD	HL,(ZIO_LEN)
		LD	(ZPFLEN),HL
		XOR	A
		LD	(ZPFDIRF),A
		LD	B,ZSVLOAD
		RST	20H
		LD	A,(ZPFDIRF)
		CP	2
		JR	Z,LFFOUND
		OR	A
		JR	Z,LFIOERR
		LD	A,1			;slot libre: no existe
		SCF
		POP	BC
		RET
LFIOERR:	LD	A,3
		SCF
		POP	BC
		RET
LFFOUND:	LD	A,(ZPFSIZE+2)
		OR	A
		JR	NZ,LFRANGE
		LD	A,(ZPFSIZE+3)
		OR	A
		JR	NZ,LFRANGE
		LD	HL,(ZPFSIZE)
		LD	DE,(ZIO_LEN)
		OR	A
		SBC	HL,DE
		JR	C,LFOK
		JR	Z,LFOK
LFRANGE:	LD	A,2
		SCF
		POP	BC
		RET
LFOK:		LD	HL,(ZPFSIZE)
		LD	D,H
		LD	E,L
		OR	A
		POP	BC
		RET

;SAVEF - guarda ZIO_LEN bytes de ZIO_DST como ZPFNAME.
;Carry=1 error. Verifica la entrada comprometida con una
;sonda de carga de capacidad 0 (FSIZE debe coincidir).
;Destruye todo salvo BC(?). HL=longitud en ok.
SAVEF:		PUSH	BC
		PUSH	DE
		LD	HL,(ZIO_DST)
		LD	(ZPPTR),HL
		LD	HL,(ZIO_LEN)
		LD	(ZPFLEN),HL
		XOR	A
		LD	(ZPFDIRF),A
		LD	B,ZSVSAVE
		RST	20H
		LD	A,(ZPFDIRF)
		OR	A
		JR	Z,SFERR
		;sonda: LOADF cap 0 -> FDIRFOUND=2 y FSIZE=len
		LD	HL,(ZIO_DST)
		LD	(ZPPTR),HL
		LD	HL,0
		LD	(ZPFLEN),HL
		XOR	A
		LD	(ZPFDIRF),A
		LD	B,ZSVLOAD
		RST	20H
		LD	A,(ZPFDIRF)
		CP	2
		JR	NZ,SFERR
		LD	A,(ZPFSIZE+2)
		OR	A
		JR	NZ,SFERR
		LD	A,(ZPFSIZE+3)
		OR	A
		JR	NZ,SFERR
		LD	HL,(ZPFSIZE)
		LD	DE,(ZIO_LEN)
		OR	A
		SBC	HL,DE
		JR	Z,SFOK
SFERR:		LD	A,3
		SCF
		POP	DE
		POP	BC
		RET
SFOK:		LD	HL,(ZIO_LEN)
		OR	A
		POP	DE
		POP	BC
		RET

;OSLOAD - HL=nombre, DE=destino, BC=capacidad.
;Ok: carry=1. Sin espacio: carry=0. No encontrado: EXTERR.
OSLOAD:		LD	(ZIO_DST),DE
		LD	(ZIO_LEN),BC
		PUSH	HL
		CALL	ENSUREMNT
		POP	HL
		CALL	CVTNAME
		CALL	LOADF
		JR	NC,OSLOK
		CP	2
		JR	Z,OSLRANGE
		CP	1
		JR	Z,OSLNF
		LD	A,200
		CALL	EXTERR
		DEFM	"Disc error"
		DEFB	0
OSLNF:		LD	A,214
		CALL	EXTERR
		DEFM	"File not found"
		DEFB	0
OSLOK:		SCF			;carry=1: cargado
		RET
OSLRANGE:	XOR	A			;carry=0: sin espacio
		RET

;OSSAVE - HL=nombre, DE=origen, BC=longitud. Errores EXTERR.
OSSAVE:		LD	(ZIO_DST),DE
		LD	(ZIO_LEN),BC
		PUSH	HL
		CALL	ENSUREMNT
		POP	HL
		CALL	CVTNAME
		CALL	SAVEF
		RET	NC
		LD	A,198
		CALL	EXTERR
		DEFM	"Disk full"
		DEFB	0

;OSCALL - existe por compatibilidad con el contrato cpm.asm
OSCALL:		RET

;----------------------------------------------------------------
;Canales de fichero (cache compartida ZCACHE)
;----------------------------------------------------------------
;CHENTQ - E=canal -> HL=entrada en ENTPTR, Z=1 si cerrado/
;invalido (HL=0). Destruye A,B,C,D,H,L (E se conserva).
CHENTQ:		LD	A,E
		CP	1
		JR	C,CHQNO
		CP	8
		JR	NC,CHQNO
		LD	(CHN),A
		DEC	A
		LD	L,A
		LD	H,0
		ADD	HL,HL
		ADD	HL,HL
		ADD	HL,HL
		ADD	HL,HL			;*16
		LD	D,H
		LD	E,L
		SRL	H
		RR	L
		SRL	H
		RR	L
		SRL	H
		RR	L
		SRL	H
		RR	L			;/16 (vuelve a chan-1)
		ADD	HL,HL			;*2
		ADD	HL,DE			;*16+*2 = *18
		LD	DE,FTAB
		ADD	HL,DE
		LD	(ENTPTR),HL
		LD	A,(HL)
		OR	A
		RET	NZ			;Z=0 abierto
CHQNO:		LD	HL,0
		LD	(ENTPTR),HL
		XOR	A
		INC	A			;Z=0... ajustado abajo
		DEC	A			;A=0,Z=1
		RET

;CHENT - como CHENTQ pero error "Channel" si no abierto.
;Destruye A,B,C,D,E,H,L.
CHENT:		CALL	CHENTQ
		RET	NZ
		LD	A,222
		CALL	EXTERR
		DEFM	"Channel"
		DEFB	0

;ALLOCENT - HL=entrada libre (o EXTERR "Too many open files"),
;E=canal, CHN=canal. El llamante pone nombre/modo/tamano.
ALLOCENT:	LD	HL,FTAB
		LD	B,7
		LD	C,1
ALCLP:		LD	A,(HL)
		OR	A
		JR	Z,ALFOUND
		LD	DE,ESZS
		ADD	HL,DE
		INC	C
		DJNZ	ALCLP
		LD	A,192
		CALL	EXTERR
		DEFM	"Too many open files"
		DEFB	0
ALFOUND:	LD	(ENTPTR),HL
		LD	A,C
		LD	(CHN),A
		LD	E,A
		RET

;CPNAME2FNAME - HL=entrada: copia su nombre (11) a ZPFNAME
CPNAME2FNAME:	PUSH	BC
		PUSH	DE
		PUSH	HL
		LD	DE,ENAME
		ADD	HL,DE
		LD	DE,ZPFNAME
		LD	BC,11
		LDIR
		POP	HL
		POP	DE
		POP	BC
		RET

;FLUSHENT - HL=entrada: si es de escritura y esta sucia,
;guarda ZCACHE en disco y limpia dirty. Preserva HL.
FLUSHENT:	PUSH	BC
		PUSH	DE
		PUSH	HL
		LD	A,(HL)
		CP	2
		JR	C,FLXRET
		LD	DE,EDIRTY
		ADD	HL,DE
		LD	A,(HL)
		OR	A
		JR	Z,FLXRET
		POP	HL
		PUSH	HL
		CALL	CPNAME2FNAME
		LD	HL,(ENTPTR)
		LD	DE,ESIZE
		ADD	HL,DE
		LD	A,(HL)
		INC	HL
		LD	H,(HL)
		LD	L,A
		LD	(ZIO_LEN),HL
		LD	HL,ZCACHE
		LD	(ZIO_DST),HL
		CALL	SAVEF
		JR	C,FLXERR
		LD	HL,(ENTPTR)
		LD	DE,EDIRTY
		ADD	HL,DE
		LD	(HL),0
FLXRET:		POP	HL
		POP	DE
		POP	BC
		RET
FLXERR:		POP	HL
		POP	DE
		POP	BC
		LD	A,198
		CALL	EXTERR
		DEFM	"Disk full"
		DEFB	0

;FLUSHCUR - guarda el canal en cache si hay y esta sucio
FLUSHCUR:	PUSH	BC
		PUSH	DE
		PUSH	HL
		LD	A,(FCURR)
		OR	A
		JR	Z,FLCX
		LD	E,A
		CALL	CHENT
		LD	HL,(ENTPTR)
		CALL	FLUSHENT
FLCX:		POP	HL
		POP	DE
		POP	BC
		RET

;CHSWITCH - canal destino en ZTGT (CHENT machaca E):
;deja su fichero en ZCACHE. Preserva BC. Destruye el resto.
CHSWITCH:	LD	A,(ZTGT)
		LD	E,A
		LD	A,(FCURR)
		CP	E
		RET	Z
		CALL	FLUSHCUR
		LD	A,(ZTGT)
		LD	E,A
		CALL	CHENT
		LD	HL,(ENTPTR)
		LD	A,(HL)
		CP	2
		JR	Z,CHSSET			;OUT: cache vacia logica
		CALL	CPNAME2FNAME
		LD	HL,ZCACHE
		LD	(ZIO_DST),HL
		LD	HL,ZCACHESZ
		LD	(ZIO_LEN),HL
		CALL	LOADF
		JR	C,CHSNF
		PUSH	HL
		LD	HL,(ENTPTR)
		LD	DE,ESIZE
		ADD	HL,DE
		POP	BC
		LD	(HL),C
		INC	HL
		LD	(HL),B
CHSSET:		LD	A,(ZTGT)
		LD	(FCURR),A
		RET
CHSNF:		CP	2
		JR	Z,CHSTB
		LD	HL,(ENTPTR)
		LD	DE,ESIZE
		ADD	HL,DE
		LD	(HL),0
		INC	HL
		LD	(HL),0
		LD	A,(ZTGT)
		LD	(FCURR),A
		RET
CHSTB:		LD	A,255
		CALL	EXTERR
		DEFM	"File too big"
		DEFB	0

;GETPTRVAL/SIZEVAL - HL=entrada -> BC=ptr, DE=size
PTRSIZE:	PUSH	HL
		LD	DE,EPTR
		ADD	HL,DE
		LD	C,(HL)
		INC	HL
		LD	B,(HL)
		INC	HL
		LD	E,(HL)
		INC	HL
		LD	D,(HL)
		LD	(ZCSZ),DE
		POP	HL
		RET

;OSOPEN - HL=nombre (CR). Carry=1 OPENIN, carry=0 escritura
;(A=0FFH OPENOUT [trunca], A=01H OPENUP [no trunca]).
;Devuelve A=canal (0 si OPENIN no encuentra el fichero).
OSOPEN:		PUSH	AF
		PUSH	HL
		CALL	ENSUREMNT
		POP	HL
		CALL	CVTNAME
		POP	AF
		JR	C,OPIN
		LD	(ZOPMODE),A
		CALL	ALLOCENT
		CALL	OPSETNAME
		CALL	FLUSHCUR
		CP	01H
		JR	NZ,OPOUT
		;OPENUP: cargar si existe
		LD	HL,ZCACHE
		LD	(ZIO_DST),HL
		LD	HL,ZCACHESZ
		LD	(ZIO_LEN),HL
		CALL	LOADF
		JR	C,OPUPNEW
		PUSH	HL			;len
		LD	HL,(ENTPTR)
		LD	(HL),3
		LD	HL,(ENTPTR)
		LD	DE,ESIZE
		ADD	HL,DE
		POP	BC
		LD	(HL),C
		INC	HL
		LD	(HL),B
		JR	OPCURR
OPUPNEW:	CP	2
		JR	Z,OPTOOBIG
		LD	HL,(ENTPTR)
		LD	(HL),3
		JR	OPCURR
OPOUT:		LD	HL,(ENTPTR)
		LD	(HL),2
		LD	DE,EDIRTY
		ADD	HL,DE
		LD	(HL),1
OPCURR:		LD	A,(CHN)
		LD	(FCURR),A
		LD	A,(CHN)
		RET
OPIN:		CALL	ALLOCENT
		CALL	OPSETNAME
		CALL	FLUSHCUR
		LD	HL,ZCACHE
		LD	(ZIO_DST),HL
		LD	HL,ZCACHESZ
		LD	(ZIO_LEN),HL
		CALL	LOADF
		JR	C,OPINFAIL
		PUSH	HL
		LD	HL,(ENTPTR)
		LD	(HL),1
		LD	DE,ESIZE
		ADD	HL,DE
		POP	BC
		LD	(HL),C
		INC	HL
		LD	(HL),B
		LD	A,(CHN)
		LD	(FCURR),A
		LD	A,(CHN)
		RET
OPINFAIL:	CP	2
		JR	Z,OPTOOBIG
		LD	HL,(ENTPTR)
		LD	(HL),0
		XOR	A			;canal 0 = error
		RET
OPTOOBIG:	LD	HL,(ENTPTR)
		LD	(HL),0
		LD	A,255
		CALL	EXTERR
		DEFM	"File too big"
		DEFB	0

;OPSETNAME - copia ZPFNAME a la entrada recien asignada,
;ptr=size=0, dirty=0. Preserva E (canal) via CHN.
OPSETNAME:	PUSH	BC
		PUSH	DE
		PUSH	HL
		LD	HL,(ENTPTR)
		LD	DE,ENAME
		ADD	HL,DE
		LD	(HL),0			;mode lo pone el llamante
		LD	DE,ZPFNAME
		LD	B,11
OPSNM:		LD	A,(DE)
		LD	(HL),A
		INC	HL
		INC	DE
		DJNZ	OPSNM
		LD	HL,(ENTPTR)
		LD	DE,EPTR
		ADD	HL,DE
		LD	B,5			;ptr(2)+size(2)+pad(1)
		XOR	A
OPSNZ:		LD	(HL),A
		INC	HL
		DJNZ	OPSNZ
		LD	HL,(ENTPTR)
		LD	DE,EDIRTY
		ADD	HL,DE
		LD	(HL),0
		POP	HL
		POP	DE
		POP	BC
		RET

;OSBGET - E=canal. A=byte (0 en EOF), carry=1 en EOF/ultimo.
OSBGET:		PUSH	BC
		LD	A,E
		LD	(ZTGT),A
		CALL	CHENT
		CALL	CHSWITCH
		LD	HL,(ENTPTR)
		CALL	PTRSIZE		;BC=ptr DE=size
		LD	A,C
		SUB	E
		LD	A,B
		SBC	A,D
		JR	NC,BGTEOF		;ptr>=size
		LD	HL,ZCACHE
		ADD	HL,BC
		LD	A,(HL)
		LD	(ZBYTE),A
		INC	BC
		LD	HL,(ENTPTR)
		LD	DE,EPTR
		ADD	HL,DE
		LD	(HL),C
		INC	HL
		LD	(HL),B
		LD	DE,(ZCSZ)
		LD	A,C
		SUB	E
		LD	A,B
		SBC	A,D
		LD	A,(ZBYTE)
		POP	BC
		RET			;carry si ptr==size (SBC)
BGTEOF:		POP	BC
		XOR	A
		SCF
		RET

;OSBPUT - E=canal, A=byte. Preserva BC,DE,HL.
OSBPUT:		PUSH	BC
		PUSH	DE
		PUSH	HL
		LD	(ZBYTE),A
		LD	A,E
		LD	(ZTGT),A
		CALL	CHENT
		CALL	CHSWITCH
		LD	HL,(ENTPTR)
		CALL	PTRSIZE		;BC=ptr DE=size
		LD	A,B
		CP	20H			;ptr>=8192?
		LD	A,C
		JR	NC,BPTOOBIG2
		;si ptr>size: rellenar de ceros
		LD	A,C
		SUB	E
		LD	A,B
		SBC	A,D
		JR	C,BPNOFILL
		JR	Z,BPNOFILL
		PUSH	BC
		PUSH	DE
BPFILL:		LD	HL,ZCACHE
BPADD:		ADD	HL,DE
		LD	(HL),0
		INC	DE
		LD	A,E
		SUB	C
		LD	A,D
		SBC	A,B
		JR	C,BPFILL
		POP	DE
		POP	BC
BPNOFILL:	LD	HL,ZCACHE
		ADD	HL,BC
		LD	A,(ZBYTE)
		LD	(HL),A
		INC	BC
		LD	HL,(ENTPTR)
		LD	DE,EPTR
		ADD	HL,DE
		LD	(HL),C
		INC	HL
		LD	(HL),B
		LD	DE,(ZCSZ)
		LD	A,C
		SUB	E
		LD	A,B
		SBC	A,D
		JR	C,BNOSIZE		;ptr<size: no crecer
		LD	HL,(ENTPTR)
		LD	DE,ESIZE
		ADD	HL,DE
		LD	(HL),C
		INC	HL
		LD	(HL),B
BNOSIZE:	LD	HL,(ENTPTR)
		LD	DE,EDIRTY
		ADD	HL,DE
		LD	(HL),1
		POP	HL
		POP	DE
		POP	BC
		RET
BPTOOBIG2:	LD	A,B
		CP	20H
		JR	C,BPNOFILL
		LD	A,255
		CALL	EXTERR
		DEFM	"File too big"
		DEFB	0

;OSSTAT - E=canal. Z=1 si EOF (ptr>=size), A=0 si Z.
OSSTAT:		PUSH	BC
		CALL	CHENT
		LD	HL,(ENTPTR)
		CALL	PTRSIZE
		LD	A,C
		SUB	E
		LD	A,B
		SBC	A,D
		POP	BC
		JR	NC,OSSTEOF
		XOR	A
		INC	A			;A=1,NZ
		RET
OSSTEOF:	XOR	A
		;flags de CYP: ptr>=size => Z tras INC desde FF:
		LD	A,0FFH
		INC	A			;A=0,Z
		RET

;GETEXT - E=canal. DEHL=tamano.
GETEXT:		CALL	CHENT
		LD	HL,(ENTPTR)
		LD	DE,ESIZE
		ADD	HL,DE
		LD	C,(HL)
		INC	HL
		LD	B,(HL)
		LD	L,C
		LD	H,B
		LD	DE,0
		RET

;GETPTR - E=canal. DEHL=puntero.
GETPTR:		CALL	CHENT
		LD	HL,(ENTPTR)
		LD	DE,EPTR
		ADD	HL,DE
		LD	C,(HL)
		INC	HL
		LD	B,(HL)
		LD	L,C
		LD	H,B
		LD	DE,0
		RET

;PUTPTR - A=canal, DEHL=nuevo puntero (se clamp a 0FFFFH)
PUTPTR:		LD	(ZTGT),A
		LD	A,D
		OR	E
		JR	Z,PPOK
		LD	HL,0FFFFH
		JR	PPSET
PPOK:		LD	A,H
		OR	L
		JR	Z,PPSET
		;HL ya es el valor bajo
PPSET:		PUSH	HL
		LD	A,(ZTGT)
		LD	E,A
		CALL	CHENT
		POP	BC
		LD	HL,(ENTPTR)
		LD	DE,EPTR
		ADD	HL,DE
		LD	(HL),C
		INC	HL
		LD	(HL),B
		RET

;OSSHUT - E=canal (0=todos). Cierra guardando si sucio.
OSSHUT:		PUSH	BC
		PUSH	DE
		PUSH	HL
		LD	A,E
		OR	A
		JR	Z,SHALL
		LD	(ZTGT),A
		CALL	CHENTQ
		JR	Z,SHX
		LD	HL,(ENTPTR)
		CALL	FLUSHENT
		LD	HL,(ENTPTR)
		LD	(HL),0
		LD	A,(ZTGT)
		LD	B,A
		LD	A,(FCURR)
		CP	B
		JR	NZ,SHX
		XOR	A
		LD	(FCURR),A
SHX:		POP	HL
		POP	DE
		POP	BC
		RET
SHALL:		LD	B,1
SHALP:		LD	A,B
		LD	(ZTGT),A
		LD	E,A
		CALL	CHENTQ
		JR	Z,SHNEXT
		LD	HL,(ENTPTR)
		CALL	FLUSHENT
		LD	HL,(ENTPTR)
		LD	(HL),0
SHNEXT:		INC	B
		LD	A,B
		CP	8
		JR	C,SHALP
		XOR	A
		LD	(FCURR),A
		JR	SHX

;----------------------------------------------------------------
;OSCLI - HL=comando (tras '*'), terminado en CR.
;Preserva IY. Los handlers saltan a OCEXIT (POP IY; RET).
;----------------------------------------------------------------
OSCLI:		PUSH	IY
		LD	(ZSRC),HL
		LD	HL,COMDS
		LD	(ZTAB),HL
OCLP:		LD	HL,(ZTAB)
		LD	A,(HL)
		CP	0FFH
		JP	Z,OCHUH
		LD	(ZTAB0),HL
		LD	DE,(ZSRC)
		LD	HL,(ZTAB0)
OCML:		LD	A,(HL)
		AND	7FH
		LD	B,A
		LD	A,(DE)
		CALL	CHARUP
		CP	B
		JR	NZ,OCNEXT
		INC	DE
		LD	A,(HL)
		INC	HL
		BIT	7,A
		JR	Z,OCML
		;palabra completa: ¿terminador valido en la entrada?
		LD	A,(DE)
		CP	'.'
		JR	Z,OCDOT
		CP	' '
		JR	Z,OCFOUND
		CP	CR
		JR	Z,OCFOUND
		CP	'"'
		JR	Z,OCFOUND
		JR	OCNEXT
OCDOT:		INC	DE
OCFOUND:	LD	(ZSRC),DE
		LD	HL,(ZTAB0)
OCSK:		LD	A,(HL)
		INC	HL
		BIT	7,A
		JR	Z,OCSK
		LD	E,(HL)
		INC	HL
		LD	D,(HL)
		LD	H,D
		LD	L,E
		JP	(HL)
OCNEXT:		LD	HL,(ZTAB0)
OCSK2:		LD	A,(HL)
		INC	HL
		BIT	7,A
		JR	Z,OCSK2
		INC	HL
		INC	HL
		LD	(ZTAB),HL
		JR	OCLP
OCEXIT:		POP	IY
		RET
OCHUH:		LD	A,254
		CALL	EXTERR
		DEFM	"Bad command"
		DEFB	0

CHARUP:		CP	'a'
		RET	C
		CP	'z'+1
		RET	NC
		AND	5FH
		RET

COMDS:		DEFM	"BY"
		DEFB	'E'+80H
		DEFW	OCBYE
		DEFM	"CP"
		DEFB	'M'+80H
		DEFW	OCBYE
		DEFM	"DI"
		DEFB	'R'+80H
		DEFW	OCDIR
		DEFM	"ERAS"
		DEFB	'E'+80H
		DEFW	OCERA
		DEFM	"ER"
		DEFB	'A'+80H
		DEFW	OCERA
		DEFM	"ES"
		DEFB	'C'+80H
		DEFW	OCESC
		DEFM	"LOA"
		DEFB	'D'+80H
		DEFW	OCLOAD
		DEFM	"OP"
		DEFB	'T'+80H
		DEFW	OCOPT
		DEFM	"RESE"
		DEFB	'T'+80H
		DEFW	OCRESET
		DEFM	"SAV"
		DEFB	'E'+80H
		DEFW	OCSAVE
		DEFM	"TYP"
		DEFB	'E'+80H
		DEFW	OCTYPE
		DEFB	0FFH

OCEXIT2:	JP	OCEXIT
OCRESET:	XOR	A
		LD	(OPTVAL),A
		JR	OCEXIT2
OCBYE:		LD	SP,ZTMPSTK
		LD	B,0
		RST	20H
		JR	OCBYE
OCDIR:		CALL	ENSUREMNT
		LD	B,ZSVCDIR
		RST	20H
		JR	OCEXIT2
OCERA:		LD	HL,(ZSRC)
		CALL	ENSUREMNT
		LD	HL,(ZSRC)
		CALL	CVTNAME
		XOR	A
		LD	(ZPFDIRF),A
		LD	B,ZSVDEL
		RST	20H
		LD	A,(ZPFDIRF)
		CP	2
		JP	Z,OCEXIT2
		LD	A,214
		CALL	EXTERR
		DEFM	"File not found"
		DEFB	0
OCESC:		LD	HL,(ZSRC)
		CALL	HEXPARSE
		LD	A,E
		LD	HL,FLAGS
		RES	6,(HL)
		OR	A
		JP	Z,OCEXIT2
		SET	6,(HL)
		JR	OCEXIT2
OCOPT:		LD	HL,(ZSRC)
		CALL	HEXPARSE
		LD	A,E
		AND	3
		LD	(OPTVAL),A
		JR	OCEXIT2

;OCLOAD - *LOAD nombre [dest [+fin]]
OCLOAD:		LD	HL,(ZSRC)
		CALL	ENSUREMNT
		LD	HL,(ZSRC)
		CALL	CVTNAME2
		CALL	HEXPARSE
		LD	A,(ZHEXOK)
		OR	A
		JR	Z,OCLOD2
		LD	A,E
		LD	(ZIO_DST),A
		LD	A,D
		LD	(ZIO_DST+1),A
		JR	OCLOD3
OCLOD2:		LD	HL,(PAGE)
		LD	(ZIO_DST),HL
OCLOD3:		CALL	SKIPSPHL
		LD	A,(HL)
		CP	'+'
		JR	NZ,OCLOD5
		INC	HL
		CALL	HEXPARSE
		;cap = DE(fin) - destino + 1
		LD	HL,(ZIO_DST)
		EX	DE,HL
		OR	A
		SBC	HL,DE
		JP	C,OCHUH
		INC	HL
		LD	(ZIO_LEN),HL
		JR	OCLOD6
OCLOD5:		LD	HL,ZHIMEM
		LD	DE,(ZIO_DST)
		OR	A
		SBC	HL,DE
		JP	C,OCHUH
		LD	(ZIO_LEN),HL
OCLOD6:		CALL	LOADF
		JP	NC,OCEXIT2
		CP	2
		JR	NZ,OCERRF
		XOR	A
		JP	ERROR		;"Out of room"
OCERRF:		LD	A,214
		CALL	EXTERR
		DEFM	"File not found"
		DEFB	0

;OCSAVE - *SAVE nombre [inicio [+fin]]
;Sin direcciones: PAGE..TOP. Con inicio sin fin: error.
OCSAVE:		LD	HL,(ZSRC)
		CALL	ENSUREMNT
		LD	HL,(ZSRC)
		CALL	CVTNAME2
		CALL	HEXPARSE
		LD	A,(ZHEXOK)
		OR	A
		JR	Z,OCSAV2
		LD	A,E
		LD	(ZIO_DST),A
		LD	A,D
		LD	(ZIO_DST+1),A
		CALL	SKIPSPHL
		LD	A,(HL)
		CP	'+'
		JP	NZ,OCHUH
		INC	HL
		CALL	HEXPARSE
		LD	HL,(ZIO_DST)
		EX	DE,HL
		OR	A
		SBC	HL,DE
		JP	C,OCHUH
		INC	HL
		LD	(ZIO_LEN),HL
		JR	OCSAV3
OCSAV2:		LD	HL,(PAGE)
		LD	(ZIO_DST),HL
		LD	HL,(TOP)
		LD	DE,(PAGE)
		OR	A
		SBC	HL,DE
		LD	(ZIO_LEN),HL
OCSAV3:		CALL	SAVEF
		JP	NC,OCEXIT2
		LD	A,198
		CALL	EXTERR
		DEFM	"Disk full"
		DEFB	0

;OCTYPE - *TYPE nombre (como mucho ZCACHESZ bytes)
OCTYPE:		LD	HL,(ZSRC)
		CALL	ENSUREMNT
		LD	HL,(ZSRC)
		CALL	CVTNAME
		LD	HL,ZCACHE
		LD	(ZIO_DST),HL
		LD	HL,ZCACHESZ
		LD	(ZIO_LEN),HL
		CALL	LOADF
		JP	C,OCERRF
		LD	B,H
		LD	C,L
		LD	DE,ZCACHE
OCTYPELP:	LD	A,B
		OR	C
		JP	Z,OCEXIT2
		LD	A,(DE)
		PUSH	BC
		PUSH	DE
		CALL	FASTOUT
		POP	DE
		POP	BC
		INC	DE
		DEC	BC
		JR	OCTYPELP

;----------------------------------------------------------------
;Hardware grafico/texto
;----------------------------------------------------------------
;GETXY - DE=x, HL=y (contrato hardware.asm de Langston)
GETXY:		CALL	EXPRI
		EXX
		PUSH	HL
		CALL	COMMA
		CALL	EXPRI
		EXX
		POP	DE
		RET

;CLRSCN - RET. Preserva BC.
CLRSCN:		PUSH	BC
		PUSH	HL
		LD	A,12
		CALL	OSWRCH
		LD	HL,0
		LD	(TEXTX),HL
		LD	(TEXTY),HL
		POP	HL
		POP	BC
		RET

;PUTCSR - DE=x, HL=y. RET. Preserva BC.
PUTCSR:		PUSH	BC
		LD	(TEXTX),DE
		LD	(TEXTY),HL
		LD	A,D
		OR	A
		JR	NZ,PCX
		LD	A,H
		OR	A
		JR	NZ,PCX
		LD	A,E
		LD	E,L
		LD	B,ZSVCPOS
		RST	20H
PCX:		POP	BC
		RET

;GETCSR - DE=x (POS), HL=y (VPOS) desde cursor firmware
GETCSR:		LD	A,(ZSCRX)
		LD	E,A
		LD	D,0
		LD	A,(ZSCRY)
		LD	L,A
		LD	H,0
		RET

;MODE - sentencia. Mapea 0..3 a firmware 0,1,2,2
ZMODMAP:	DEFB	0,1,2,2
MODE:		CALL	EXPRI
		EXX
		LD	A,L
		CP	4
		JR	C,MDOK
		LD	A,2
MDOK:		LD	(CMODE),A
		LD	E,A
		LD	D,0
		LD	HL,ZMODMAP
		ADD	HL,DE
		LD	A,(HL)
		LD	B,ZSVCMODE
		RST	20H
		JP	XEQ

;COLOUR - sentencia n: 0-7 fg, 128-135 bg (flash ignorado)
ZCOLMAP:	DEFB	1,6,2,11,4,13,7,15
MAPCOL:		;E=indice BBC -> A=codigo TMS
		PUSH	HL
		LD	L,E
		LD	H,0
		LD	DE,ZCOLMAP
		ADD	HL,DE
		LD	A,(HL)
		POP	HL
		RET
SENDCOL:		PUSH	AF
		PUSH	BC
		PUSH	DE
		PUSH	HL
		LD	A,(ZSETCOL)
		PUSH	AF
		LD	A,(ZBDROP)
		LD	E,A
		POP	AF
		LD	B,ZSVCCOL
		RST	20H
		POP	HL
		POP	DE
		POP	BC
		POP	AF
		RET
UPDCOL:		;(ZFG)/(ZBG) BBC -> ZSETCOL TMS y enviar
		PUSH	BC
		PUSH	DE
		PUSH	HL
		LD	E,A
		CALL	MAPCOL
		LD	B,A
		LD	A,(ZBG)
		LD	E,A
		CALL	MAPCOL
		LD	C,A
		LD	A,B
		ADD	A,A
		ADD	A,A
		ADD	A,A
		ADD	A,A
		OR	C
		LD	(ZSETCOL),A
		CALL	SENDCOL
		POP	HL
		POP	DE
		POP	BC
		RET
COLOUR:		CALL	EXPRI
		EXX
		LD	A,L
		BIT	7,A
		JR	Z,COLFG
		AND	7
		LD	(ZBG),A
		JR	COLGO
COLFG:		AND	7
		LD	(ZFG),A
COLGO:		LD	A,(ZFG)
		CALL	UPDCOL
		JP	XEQ

;GCOL - sentencia. fg/bg de celda en CGCOL; bit7 backdrop.
GCOL:		CALL	EXPRI
		EXX
		LD	A,L
		AND	0FH
		LD	E,A
		CALL	MAPCOL
		LD	D,A			;D=nuevo color TMS
		BIT	7,L
		JR	NZ,GCOLBD
		BIT	6,L
		JR	NZ,GCOLBG
		LD	A,(CGCOL)
		AND	0FH
		ADD	A,A
		ADD	A,A
		ADD	A,A
		ADD	A,A
		OR	D
		LD	(CGCOL),A
		JP	XEQ
GCOLBG:		LD	B,D			;color TMS ya mapeado
		LD	A,(CGCOL)
		AND	0F0H
		OR	B
		LD	(CGCOL),A
		JP	XEQ
GCOLBD:		LD	A,D
		LD	(ZBDROP),A
		CALL	SENDCOL
		JP	XEQ

;PLOT x,y (gotcha: sin argumento k, como el hardware.asm
;generico de Langston) - solo MODE 2, color de CGCOL fg.
PLOT:		CALL	GETXY
		LD	A,D
		OR	A
		JP	NZ,XEQ
		LD	A,H
		OR	A
		JP	NZ,XEQ
		LD	A,L
		CP	192
		JP	NC,XEQ
		LD	A,E
		LD	E,L
		PUSH	HL
		LD	HL,CGCOL
		LD	L,(HL)
		SRL	L
		SRL	L
		SRL	L
		SRL	L
		LD	C,L
		POP	HL
		LD	B,ZSVPLOT
		RST	20H
		JP	XEQ

;DRAW x1,y1,x2,y2 - linea via VDLINE (recorta a 255x191)
DRAW:		CALL	GETXY
		LD	(ZX1),DE
		LD	(ZY1),HL
		CALL	GETXY
		LD	(ZX2),DE
		LD	(ZY2),HL
		LD	A,D
		OR	A
		JP	NZ,XEQ
		LD	A,H
		OR	A
		JP	NZ,XEQ
		LD	A,L
		CP	192
		JP	NC,XEQ
		LD	HL,(ZX1)
		LD	A,H
		OR	A
		JP	NZ,XEQ
		LD	HL,(ZY1)
		LD	A,H
		OR	A
		JP	NZ,XEQ
		LD	A,L
		CP	192
		JP	NC,XEQ
		LD	A,(CGCOL)
		SRL	A
		SRL	A
		SRL	A
		SRL	A
		LD	C,A
		LD	A,(ZY1)
		LD	E,A
		LD	A,(ZX2)
		LD	D,A
		LD	A,(ZY2)
		LD	H,A
		LD	A,(ZX1)
		LD	B,ZSVLINE
		RST	20H
		JP	XEQ

;MOVE x,y - guarda origen (fase 1: PLOT/DRAW no lo aplican)
MOVE:		CALL	GETXY
		LD	(ZX1),DE
		LD	(ZY1),HL
		JP	XEQ

;CLG - en MODE 2 reinicializa el bitmap; si no, CLS
CLG:		LD	A,(CMODE)
		CP	2
		JR	Z,CLG2
		LD	A,12
		CALL	OSWRCH
		JP	XEQ
CLG2:		LD	A,2
		LD	B,ZSVCMODE
		RST	20H
		JP	XEQ

;GETIME/PUTIME - centisegundos en DEHL
GETIME:		LD	HL,(ZPIT)
		ADD	HL,HL			;ticks*2 (cs)
		LD	E,L
		LD	D,H
		LD	A,0
		JR	NC,GT1
		INC	D
GT1:		LD	A,(ZTIMEOFF)
		ADD	A,L
		LD	L,A
		LD	A,(ZTIMEOFF+1)
		ADC	A,H
		LD	H,A
		LD	A,(ZTIMEOFF+2)
		ADC	A,E
		LD	E,A
		LD	A,(ZTIMEOFF+3)
		ADC	A,D
		LD	D,A
		RET

PUTIME:		LD	(ZTMV),HL
		LD	(ZTMV+2),DE
		LD	HL,(ZPIT)
		ADD	HL,HL
		LD	C,L
		LD	B,H
		LD	A,1
		JR	C,PT1
		XOR	A
PT1:		LD	(ZTKHI),A
		LD	HL,(ZTMV)
		LD	A,L
		SUB	C
		LD	L,A
		LD	A,H
		SBC	A,B
		LD	H,A
		LD	A,(ZTKHI)
		LD	C,A
		LD	A,(ZTMV+2)
		SBC	A,C
		LD	E,A
		LD	A,(ZTMV+3)
		SBC	A,0
		LD	D,A
		LD	(ZTIMEOFF),HL
		LD	(ZTIMEOFF+2),DE
		RET

;Stubs fase 1 (paridad con hardware.asm generico)
POINT:		JR	STUBERR
SOUND:		JR	STUBERR
ENVEL:		JR	STUBERR
ADVAL:		JR	STUBERR
GETIMS:		JR	STUBERR
PUTIMS:		JR	STUBERR
STUBERR:	XOR	A
		CALL	EXTERR
		DEFM	"Not implemented"
		DEFB	0
