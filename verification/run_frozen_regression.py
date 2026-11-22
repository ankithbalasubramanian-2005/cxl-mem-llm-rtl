#!/usr/bin/env python3
"""Replay uploaded, unmodified cocotb tests with a new driver (original runner absent).
All nine selected pairs use seed 1234; four logged-converged pairs use 1234..1243.
No LLM calls, no changes to golden models or frozen tests.
"""
import argparse,csv,hashlib,json,os,signal,subprocess,sys,time
import xml.etree.ElementTree as ET
from pathlib import Path

HERE=Path(__file__).resolve().parent
def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--rtl-root',type=Path,default=HERE.parent/'synthesis_bundle')
    ap.add_argument('--project',type=Path,default=HERE.parent/'original_project')
    ap.add_argument('--out',type=Path,default=HERE.parent/'frozen_regression')
    ap.add_argument('--timeout',type=int,default=180)
    ap.add_argument('--one',nargs=4,metavar=('TAG','MODULE','DIRECTION','SEED'))
    args=ap.parse_args();args.out=args.out.resolve();args.project=args.project.resolve();args.rtl_root=args.rtl_root.resolve()
    args.out.mkdir(parents=True,exist_ok=True)
    if args.one:
        from cocotb_tools.runner import get_runner
        tag,module,direction,seed=args.one;direction=int(direction);seed=int(seed)
        sys.path.insert(0,str(args.project))
        os.environ['PYTHONPATH']=str(args.project)+os.pathsep+os.environ.get('PYTHONPATH','')
        d=args.out/tag/module/f'D{direction}';d.mkdir(parents=True,exist_ok=True)
        runner=get_runner('icarus')
        runner.build(sources=[args.rtl_root/'rtl'/tag/f'{module}.sv'],hdl_toplevel=module,
                     parameters={'DIRECTION':direction},build_args=['-g2012'],
                     build_dir=d/'build',timescale=('1ns','1ps'),log_file=d/'build.log')
        test='test_flit_packer' if module=='flit_packer' else 'test_credit_tracker'
        runner.test(test_module='tb.tests.'+test,hdl_toplevel=module,seed=seed,
                    build_dir=d/'build',test_dir=d,results_xml=str(d/f'seed{seed}.xml'),
                    extra_env={'TB_DIRECTION':str(direction),'TB_SEED':str(seed),'TB_RX_DEPTH':'16'})
        return
    selection=json.loads((args.rtl_root/'selection.json').read_text());rows=[]
    converged={'s1_final_run3','s2_final_run1','s2_final_run2','s3_final_run3'}
    for x in selection:
        for direction in [0,1]:
            for seed in range(1234,1244 if x['tag'] in converged else 1235):
                d=args.out/x['tag']/x['module']/f'D{direction}';d.mkdir(parents=True,exist_ok=True)
                log=d/f'seed{seed}.log';xml=d/f'seed{seed}.xml'
                cmd=[sys.executable,str(Path(__file__).resolve()),'--rtl-root',str(args.rtl_root),'--project',str(args.project),'--out',str(args.out),'--one',x['tag'],x['module'],str(direction),str(seed)]
                start=time.monotonic()
                with log.open('w') as f:
                    p=subprocess.Popen(cmd,stdout=f,stderr=subprocess.STDOUT,start_new_session=True)
                    try:rc=p.wait(timeout=args.timeout);status='COMPLETE'
                    except subprocess.TimeoutExpired:
                        os.killpg(p.pid,signal.SIGKILL);p.wait();rc=None;status='TIMEOUT'
                tests=failures=skipped=None;failed=[]
                if xml.exists():
                    nodes=ET.parse(xml).getroot().findall('.//testcase');tests=len(nodes)
                    failed=[n.get('name') for n in nodes if n.find('failure') is not None or n.find('error') is not None]
                    failures=len(failed);skipped=sum(n.find('skipped') is not None for n in nodes)
                    status='PASS' if failures==0 and rc==0 else 'TEST_FAIL'
                elif status!='TIMEOUT':status='RUN_ERROR'
                row=dict(tag=x['tag'],module=x['module'],direction=direction,seed=seed,status=status,tests=tests,failures=failures,skipped=skipped,seconds=round(time.monotonic()-start,2),failed_tests=failed,log=str(log.relative_to(args.out)))
                rows.append(row)
                (args.out/'summary.json').write_text(json.dumps(rows,indent=2))
                with (args.out/'summary.csv').open('w',newline='') as f:
                    w=csv.DictWriter(f,fieldnames=rows[0]);w.writeheader();w.writerows(rows)
                print(f"{x['tag']} {x['module']} D{direction} seed={seed} {status} tests={tests} failed={failures}",flush=True)
    # Hash only source files, excluding cache artifacts and generated simulator files.
    files={str(p.relative_to(args.project)):hashlib.sha256(p.read_bytes()).hexdigest() for p in (args.project/'tb').rglob('*.py')}
    (args.out/'judge_source_hashes.json').write_text(json.dumps(files,indent=2))
    (args.out/'settings.json').write_text(json.dumps({'seeds':list(range(1234,1244)),'base_seed_all_nine':1234,'timeout_per_configuration_seconds':args.timeout,'driver':'new cocotb_tools.runner driver; original scripts/run_tests.py absent','judge_sources':'uploaded tb/*.py unchanged','cocotb_version':__import__('cocotb').__version__},indent=2))
    print('COMPLETE configurations',len(rows),'statuses',{s:sum(r['status']==s for r in rows) for s in set(r['status'] for r in rows)})
if __name__=='__main__':main()
