# CG4-HDMI gateware build (OSS CAD Suite: yosys + nextpnr-himbaechel + apicula)
#
#   make                  CG4 bitstream  -> build/cg4/cg4_hdmi.fs
#   make CARD=cg6         CG6 bitstream  -> build/cg6/cg6_hdmi.fs
#   make flash CARD=...   write that card's bitstream to the module's flash (default cg4)
#   make CARD=cg6 SEED=n  place with another seed (remove build/cg6/pnr.json first): the CG6
#                         fills 70% of the logic, and a seed can fail placement or miss 81 MHz
#                         by a hair; another one usually won't. The CG4 keeps nextpnr's default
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
else ifeq ($(CARD),cg6)
  CARD_RTL  = $(CG6_RTL)
  CARD_DEFS = -DCARD_CG6
  SEED     ?= 1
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
	$(OSS)/yosys -q -l $(B)/yosys.log -p "read_verilog $(CARD_DEFS) -I$(B) $(RTL); synth_gowin -family gw2a -top top -json $@"

$(B)/pnr.json: $(B)/top.json cg4_hdmi.cst cg4_hdmi.sdc
	$(OSS)/nextpnr-himbaechel --json $< --write $@ --device $(DEVICE) \
	    --vopt family=$(FAMILY) --vopt cst=cg4_hdmi.cst --sdc cg4_hdmi.sdc $(if $(SEED),--seed $(SEED)) \
	    -l $(B)/nextpnr.log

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
