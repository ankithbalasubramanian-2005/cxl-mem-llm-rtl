#!/usr/bin/env python3
"""Audit packaged evidence; expected RTL failures are results, not audit errors."""
import hashlib,io,json,re,zipfile
from collections import Counter
from pathlib import Path

B=Path(__file__).resolve().parent.parent
checks={}
def check(name,condition):
    checks[name]=bool(condition)
    if not condition:print('AUDIT FAILED:',name)
def read(path):return json.loads((B/path).read_text())
selection=read('synthesis_bundle/selection.json')
with zipfile.ZipFile(B/'original_archives/cxl_project_original_sources.zip') as outer:
    inner=zipfile.ZipFile(io.BytesIO(outer.read('cxl_project_original_sources/llm_rtl.zip')))
    same=[];best=[]
    for x in selection:
        actual=hashlib.sha256((B/'synthesis_bundle'/x['rtl']).read_bytes()).hexdigest()
        orig=hashlib.sha256(inner.read(x['source'])).hexdigest()
        same.append(actual==orig==x['sha256'])
        log=read('synthesis_bundle/provenance/'+x['tag']+'.json')
        scores=[(z['scores'][x['module']],z['iteration']) for z in log if z.get('scores') and z['scores'].get(x['module']) is not None]
        best.append(min(scores)==(x['failing_tests'],x['iteration']))
check('18_original_RTL_hashes_match',len(same)==18 and all(same))
check('18_earliest_minimum_score_selections_match',len(best)==18 and all(best))
with zipfile.ZipFile(B/'original_archives/tb.zip') as z:
    sources=[x for x in z.namelist() if x.endswith('.py')]
    check('all_uploaded_judge_Python_sources_unchanged',all(z.read(x)==(B/'original_project'/x).read_bytes() for x in sources))
check('three_initial_prompts_reconstructed_exactly',all(x['reconstructed_prompt_matches_logged'] for x in read('evidence/prompt_reconstruction.json')))
check('nine_original_interface_checks_pass',len(read('evidence/interface_checks.json'))==9 and all(x['ok'] for x in read('evidence/interface_checks.json')))
fresh=read('synthesis_fresh/summary.json');old=read('synthesis_bundle/measured/summary.json')
check('36_uniform_synthesis_configurations_recorded',len(fresh)==36)
check('synthesis_status_counts_27_5_2_2',Counter(x['status'] for x in fresh)=={'PASS':27,'STRUCTURAL_ERROR':5,'FRONTEND_ERROR':2,'TOOL_RUNTIME_ERROR':2})
check('fresh_metrics_match_uploaded_metrics',all(all(a[k]==b[k] for k in ['status','cells','flipflops','latches','logic_depth']) for a,b in zip(old,fresh)))
check('failed_metrics_are_blank',all(all(x[k]=='' for k in ['cells','flipflops','latches','logic_depth']) for x in fresh if x['status']!='PASS'))
successes=[]
for x in fresh:
    if x['status']!='PASS':continue
    d=B/'synthesis_fresh'/x['tag']/x['module']/f"D{x['direction']}"
    stat=json.loads((d/'stat.json').read_text())['modules']['\\'+x['module']]
    depth=int(re.search(r'length\s*=\s*(\d+)',(d/'ltp.txt').read_text()).group(1))
    successes.append(stat['num_cells']==x['cells'] and depth==x['logic_depth'] and (d/'netlist.v').exists())
check('27_successful_metrics_agree_with_raw_stats',len(successes)==27 and all(successes))
reg=read('frozen_regression/summary.json');tags={'s1_final_run3','s2_final_run1','s2_final_run2','s3_final_run3'}
conv=[x for x in reg if x['tag'] in tags]
check('180_replay_configurations_recorded',len(reg)==180)
check('160_converged_replay_groups_pass',len(conv)==160 and all(x['status']=='PASS' for x in conv))
check('2480_converged_test_executions_zero_failures',sum(x['tests'] for x in conv)==2480 and sum(x['failures'] for x in conv)==0)
ass=read('assertion_results/summary.json');original=[x for x in ass if not x['mutant']];mut=[x for x in ass if x['mutant']]
check('assertion_counts_24_10_2',len(original)==36 and Counter(x['status'] for x in original)=={'PASS':24,'ASSERTION_FAIL':10,'TIMEOUT':2})
check('six_mutants_detected_by_assertions',len(mut)==6 and all(x['status']=='ASSERTION_FAIL' for x in mut))
check('20_executable_immediate_assertion_sites',sum(len(re.findall(r'\bassert\s*\(',p.read_text())) for p in (B/'verification').glob('*_assertions.sv'))==20)
corner=read('corner_cocotb/summary.json')
check('corner_case_fails_S2R2_only_both_directions',len(corner)==8 and all(x['status']==('FAIL' if x['tag']=='s2_final_run2' else 'PASS') for x in corner))
check('nine_figure_artifacts_present',len(list((B/'figures').glob('*.png')))==9)
check('Word_PDF_and_Markdown_present',all((B/f'CXL_Project_Handoff.{ext}').stat().st_size>10000 for ext in ['docx','pdf','md']))
compiled=[]
for p in (B/'verification').glob('*.py'):
    try:compile(p.read_text(),str(p),'exec');compiled.append(True)
    except SyntaxError:compiled.append(False)
check('supplemental_Python_sources_compile',all(compiled))
out={'overall':'PASS' if all(checks.values()) else 'FAIL','checks':checks,'summary':{'original_RTL_files':18,'uniform_synthesis_configurations':36,'synthesis_pass':27,'frozen_replay_configurations':180,'converged_replay_configurations':160,'converged_test_executions':2480,'assertion_pass':24,'assertion_fail':10,'assertion_timeout':2,'mutants_detected':6,'new_confirmed_bug':'S2 run 2 pending-credit clamp-before-drain loses one credit at 255 with simultaneous drain/free','recommended_demo':'s2_final_run1'}}
(B/'FINAL_CHECKS.json').write_text(json.dumps(out,indent=2))
print('Audit:',out['overall'],sum(checks.values()),'/',len(checks),'checks')
raise SystemExit(0 if all(checks.values()) else 1)
