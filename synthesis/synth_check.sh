#!/bin/bash
YS=${YOSYS:-yosys}
if ! $YS -m slang -p "help read_slang" > /tmp/ys_slang.txt 2>&1; then
  echo "This yosys ($(which $YS)) cannot load the slang plugin."
  echo "Run: source ~/tools/oss-cad-suite/environment   (or set YOSYS=~/tools/oss-cad-suite/bin/yosys)"
  exit 1
fi
for d in s2_final_run1/iter5 s2_final_run2/iter12 s1_final_run3/iter10 s3_final_run3/iter13; do
  for m in flit_packer credit_tracker; do
    if $YS -m slang -q -p "read_slang llm_rtl/$d/$m.sv --top $m; proc; opt; check" > /tmp/ys.txt 2>&1; then
      echo "$d $m: OK"
    else
      echo "$d $m: FAILED: $(grep -m1 -i 'error' /tmp/ys.txt | cut -c1-120)"
    fi
  done
done
for m in flit_packer credit_tracker; do
  if $YS -m slang -q -p "read_slang rtl_tb_validation/$m.sv --top $m; proc; opt; check" > /tmp/ys.txt 2>&1; then
    echo "reference $m: OK"
  else
    echo "reference $m: FAILED: $(grep -m1 -i 'error' /tmp/ys.txt | cut -c1-120)"
  fi
done
