# Testbenches (Icarus Verilog). common/ holds the host and SDRAM models shared by every card,
# cg4/ the CG4's benches, cg6/ the CG6's.
R        = ../rtl
COMMON   = $(R)/common
RTL_CG4_BUS  = $(R)/cg4/cg4_decode.v $(R)/cg4/cg4_bus.v $(COMMON)/p4_lanes.v $(COMMON)/p4_bus.v \
               $(COMMON)/bt458.v
RTL_CG4_CORE = $(RTL_CG4_BUS) $(COMMON)/sdram.v $(COMMON)/video.v $(R)/cg4/cg4_core.v
HOST     = common/p4_sig.vh common/p4_host.vh

# make DUMP=1 ...  writes tb_p4.vcd / tb_core.vcd (tb_core's is about 100 MB)
IV = iverilog -g2012 -Icommon $(if $(DUMP),-DDUMP)

RTL_CG6  = $(R)/cg6/cg6_core.v $(R)/cg6/cg6_decode.v $(R)/cg6/cg6_thc.v $(R)/cg6/cg6_fbc.v \
           $(R)/cg6/cg6_tec.v $(R)/cg6/cg6_engine.v $(R)/cg6/cg6_cursor.v $(COMMON)/p4_lanes.v \
           $(COMMON)/p4_bus.v $(COMMON)/bt458.v $(COMMON)/sdram.v $(COMMON)/video.v

all: tb_tmds tb_p4 tb_core tb_cg6

tb_p4: cg4/tb_p4.v $(HOST) $(RTL_CG4_BUS)
	$(IV) -o $@.vvp cg4/tb_p4.v $(RTL_CG4_BUS)
	vvp -n $@.vvp

tb_core: cg4/tb_core.v $(HOST) common/sdram_model.v $(RTL_CG4_CORE)
	$(IV) -DSIM -o $@.vvp cg4/tb_core.v common/sdram_model.v $(RTL_CG4_CORE)
	vvp -n $@.vvp

tb_cg6: cg6/tb_cg6.v $(HOST) common/sdram_model.v $(RTL_CG6)
	$(IV) -DSIM -o $@.vvp cg6/tb_cg6.v common/sdram_model.v $(RTL_CG6)
	vvp -n $@.vvp

# The cg6vec tests (../hosttest/cg6) in simulation:
#   make vec SUITE=line [SEED=1] [N=20] [FIRST=0]   -> vec/sim_line.txt, checksums as on the Sun
#   make vec ... REF=cg6/golden/gx_seed1.txt         and compare them with a real GX's
SUITE ?= line
SEED  ?= 1
N     ?= 20
FIRST ?= 0
CG6VEC = ../hosttest/cg6
vec/cg6vec: $(CG6VEC)/cg6vec.c
	@mkdir -p vec
	cc -std=gnu89 -w -o $@ $<

tb_cg6vec.vvp: cg6/tb_cg6vec.v $(HOST) common/sdram_model.v $(RTL_CG6)
	$(IV) -DSIM -o $@ cg6/tb_cg6vec.v common/sdram_model.v $(RTL_CG6)

vec: vec/cg6vec tb_cg6vec.vvp
	vec/cg6vec gen $(SUITE) $(SEED) $(N) $(FIRST) > vec/vec_$(SUITE).txt
	vvp -n tb_cg6vec.vvp +vec=vec/vec_$(SUITE).txt +out=vec/raw_$(SUITE).txt
	python3 $(CG6VEC)/cg6cmp.py digest vec/raw_$(SUITE).txt > vec/sim_$(SUITE).txt
	$(if $(REF),python3 $(CG6VEC)/cg6cmp.py cmp $(REF) vec/sim_$(SUITE).txt)

tb_tmds: common/tb_tmds.v $(COMMON)/hdmi_tx.v
	$(IV) -s tb_tmds -o $@.vvp common/tb_tmds.v $(COMMON)/hdmi_tx.v
	vvp -n $@.vvp

clean:
	rm -rf *.vvp *.vcd vec
.PHONY: all tb_p4 tb_core tb_tmds tb_cg6 vec clean
