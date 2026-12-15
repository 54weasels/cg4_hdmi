#!/bin/sh
# tecrun.sh - the TEC suites on a real GX, raw, for fitting the TEC's arithmetic.
# On the SPARCstation, in /var/tmp/cg6, after building cg6vec:
#   nohup sh tecrun.sh > tecrun.log &
# Then fetch tec_gx.tar.Z (sunterm.py fetch) and unpack it into ../../sim/cg6/golden/tec/.
# About 5 minutes; only one program may use the FBC meanwhile.
./cg6vec info > gx_info_tec.txt 2>&1
./cg6vec raw tdata 1 0-1499 > gx_raw_tdata.txt 2>&1
./cg6vec raw tmul 1 0-1999 > gx_raw_tmul.txt 2>&1
./cg6vec raw tdot 1 0-1499 > gx_raw_tdot.txt 2>&1
./cg6vec raw tmv 1 0-1499 > gx_raw_tmv.txt 2>&1
./cg6vec raw tclip 1 0-799 > gx_raw_tclip.txt 2>&1
./cg6vec -n raw tauto 1 0-799 > gx_raw_tauto.txt 2>&1
tar cf tec_gx.tar gx_info_tec.txt gx_raw_t*.txt
rm -f tec_gx.tar.Z
compress tec_gx.tar
ls -l tec_gx.tar.Z
echo ZZ''END
