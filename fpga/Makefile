# CG4-HDMI gateware build (OSS CAD Suite: yosys + nextpnr-himbaechel + apicula)
OSS     ?= $(HOME)/Documents/oss-cad-suite/bin
DEVICE  = GW2AR-LV18QN88C8/I7
FAMILY  = GW2A-18C
RTL     = rtl/top.v rtl/cg4_core.v rtl/p4_decode.v rtl/p4_bus.v rtl/bt458.v \
          rtl/sdram.v rtl/video.v rtl/hdmi_tx.v rtl/ws2812.v
B       = build

all: $(B)/cg4_hdmi.fs

# build_id.vh: the stamp the Sun reads from the ID debug register (cg4_core), MMDDhhmm
$(B)/top.json: $(RTL)
	@mkdir -p $(B)
	echo "localparam [31:0] BUILD_ID = 32'h$$(date +%m%d%H%M);" > $(B)/build_id.vh
	$(OSS)/yosys -q -l $(B)/yosys.log -p "read_verilog -I$(B) $(RTL); synth_gowin -family gw2a -top top -json $@"

$(B)/pnr.json: $(B)/top.json cg4_hdmi.cst cg4_hdmi.sdc
	$(OSS)/nextpnr-himbaechel --json $< --write $@ --device $(DEVICE) \
	    --vopt family=$(FAMILY) --vopt cst=cg4_hdmi.cst --sdc cg4_hdmi.sdc -l $(B)/nextpnr.log

$(B)/cg4_hdmi.fs: $(B)/pnr.json
	$(OSS)/gowin_pack -d $(FAMILY) -o $@ $<

sim:
	$(MAKE) -C sim

# SRAM (volatile) / flash programming
load: $(B)/cg4_hdmi.fs
	$(OSS)/openFPGALoader -b tangnano20k $<
flash: $(B)/cg4_hdmi.fs
	$(OSS)/openFPGALoader -b tangnano20k --write-flash --verify $<

clean:
	rm -rf $(B)
.PHONY: all sim load flash clean
