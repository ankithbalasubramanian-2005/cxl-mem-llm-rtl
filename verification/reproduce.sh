#!/usr/bin/env bash
# Release wrapper. Stages the unchanged experiment drivers in a fresh directory.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
action=${1:?use judge, frozen, assertions, corner, synthesis, figures, or paper}
out=${2:?supply a new output directory}
mkdir -p "$(dirname "$out")"
mkdir "$out"
out=$(cd "$out" && pwd)
export PYTHONDONTWRITEBYTECODE=1
case "$action" in
 judge)
   cd "$root/judge"
   rc=0
   for t in model-tests test mutants; do
     if make "$t" RTL=../reference_rtl >"$out/$t.log" 2>&1; then echo "$t passed"; else rc=1; cat "$out/$t.log"; fi
   done
   exit "$rc";;
 frozen)
   cp -r "$root/selected_rtl" "$out/inputs"
   python - "$out/inputs/selection.json" <<'PY'
import json,sys
from pathlib import Path
p=Path(sys.argv[1])
tags={'s1_final_run3','s2_final_run1','s2_final_run2','s3_final_run3'}
p.write_text(json.dumps([x for x in json.loads(p.read_text()) if x['tag'] in tags]))
PY
   python "$root/verification/run_frozen_regression.py" --rtl-root "$out/inputs" --project "$root/judge" --out "$out/results";;
 assertions)
   python "$root/verification/run_assertions.py" --rtl-root "$root/selected_rtl" --out "$out/results";;
 corner)
   mkdir -p "$out/stage/verification" "$out/stage/improvements/"
   cp "$root"/verification/*.{py,sv} "$out/stage/verification/"
   cp -r "$root/selected_rtl" "$out/stage/synthesis_bundle"
   cp -r "$root/judge" "$out/stage/original_project"
   cp -r "$root/improvements/repair_study" "$root/improvements/baseline" "$out/stage/improvements/"
   python "$out/stage/verification/run_corner_cocotb.py" --out "$out/original"
   python "$out/stage/improvements/repair_study/run_repair_checks.py" --out "$out/repaired"
   python "$out/stage/improvements/baseline/run_baseline_checks.py" --out "$out/reference";;
 synthesis)
   cp -r "$root/selected_rtl" "$out/inputs"
   cp "$root/synthesis/run_synthesis.py" "$out/inputs/"
   for study in inputs baseline repair_study; do
     if [ "$study" != inputs ]; then
       mkdir "$out/$study"
       cp -r "$root/improvements/$study/"{rtl,selection.json,run_synthesis.py} "$out/$study/"
     fi
     python "$out/$study/run_synthesis.py" --yosys yowasp-yosys --timeout 120 --memory-mb 3072 --unroll-limit 4000 --out "$out/results/$study"
   done;;
 figures)
   mkdir "$out/assets"
   # Redirect only the legacy workspace path in a disposable copy of the plotting script.
   python - "$root" "$out" <<'PY'
import sys
from pathlib import Path
root,out=map(Path,sys.argv[1:])
s=(root/'figures/build_assets.py').read_text()
assert s.count("Path('/workspace/work/submission')")==1
(out/'build_assets.py').write_text(s.replace("Path('/workspace/work/submission')",f'Path({str(root)!r})'))
PY
   python "$out/build_assets.py";;
 paper)
   cp -r "$root/docs/paper/." "$out/"
   cd "$out"
   rm report.pdf
   pdflatex -halt-on-error -interaction=nonstopmode report.tex >pass1.log
   pdflatex -halt-on-error -interaction=nonstopmode report.tex >pass2.log
   pdfinfo report.pdf | grep -E '^Pages:';;
 *) echo "Unknown action: $action" >&2; exit 2;;
esac
