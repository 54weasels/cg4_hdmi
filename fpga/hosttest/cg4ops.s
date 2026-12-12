| cg4ops.s - 68020 access patterns for cg4seq.c (SunOS 4 as, MIT syntax).
| cg4seq.c runs each routine on RAM and on the frame buffer and compares the results.
| C convention: arguments at sp@(4).., d0/d1/a0/a1 scratch, result in d0.

	.text

| bit fields: bf_xxx(p, off, width, val)
	.globl	_bf_chg
_bf_chg:
	movl	sp@(4),a0
	movl	sp@(8),d0
	movl	sp@(12),d1
	bfchg	a0@{d0:d1}
	rts
	.globl	_bf_set
_bf_set:
	movl	sp@(4),a0
	movl	sp@(8),d0
	movl	sp@(12),d1
	bfset	a0@{d0:d1}
	rts
	.globl	_bf_clr
_bf_clr:
	movl	sp@(4),a0
	movl	sp@(8),d0
	movl	sp@(12),d1
	bfclr	a0@{d0:d1}
	rts
	.globl	_bf_ins
_bf_ins:
	movl	d2,sp@-
	movl	sp@(8),a0
	movl	sp@(12),d0
	movl	sp@(16),d1
	movl	sp@(20),d2
	bfins	d2,a0@{d0:d1}
	movl	sp@+,d2
	rts
	.globl	_bf_ext
_bf_ext:
	movl	sp@(4),a0
	movl	sp@(8),d0
	movl	sp@(12),d1
	bfextu	a0@{d0:d1},d0
	rts

| one read-modify-write instruction: xx_s(p, val)
	.globl	_eor_l
_eor_l:
	movl	sp@(4),a0
	movl	sp@(8),d0
	eorl	d0,a0@
	rts
	.globl	_or_l
_or_l:
	movl	sp@(4),a0
	movl	sp@(8),d0
	orl	d0,a0@
	rts
	.globl	_and_l
_and_l:
	movl	sp@(4),a0
	movl	sp@(8),d0
	andl	d0,a0@
	rts
	.globl	_add_l
_add_l:
	movl	sp@(4),a0
	movl	sp@(8),d0
	addl	d0,a0@
	rts
	.globl	_not_l
_not_l:
	movl	sp@(4),a0
	notl	a0@
	rts
	.globl	_eor_w
_eor_w:
	movl	sp@(4),a0
	movl	sp@(8),d0
	eorw	d0,a0@
	rts
	.globl	_or_w
_or_w:
	movl	sp@(4),a0
	movl	sp@(8),d0
	orw	d0,a0@
	rts
	.globl	_not_w
_not_w:
	movl	sp@(4),a0
	notw	a0@
	rts
	.globl	_eor_b
_eor_b:
	movl	sp@(4),a0
	movl	sp@(8),d0
	eorb	d0,a0@
	rts
	.globl	_not_b
_not_b:
	movl	sp@(4),a0
	notb	a0@
	rts

| back-to-back writes: wr_s(p, n, val, step), clr_l(p, n)
	.globl	_wr_l
_wr_l:
	movl	d2,sp@-
	movl	sp@(8),a0
	movl	sp@(12),d1
	movl	sp@(16),d0
	movl	sp@(20),d2
	bras	Lwl2
Lwl1:	movl	d0,a0@+
	addl	d2,d0
Lwl2:	dbra	d1,Lwl1
	movl	sp@+,d2
	rts
	.globl	_wr_w
_wr_w:
	movl	d2,sp@-
	movl	sp@(8),a0
	movl	sp@(12),d1
	movl	sp@(16),d0
	movl	sp@(20),d2
	bras	Lww2
Lww1:	movw	d0,a0@+
	addl	d2,d0
Lww2:	dbra	d1,Lww1
	movl	sp@+,d2
	rts
	.globl	_wr_b
_wr_b:
	movl	d2,sp@-
	movl	sp@(8),a0
	movl	sp@(12),d1
	movl	sp@(16),d0
	movl	sp@(20),d2
	bras	Lwb2
Lwb1:	movb	d0,a0@+
	addl	d2,d0
Lwb2:	dbra	d1,Lwb1
	movl	sp@+,d2
	rts
	.globl	_clr_l
_clr_l:
	movl	sp@(4),a0
	movl	sp@(8),d1
	bras	Lcz2
Lcz1:	clrl	a0@+
Lcz2:	dbra	d1,Lcz1
	rts

| back-to-back read-modify-write: xs_loop(p, n, val)
	.globl	_xl_loop
_xl_loop:
	movl	sp@(4),a0
	movl	sp@(8),d1
	movl	sp@(12),d0
	bras	Lxl2
Lxl1:	eorl	d0,a0@+
Lxl2:	dbra	d1,Lxl1
	rts
	.globl	_xw_loop
_xw_loop:
	movl	sp@(4),a0
	movl	sp@(8),d1
	movl	sp@(12),d0
	bras	Lxw2
Lxw1:	eorw	d0,a0@+
Lxw2:	dbra	d1,Lxw1
	rts
	.globl	_xb_loop
_xb_loop:
	movl	sp@(4),a0
	movl	sp@(8),d1
	movl	sp@(12),d0
	bras	Lxb2
Lxb1:	eorb	d0,a0@+
Lxb2:	dbra	d1,Lxb1
	rts

| copies, frame buffer to frame buffer (scrolling): cp_s(src, dst, n), mm_cp(src, dst)
	.globl	_cp_l
_cp_l:
	movl	sp@(4),a0
	movl	sp@(8),a1
	movl	sp@(12),d1
	bras	Lcl2
Lcl1:	movl	a0@+,a1@+
Lcl2:	dbra	d1,Lcl1
	rts
	.globl	_cp_w
_cp_w:
	movl	sp@(4),a0
	movl	sp@(8),a1
	movl	sp@(12),d1
	bras	Lcw2
Lcw1:	movw	a0@+,a1@+
Lcw2:	dbra	d1,Lcw1
	rts
	.globl	_cp_b
_cp_b:
	movl	sp@(4),a0
	movl	sp@(8),a1
	movl	sp@(12),d1
	bras	Lcb2
Lcb1:	movb	a0@+,a1@+
Lcb2:	dbra	d1,Lcb1
	rts
	.globl	_mm_cp
_mm_cp:
	movl	sp@(4),a0
	movl	sp@(8),a1
	moveml	d2-d7,sp@-
	moveml	a0@,d0-d7
	moveml	d0-d7,a1@
	moveml	sp@+,d2-d7
	rts

| cursor / glyph rows: cu_chg(p, off, width, rows, stride), cu_ins(.., val)
	.globl	_cu_chg
_cu_chg:
	moveml	d2-d3,sp@-
	movl	sp@(12),a0
	movl	sp@(16),d0
	movl	sp@(20),d1
	movl	sp@(24),d2
	movl	sp@(28),d3
	bras	Lcc2
Lcc1:	bfchg	a0@{d0:d1}
	addl	d3,a0
Lcc2:	dbra	d2,Lcc1
	moveml	sp@+,d2-d3
	rts
	.globl	_cu_ins
_cu_ins:
	moveml	d2-d4,sp@-
	movl	sp@(16),a0
	movl	sp@(20),d0
	movl	sp@(24),d1
	movl	sp@(28),d2
	movl	sp@(32),d3
	movl	sp@(36),d4
	bras	Lci2
Lci1:	bfins	d4,a0@{d0:d1}
	addl	d3,a0
	notl	d4
Lci2:	dbra	d2,Lci1
	moveml	sp@+,d2-d4
	rts

| back-to-back reads: rd_sum(p, n) returns a rotating checksum
	.globl	_rd_sum
_rd_sum:
	movl	d2,sp@-
	movl	sp@(8),a0
	movl	sp@(12),d1
	clrl	d0
	bras	Lrs2
Lrs1:	movl	a0@+,d2
	roll	#1,d0
	eorl	d2,d0
Lrs2:	dbra	d1,Lrs1
	movl	sp@+,d2
	rts
