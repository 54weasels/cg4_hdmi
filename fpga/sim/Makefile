RTL_BUS  = ../rtl/p4_decode.v ../rtl/p4_bus.v ../rtl/bt458.v
RTL_CORE = $(RTL_BUS) ../rtl/sdram.v ../rtl/video.v ../rtl/cg4_core.v

# make DUMP=1 ...  writes tb_p4.vcd / tb_core.vcd (tb_core's is about 100 MB)
IV = iverilog -g2012 $(if $(DUMP),-DDUMP)

all: tb_p4 tb_core tb_tmds

tb_p4: tb_p4.v p4_sig.vh p4_host.vh $(RTL_BUS)
	$(IV) -o $@.vvp tb_p4.v $(RTL_BUS)
	vvp -n $@.vvp

tb_core: tb_core.v p4_sig.vh p4_host.vh sdram_model.v $(RTL_CORE)
	$(IV) -DSIM -o $@.vvp tb_core.v sdram_model.v $(RTL_CORE)
	vvp -n $@.vvp

tb_tmds: tb_tmds.v ../rtl/hdmi_tx.v
	$(IV) -s tb_tmds -o $@.vvp tb_tmds.v ../rtl/hdmi_tx.v
	vvp -n $@.vvp

clean:
	rm -f *.vvp *.vcd
.PHONY: all tb_p4 tb_core tb_tmds clean
