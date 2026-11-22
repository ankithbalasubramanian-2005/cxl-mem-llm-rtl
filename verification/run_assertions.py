#!/usr/bin/env python3
"""Run independent monitors on selected RTL; keep original judge results separate."""
import argparse,csv,json,os,re,shutil,subprocess
from pathlib import Path

HERE=Path(__file__).resolve().parent
def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--rtl-root',type=Path,default=HERE.parent/'synthesis_bundle')
    ap.add_argument('--out',type=Path,default=HERE.parent/'assertion_results')
    ap.add_argument('--iverilog',default=os.environ.get('IVERILOG','iverilog'))
    ap.add_argument('--vvp',default=os.environ.get('VVP','vvp'))
    ap.add_argument('--ivl-dir',default=os.environ.get('IVL_DIR',''))
    args=ap.parse_args();args.out.mkdir(parents=True,exist_ok=True)
    rows=[]
    def run_case(label,module,src,direction,mutant=False):
        top='credit_assert_tb' if module=='credit_tracker' else 'packer_assert_tb'
        monitor=HERE/f'{module}_assertions.sv';tb=HERE/f'{top}.sv'
        name=f'{label}_{module}_D{direction}';net=args.out/f'{name}.vvp'
        cmd=[args.iverilog]+(['-B',args.ivl_dir] if args.ivl_dir else [])+['-g2012','-s',top,'-P',f'{top}.DIRECTION={direction}','-o',str(net),str(src),str(monitor),str(tb)]
        comp=subprocess.run(cmd,capture_output=True,text=True,timeout=30)
        (args.out/f'{name}.compile.log').write_text(comp.stdout+comp.stderr)
        status='COMPILE_ERROR';rc=comp.returncode;output=comp.stdout+comp.stderr
        if comp.returncode==0:
            try:
                sim=subprocess.run([args.vvp]+(['-M',args.ivl_dir] if args.ivl_dir else [])+[str(net)],capture_output=True,text=True,timeout=12)
                rc=sim.returncode;output=sim.stdout+sim.stderr
                status='PASS' if rc==0 else ('ASSERTION_FAIL' if 'A_' in output else 'SIMULATION_ERROR')
            except subprocess.TimeoutExpired:
                rc=None;output='Wall-clock timeout after 12 seconds; possible delta-cycle nonconvergence.';status='TIMEOUT'
        (args.out/f'{name}.log').write_text(output)
        net.unlink(missing_ok=True)
        row=dict(label=label,module=module,direction=direction,mutant=mutant,status=status,returncode=rc,evidence=f'{name}.log',detail=next((x for x in output.splitlines() if 'FATAL:' in x),output.splitlines()[0] if output else ''))
        rows.append(row);print(f'{name}: {status} {row["detail"]}',flush=True)
        return row
    selection=json.loads((args.rtl_root/'selection.json').read_text())
    for selected in selection:
        for direction in [0,1]:run_case(selected['tag'],selected['module'],args.rtl_root/selected['rtl'],direction)
    # All injected defects are applied to copies of a passing control, never source RTL.
    mutdir=args.out/'mutants';mutdir.mkdir(exist_ok=True)
    bases={m:(args.rtl_root/'rtl/s2_final_run1'/f'{m}.sv').read_text() for m in ['credit_tracker','flit_packer']}
    mutations=[
      ('M1_reserved_credit','credit_tracker',"crd_req_field  = 4'b0000;","crd_req_field  = 4'b1000;"),
      ('M2_send_decrement','credit_tracker','nxt_snd0 = nxt_snd0 - 1;','nxt_snd0 = nxt_snd0 - 2;'),
      ('M3_pending_saturation','credit_tracker','if (nxt_pend0 > PEND_MAX) nxt_pend0 = PEND_MAX;','if (nxt_pend0 > PEND_MAX-1) nxt_pend0 = PEND_MAX-1;'),
      ('M4_credit_taken','flit_packer','assign crd_taken = rst_n && slot_free && crd_taken_c;',"assign crd_taken = 1'b0;"),
      ('M5_ready','flit_packer','assign msg_ready = rst_n && slot_free && (rem == 0) && !llcrd_eff;','assign msg_ready = rst_n && slot_free;'),
      ('M6_stall_stability','flit_packer','if (slot_free) begin',"if (1'b1) begin"),
    ]
    for label,module,old,new in mutations:
        text=bases[module]
        if text.count(old)!=1:raise RuntimeError(f'Mutation anchor not unique: {label}')
        src=mutdir/f'{label}.sv';src.write_text(text.replace(old,new));run_case(label,module,src,0,True)
    (args.out/'summary.json').write_text(json.dumps(rows,indent=2))
    with (args.out/'summary.csv').open('w',newline='') as f:
        w=csv.DictWriter(f,fieldnames=rows[0].keys());w.writeheader();w.writerows(rows)
    version=subprocess.run([args.iverilog,'-V'],capture_output=True,text=True)
    (args.out/'tool_version.txt').write_text(version.stdout+version.stderr)
    (args.out/'settings.json').write_text(json.dumps({'directed_tests':'saturation/drain, simultaneous credit/send, rollover 0..8, stalls, LLCRD, reset','random_cycles_per_configuration':2000,'credit_rng_seed':'0x1badf00d','packer_rng_seed':'0xc001cafe','monitor_type':'simulation-only SystemVerilog immediate assertions','formal_proof':False},indent=2))
    print('Original:',{s:sum(x['status']==s and not x['mutant'] for x in rows) for s in sorted(set(x['status'] for x in rows))})
    print('Mutants detected:',sum(x['mutant'] and x['status']=='ASSERTION_FAIL' for x in rows),'/ 6')
if __name__=='__main__':main()
