#!/bin/bash
# synth_qor.sh LABEL FILE TOP : gate count, flip-flops and logic depth for one module
YS=${YOSYS:-yosys}
label=$1; file=$2; top=$3
tmp=$(mktemp -d)
if [ -n "$READCMD" ]; then PLUG=""; else PLUG="-m slang"; fi
CMD="${READCMD:-read_slang $file --top $top}; synth -flatten -top $top; abc -g AND,NAND,OR,NOR,XOR,XNOR,MUX; opt_clean; tee -o $tmp/stat.txt stat; tee -o $tmp/ltp.txt ltp -noff"
if $YS $PLUG -q -p "$CMD" > $tmp/log.txt 2>&1; then
  num() { awk '{ if ($1 ~ /^[0-9]+$/) print $1; else print $NF }'; }
  cells=$(grep -iE "cells" $tmp/stat.txt | grep -viE "cell types" | head -1 | num)
  ffs=$(grep -E "DFF|DLATCH" $tmp/stat.txt | num | paste -sd+ | bc 2>/dev/null)
  depth=$(grep -oE "length=[0-9]+" $tmp/ltp.txt | head -1 | cut -d= -f2)
  printf "%-26s %-15s cells=%-6s flipflops=%-6s logic_depth=%s\n" "$label" "$top" "${cells:--}" "${ffs:-0}" "${depth:--}"
else
  printf "%-26s %-15s FAILED: %s\n" "$label" "$top" "$(grep -m1 -i error $tmp/log.txt | cut -c1-90)"
fi
rm -rf $tmp
