#!/bin/sh
# iocheck.sh NAME: run the probes in io/NAME.txt (cg6vec io ops, one probe a line) in the vector sim
# and compare with the GX's output, fpga/sim/cg6/golden/io/gx_NAME.txt. Sim output: fpga/sim/vec/io_NAME.raw
H=$(cd "$(dirname "$0")" && pwd)
cd "$H/../../sim" && make -s tb_cg6vec.vvp >/dev/null || exit 1
python3 $H/iocmp.py vec $H/io/$1.txt vec/io_$1.vec
vvp -n tb_cg6vec.vvp +vec=vec/io_$1.vec +out=vec/io_$1.raw > /dev/null
L=; [ -f $H/io/$1.labels ] && L=$H/io/$1.labels
python3 $H/iocmp.py cmp $H/io/$1.txt cg6/golden/io/gx_$1.txt vec/io_$1.raw $L
