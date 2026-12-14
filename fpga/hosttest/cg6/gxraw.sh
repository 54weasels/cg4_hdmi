#!/bin/sh
# gxraw.sh SUITE OUT IDX...: run `cg6vec -s raw SUITE 1 IDX...` on the SPARCstation (in /var/tmp/cg6),
# fetch the result to OUT and check it against the checksums the Sun printed. Serial: 8N1.
set -e
H=$(cd "$(dirname "$0")" && pwd); T="python3 $H/../sunterm.py --bits 8 --parity n"
suite=$1; out=$2; shift 2
$T send "./cg6vec -s raw $suite 1 $* >& r.txt; ls -l r.txt" --until 'r\.txt\s*\n' --quiet 2 --max 600 > /dev/null
$T fetch /var/tmp/cg6/r.txt $out 2>/dev/null | tail -1
python3 $H/cg6cmp.py digest $out > /dev/null && echo "checksums agree with the Sun's"
