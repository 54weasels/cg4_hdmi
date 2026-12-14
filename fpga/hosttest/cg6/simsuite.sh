#!/bin/sh
# simsuite.sh SUITE N [K]: run tests 0..N-1 of SUITE in the vector sim in K parallel slices (default 8),
# merge them into fpga/sim/vec/ck_SUITE.txt (checksums) and ck_SUITE.raw, and compare with the GX.
cd "$(dirname "$0")/../../sim" && make -s tb_cg6vec.vvp vec/cg6vec >/dev/null || exit 1
S=$1; N=$2; K=${3:-8}; C=../hosttest/cg6/cg6cmp.py; V=vec
step=$(( (N + K - 1) / K )); i=0
while [ $i -lt $K ]; do
  st=$(( i * step )); n=$step; [ $(( st + n )) -gt $N ] && n=$(( N - st ))
  [ $n -gt 0 ] && ( vec/cg6vec gen $S 1 $n $st > $V/ck_${S}_$i.vec
    vvp -n tb_cg6vec.vvp +vec=$V/ck_${S}_$i.vec +out=$V/ck_${S}_$i.raw > /dev/null 2>&1
    python3 $C digest $V/ck_${S}_$i.raw > $V/ck_${S}_$i.txt ) &
  i=$(( i + 1 ))
done
wait
python3 - $V $S $K <<'PY'
import sys, os
v, s, k = sys.argv[1], sys.argv[2], int(sys.argv[3])
txt, raw = [], []
for i in range(k):
    p = f'{v}/ck_{s}_{i}'
    if not os.path.exists(p + '.txt'): continue
    for l in open(p + '.txt'):
        if l.startswith('#') and txt: continue
        txt.append(l)
    raw += open(p + '.raw').readlines()
    for e in ('.vec', '.raw', '.txt'): os.remove(p + e)
open(f'{v}/ck_{s}.txt', 'w').writelines(txt)
open(f'{v}/ck_{s}.raw', 'w').writelines(raw)
PY
python3 $C cmp cg6/golden/gx_v1_s1.txt $V/ck_$S.txt | grep -v "^only in"
