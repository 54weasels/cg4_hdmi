#!/bin/bash
# place_seeds.sh - place and route with nextpnr, trying more than one seed (the CG6's build).
#
#   place_seeds.sh IN.json OUT.json LOG "SEED" "SEEDS" LIMIT nextpnr [options...]
#
# The CG6 fills about 93% of the chip's logic positions, and at that fill about half of all
# seeds fail: nextpnr cannot legalise the placement ("Unable to find legal placement"), or the
# routed design misses its clocks. Any seed that passes is as good as any other; the seed only
# moves cells, and nextpnr checks the timing of what it builds.
#
# So: place with SEED first. If that fails, place with every seed in SEEDS at once (each in
# the background, logs in OUT's folder under seeds/) and keep the one with the fastest clk that
# passes. A run still going after LIMIT seconds is stopped: the legaliser can search for ever.
# OUT.json and LOG get the result; the exit status is nextpnr's, or 1 if no seed passed.
# The same netlist and seed always give the same result, so the seed found here rebuilds this
# design exactly; after an edit to the sources, another seed may be needed.

if [ $# -lt 7 ]; then
    echo "usage: $0 IN.json OUT.json LOG \"SEED\" \"SEEDS\" LIMIT nextpnr [options...]" >&2
    exit 2
fi
IN=$1; OUT=$2; LOG=$3; SEED=$4; SEEDS=$5; LIMIT=$6
shift 6
NP=("$@")                                   # nextpnr and its options

# start nextpnr with seed $1, writing $2 and log $3; a watchdog stops it after LIMIT seconds.
# Sets PID.
start() {
    "${NP[@]}" --json "$IN" --write "$2" -l "$3" --seed "$1" > /dev/null 2>&1 &
    PID=$!
    ( t=0
      while [ $t -lt "$LIMIT" ] && kill -0 $PID 2>/dev/null; do sleep 5; t=$((t + 5)); done
      kill $PID 2>/dev/null ) > /dev/null 2>&1 &
}

# the routed clk frequency in log $1 (the last report), or nothing
clk_mhz() {
    grep -E "Max frequency for clock +'clk'" "$1" 2>/dev/null | tail -1 | sed -E 's/.*: ([0-9.]+) MHz.*/\1/'
}

# one line on how a run ended: $1 seed, $2 exit status, $3 log
report() {
    if [ "$2" -eq 0 ]; then
        printf "seed %-3s placed and routed: %s\n" "$1" \
            "$(grep 'Max frequency for clock' "$3" | tail -2 | sed -E "s/.*clock +//" | tr -s ' ' | tr '\n' ' ')"
    elif grep -q "Unable to find legal placement" "$3" 2>/dev/null; then
        printf "seed %-3s no legal placement\n" "$1"
    elif grep -q "Max frequency.*FAIL" "$3" 2>/dev/null; then
        printf "seed %-3s too slow: %s\n" "$1" \
            "$(grep 'Max frequency.*FAIL' "$3" | tail -1 | sed -E "s/.*clock +//" | tr -s ' ')"
    elif [ "$2" -gt 128 ]; then
        printf "seed %-3s stopped (the %s s limit, or by hand)\n" "$1" "$LIMIT"
    else
        printf "seed %-3s failed: %s\n" "$1" "$(grep -m1 ERROR "$3" 2>/dev/null)"
    fi
}

# 1. SEED alone
if [ -n "$SEED" ]; then
    echo "place_seeds: seed $SEED"
    start "$SEED" "$OUT" "$LOG"
    wait $PID; rc=$?
    report "$SEED" $rc "$LOG"
    [ $rc -eq 0 ] && exit 0
    rm -f "$OUT"
fi

# 2. every other seed in SEEDS at once
DIR=$(dirname "$OUT")/seeds
mkdir -p "$DIR"
[ -n "$SEED" ] && cp "$LOG" "$DIR/nextpnr_s$SEED.log"
TRY=""
for s in $SEEDS; do [ "$s" != "$SEED" ] && TRY="$TRY $s"; done
if [ -z "$TRY" ]; then echo "place_seeds: no other seeds to try (SEEDS)"; exit 1; fi
echo "place_seeds: trying seeds$TRY at once (logs in $DIR)"
PIDS=""
for s in $TRY; do
    rm -f "$DIR/pnr_s$s.json"
    start "$s" "$DIR/pnr_s$s.json" "$DIR/nextpnr_s$s.log"
    PIDS="$PIDS $PID"
done
BEST=""; BESTF=0
set -- $PIDS
for s in $TRY; do
    wait "$1"; rc=$?; shift
    report "$s" $rc "$DIR/nextpnr_s$s.log"
    if [ $rc -eq 0 ]; then
        f=$(clk_mhz "$DIR/nextpnr_s$s.log")
        if [ -n "$f" ] && awk "BEGIN { exit !($f > $BESTF) }"; then BEST=$s; BESTF=$f; fi
    fi
done
if [ -z "$BEST" ]; then
    echo "place_seeds: no seed passed; try others (SEEDS=...) or see docs/cg6.md section 4"
    exit 1
fi
mv "$DIR/pnr_s$BEST.json" "$OUT"
cp "$DIR/nextpnr_s$BEST.log" "$LOG"
rm -f "$DIR"/pnr_s*.json
echo "place_seeds: seed $BEST kept ($BESTF MHz); make SEED=$BEST starts there next time"
exit 0
