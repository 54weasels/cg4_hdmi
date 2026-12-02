# cg4_hdmi

100% AI-built implementation of the SUN3 CG4 in FPGA. It's basically a P4 adapter carrier board for a Sipeed Tang Nano FPGA, with a couple of discrete components to multiplex its bus since there aren't enough pins available. The FPGA simulates the BT RAMDAC, the control PAL logic and the video memory - aside from providing the HDMI output.

This is based on the [original replica](https://github.com/54weasels/cg4) which was 100% hand-traced, built and developed. Sadly the "real" replica is not economically feasible given the number of obsolete parts it contains. If AI isn't your thing that's fine, the original is still available.

You can check out what went into building this by following the [conversation](docs/build-history.md). Updated auto-routing got much better and took care of the board in minutes.

Have fun!
