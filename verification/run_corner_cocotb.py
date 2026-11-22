#!/usr/bin/env python3
"""Cross-check the new corner case against the uploaded Python golden model."""
import argparse,json,os,sys,xml.etree.ElementTree as ET
from pathlib import Path
from cocotb_tools.runner import get_runner
here=Path(__file__).resolve().parent
base=here.parent
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--out',type=Path,default=base/'corner_cocotb')
args=parser.parse_args();args.out=args.out.resolve()
sys.path.insert(0,str(base/'original_project'))
sys.path.insert(0,str(here))
os.environ['PYTHONPATH']=str(base/'original_project')+os.pathsep+str(here)+os.pathsep+os.environ.get('PYTHONPATH','')
rows=[]
for tag in ['s1_final_run3','s2_final_run1','s2_final_run2','s3_final_run3']:
    for direction in [0,1]:
        d=args.out/tag/f'D{direction}';d.mkdir(parents=True,exist_ok=True)
        runner=get_runner('icarus')
        runner.build(sources=[base/'synthesis_bundle/rtl'/tag/'credit_tracker.sv'],hdl_toplevel='credit_tracker',parameters={'DIRECTION':direction},build_args=['-g2012'],build_dir=d/'build',timescale=('1ns','1ps'),log_file=d/'build.log')
        xml=runner.test(test_module='credit_corner_cocotb',hdl_toplevel='credit_tracker',seed=1234,build_dir=d/'build',test_dir=d,results_xml=str(d/'results.xml'),extra_env={'TB_DIRECTION':str(direction),'TB_SEED':'1234','TB_RX_DEPTH':'16'},log_file=d/'sim.log')
        nodes=ET.parse(xml).getroot().findall('.//testcase');failed=sum(n.find('failure') is not None for n in nodes)
        row={'tag':tag,'direction':direction,'tests':len(nodes),'failures':failed,'status':'PASS' if not failed else 'FAIL'};rows.append(row);print(row,flush=True)
(args.out/'summary.json').write_text(json.dumps(rows,indent=2))
