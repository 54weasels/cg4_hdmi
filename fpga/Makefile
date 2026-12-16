# CG4-HDMI gateware build (OSS CAD Suite: yosys + nextpnr-himbaechel + apicula)
#
#   make                  CG4 bitstream  -> build/cg4/cg4_hdmi.fs
#   make CARD=cg6         CG6 bitstream  -> build/cg6/cg6_hdmi.fs
#   make flash CARD=...   write that card's bitstream to the module's flash (default cg4)
#   make CARD=cg6 SEED=n  place with seed n first (remove build/cg6/pnr.json to place again).
#                         The CG6 fills 93% of the logic positions (LUTs and ALUs), and about
#                         half of all seeds fail placement or miss 81 MHz. If SEED does,
#                         place_seeds.sh tries every seed in SEEDS at once and keeps the fastest
#                         that passes; it says which, for SEED next time. The CG4 keeps nextpnr's
#                         default seed and a single run
#
# Both cards run on the same board, pins and clocks (rtl/common/top.v); only the core differs.
OSS     ?= $(HOME)/Documents/oss-cad-suite/bin
DEVICE  = GW2AR-LV18QN88C8/I7
FAMILY  = GW2A-18C
CARD    ?= cg4

COMMON  = rtl/common/top.v rtl/common/p4_bus.v rtl/common/p4_lanes.v rtl/common/bt458.v \
          rtl/common/sdram.v rtl/common/video.v rtl/common/hdmi_tx.v rtl/common/ws2812.v
CG4_RTL = rtl/cg4/cg4_core.v rtl/cg4/cg4_bus.v rtl/cg4/cg4_decode.v
CG6_RTL = $(wildcard rtl/cg6/*.v)

ifeq ($(CARD),cg4)
  CARD_RTL  = $(CG4_RTL)
  CARD_DEFS =
  SYNTH     = synth_gowin -family gw2a -top top
else ifeq ($(CARD),cg6)
  CARD_RTL  = $(CG6_RTL)
  CARD_DEFS = -DCARD_CG6
  SEED     ?= 5
  SEEDS    ?= 1 2 3 4 5 6 7 8
  PLACE_LIMIT ?= 1800
  # abc9 maps for the least depth, then saves area only where a path is shallower than the
  # deepest one: so the design's deepest path, wherever it is, sets the area of all the rest
  # (a shallower TEC once cost 800 positions elsewhere). A fixed target (ps, abc9's own LUT
  # and carry delays, no routing) keeps the area from depending on it; the rest of
  # synth_gowin is as it runs it (map_luts with -D added)
  ABC9_D   ?= 13300
  SYNTH     = synth_gowin -family gw2a -top top -run :map_luts; sort; \
              read_verilog -icells -lib -specify -DTIMING=1 +/abc9_model.v; \
              abc9 -maxlut 8 -W 500 -D $(ABC9_D); clean; \
              synth_gowin -family gw2a -top top -run map_cells:
  ifeq ($(strip $(CG6_RTL)),)
    $(error CARD=cg6: the CG6 core is not written yet (rtl/cg6/ is empty, see rtl/cg6/README.md))
  endif
else
  $(error CARD must be cg4 or cg6, not '$(CARD)')
endif

RTL     = $(COMMON) $(CARD_RTL)
B       = build/$(CARD)
FS      = $(B)/$(CARD)_hdmi.fs

all: $(FS)

# build_id.vh: the stamp the Sun reads from the card's debug registers, MMDDhhmm
$(B)/top.json: $(RTL) Makefile
	@mkdir -p $(B)
	echo "localparam [31:0] BUILD_ID = 32'h$$(date +%m%d%H%M);" > $(B)/build_id.vh
	$(OSS)/yosys -q -l $(B)/yosys.log -p "read_verilog $(CARD_DEFS) -I$(B) $(RTL); $(SYNTH) -json $@"

# the CG6: SEED (5: the best for the TEC rewrite's netlist, 2026-12-15), else the fastest of
# SEEDS; a run is stopped after PLACE_LIMIT seconds
$(B)/pnr.json: $(B)/top.json cg4_hdmi.cst cg4_hdmi.sdc $(if $(filter cg6,$(CARD)),place_seeds.sh)
ifeq ($(CARD),cg6)
	./place_seeds.sh $< $@ $(B)/nextpnr.log "$(SEED)" "$(SEEDS)" $(PLACE_LIMIT) \
	    $(OSS)/nextpnr-himbaechel --device $(DEVICE) \
	    --vopt family=$(FAMILY) --vopt cst=cg4_hdmi.cst --sdc cg4_hdmi.sdc
else
	$(OSS)/nextpnr-himbaechel --json $< --write $@ --device $(DEVICE) \
	    --vopt family=$(FAMILY) --vopt cst=cg4_hdmi.cst --sdc cg4_hdmi.sdc $(if $(SEED),--seed $(SEED)) \
	    -l $(B)/nextpnr.log
endif

$(FS): $(B)/pnr.json
	$(OSS)/gowin_pack -d $(FAMILY) -o $@ $<

sim:
	$(MAKE) -C sim

# SRAM (volatile) / flash programming of the selected card
load: $(FS)
	$(OSS)/openFPGALoader -b tangnano20k $<
flash: $(FS)
	$(OSS)/openFPGALoader -b tangnano20k --write-flash --verify $<

clean:
	rm -rf $(B)
.PHONY: all sim load flash clean
