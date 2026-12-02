# pixel/TMDS clocks constrained with margin above the fastest mode (75.6 / 378 MHz)
create_clock -name clk  -period 12.346 [get_nets {clk}]
create_clock -name pclk -period 9.259  [get_nets {core.pclk}]
create_clock -name fclk -period 1.852  [get_nets {fclk}]
