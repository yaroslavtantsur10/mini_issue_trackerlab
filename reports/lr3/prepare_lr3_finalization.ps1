# Windows PowerShell 5.1 / PowerShell 7.
# Run from the lab03-testing repository root. No commit, tag, or push.
[CmdletBinding()]
param()
$ErrorActionPreference = "Stop"
$Root = (& git rev-parse --show-toplevel)
if ($LASTEXITCODE -ne 0 -or -not $Root) {
    throw "Run from the Mini Issue Tracker repository."
}
$Root = $Root.Trim()
$Python = Join-Path $Root ".venv\Scripts\python.exe"
$Reports = Join-Path $Root "reports\lr3"
$Helper = Join-Path $Reports "lr3_finalize_helper.py"
if (-not (Test-Path -LiteralPath $Python -PathType Leaf)) {
    throw "Existing .venv Python not found."
}
if (-not (Test-Path -LiteralPath $Reports -PathType Container)) {
    throw "Existing LR3 reports not found."
}
if (Test-Path -LiteralPath $Helper) {
    throw "Existing helper: preserve prior evidence."
}
$HelperCode = @'
import csv
import hashlib
import importlib.metadata
import io
import json
import os
import re
import sqlite3
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET
from pathlib import Path
from unittest.mock import patch

R0="2ec7434f5261057696cb43ff1b19cbba6c269253"
T1="7ba78e5eeea436264f4d9b219b56fd4c16ec75b7"
TREE="625ab8ca1cfff771641945589ffefc8553fe07e1"
M={"M1":"84b6f466222c53874ac10c8e8943ed706fea7bd1",
   "M2":"44c658341e9f03f5652c62d8fbc9b784a0cecc4f",
   "M3":"ae5237b04abb7bf5d10788d3d8a7b7c341074bb6"}
F={"M1":"4a22f12f5cdca683a9d9bd83af60274dda24bc32",
   "M3":"683596072adef469da929f3450ce38aa1cc46881"}
AI="tests/test_lr3_ai.py::"
OWN="tests/test_lr3_additional.py::test_lr3_unassign_in_progress_preserves_fields"
NEW={
 AI+"test_lr3_invalid_assignee_patch_is_atomic[OPEN]":("AI — прийнято без змін","AC-05-05; AC-07-03; AC-07-06","BR-17; BR-20","OPEN: 422, priority=medium та assignee_id=1 після GET і перезапуску."),
 AI+"test_lr3_invalid_assignee_patch_is_atomic[IN_PROGRESS]":("AI — прийнято без змін","AC-05-05; AC-07-03; AC-07-06","BR-17; BR-20","IN_PROGRESS: 422, обидва поля та вся заявка незмінні після GET і перезапуску."),
 AI+"test_lr3_title_roundtrip_and_persistence[ordinary-title]":("AI — прийнято без змін","AC-01-02; AC-02-02; AC-07-01","","201; Save button без змін після GET і перезапуску."),
 AI+"test_lr3_title_roundtrip_and_persistence[apostrophe-title]":("AI — прийнято без змін","AC-01-02; AC-02-02; AC-07-01","","201; O'Brien без змін після GET і перезапуску."),
 AI+"test_lr3_patch_description_priority_in_progress":("AI — прийнято без змін","AC-03-02; AC-05-04","BR-09","IN_PROGRESS: змінені лише опис і пріоритет; виконавець незмінний."),
 AI+"test_lr3_reassign_agent_b_in_progress":("AI — прийнято без змін","AC-05-02","","IN_PROGRESS: виконавець 1 → 2; інші поля незмінні."),
 OWN:("Студент — сценарій за допомогою AI","AC-05-03","BR-09; BR-11","IN_PROGRESS: assignee_id=null, повторний GET підтверджує незмінність інших полів."),
}
EXPECTED={("M1","T0"):(398,2),("M1","T1"):(405,2),
          ("M2","T0"):(400,0),("M2","T1"):(405,2),
          ("M3","T0"):(400,0),("M3","T1"):(406,1)}

def need(ok,msg):
    if not ok:
        raise RuntimeError(msg)

def git(root,*args,binary=False):
    result=subprocess.run(["git","-C",str(root),*args],capture_output=True,check=True).stdout
    return result if binary else result.decode("utf-8").strip()

def read_json(p):
    return json.loads(p.read_text(encoding="utf-8-sig"))

def save_json(p,data):
    p.write_text(json.dumps(data,ensure_ascii=False,indent=2)+"\n",encoding="utf-8")

def read_csv(p):
    with p.open(encoding="utf-8-sig",newline="") as f:
        return list(csv.DictReader(f))

def csv_text(rows,fields=None):
    stream=io.StringIO(newline="")
    writer=csv.DictWriter(stream,fieldnames=fields or list(rows[0]),lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
    return stream.getvalue()

def save_csv(p,rows):
    p.write_text(csv_text(rows),encoding="utf-8-sig")

def check_root(root):
    need(git(root,"branch","--show-current")=="lab03-testing","Use lab03-testing")
    need(git(root,"rev-parse","HEAD")==T1,"HEAD must be frozen T1")
    need(git(root,"rev-parse","HEAD:tests")==TREE,"Frozen T1 tree mismatch")
    need(not git(root,"diff","--name-only",R0,T1,"--","app","requirements-lock.txt"),"Business code differs from R0")
    need(not git(root,"status","--porcelain","--untracked-files=all","--","app","tests","requirements-lock.txt"),
         "App/tests/lock modified")
    need(git(root,"rev-parse","lab02-implemented^{commit}")==R0,"R0 tag mismatch")
    for card,sha in M.items():
        need(git(root,"rev-parse",f"lab03-{card.lower()}")==sha,f"{card} ref mismatch")
        need(git(root,"rev-list","--parents","-n","1",sha).split()==[sha,R0],f"{card} parent mismatch")
    for card,sha in F.items():
        need(git(root,"rev-parse",f"lab03-{card.lower()}-fixed")==sha,f"{card} fixed ref mismatch")
        need(git(root,"rev-list","--parents","-n","1",sha).split()==[sha,M[card]],f"{card} fixed parent mismatch")
        need(git(root,"rev-parse",sha+":app")==git(root,"rev-parse",R0+":app"),"Fixed app mismatch")

def evidence(root,rep):
    b=rep/"mutation-matrix"; f=rep/"fix-verification"
    rows=read_csv(b/"runs.csv")
    need(len(rows)==6,"Expected six matrix runs")
    runmap={(r["mutation"],r["suite"]):r for r in rows}
    need(set(runmap)==set(EXPECTED),"Unexpected matrix cases")
    collected={}
    for (card,suite),expected in EXPECTED.items():
        r=runmap[(card,suite)]
        need((int(r["passed"]),int(r["failed"]))==expected and int(r["collected"])==sum(expected),
             f"{card}/{suite}: counts do not match the reported experiment")
        need(r["code_commit"]==M[card] and r["tests_commit"]==(R0 if suite=="T0" else T1),
             "Matrix hash mismatch")
        testtree=git(root,"rev-parse",r["tests_commit"]+":tests")
        need(r["tests_tree"]==testtree,"Matrix test tree mismatch")
        need(int(r["exit_code"])==(1 if expected[1] else 0),"Unexpected pytest exit")
        need(r["outcome"]==("DETECTED" if expected[1] else "SURVIVED"),"Matrix classification mismatch")
        events=read_json(b/f"pytest-{card.lower()}-{suite.lower()}-results.json")
        ids=events["collected_nodeids"]
        need(len(ids)==len(set(ids))==sum(expected),"Collection mismatch")
        if suite in collected:
            need(set(ids)==set(collected[suite]),"Same suite collected different cases")
        else:
            collected[suite]=ids
    added=set(collected["T1"])-set(collected["T0"])
    need(set(collected["T0"]).issubset(collected["T1"]) and added==set(NEW),
         f"Unexpected new node IDs: {sorted(added)}; review actual T1 first")
    scores=read_json(b/"mutation-score.json")
    need(scores["T0"]["detected"]==1 and scores["T1"]["detected"]==3
         and scores["T0"]["mutation_score_percent"]==33.33
         and scores["T1"]["mutation_score_percent"]==100,"Mutation score mismatch")
    for suite in ("t0","t1"):
        totals=read_json(rep/f"coverage-{suite}.json")["totals"]
        need((totals["covered_lines"],totals["num_statements"],totals["covered_branches"],
              totals["num_branches"])==(374,385,78,88),"Coverage mismatch")
    controls={}
    for name in M:
        for prefix,sha in (("control-r0-",R0),("control-",M[name])):
            data=read_json(rep/f"{prefix}{name}.json")
            need(data["commit"]==sha and data["result"]=="PASS","Control mismatch")
            controls[prefix+name]=data
    def states(key):
        return [e["response"] for e in controls[key]["events"]
                if e["method"]=="GET" and re.fullmatch(r"/issues/\d+",e["path"])]
    a=states("control-r0-M2"); mb=states("control-M2")
    need(len(a)==len(mb)==2,"M2 GET evidence missing")
    need([(v["priority"],v["assignee_id"]) for v in a+mb]
         ==[("medium",1),("medium",1),("medium",1),("high",1)],"M2 GET mismatch")
    for card in F:
        for phase,count in (("before",1),("after",1),("target-repeat",1),("full-t1",407)):
            data=read_json(f/f"pytest-{card.lower()}-{phase}-summary.json")
            need(data["verified"] and data["tests_tree"]==TREE and data["tests_commit"]==T1
                 and data["collected"]==count and data["code_commit"]==(M[card] if phase=="before" else F[card]),
                 f"Fix evidence mismatch {card}/{phase}")
            need(data["exit_code"]==(1 if phase=="before" else 0),"Target/full exit mismatch")
        r=read_json(f/f"ruff-{card.lower()}-fixed-summary.json")
        need(r["exit_code"]==0 and r["code_commit"]==F[card],"Ruff evidence mismatch")
        control=read_json(f/f"control-{card.lower()}-fixed.json")
        need(control["result"]=="PASS" and control["commit"]==F[card],"Fixed control mismatch")
        for name in (f"fix-{card.lower()}.patch",):
            need((f/name).stat().st_size>0,"Missing fix diff")
    for card in M: need((rep/f"mutation-{card}.patch").stat().st_size>0,"Missing mutation diff")
    bandits={label:read_json(rep/f"bandit-{label}.json") for label in ("r0","m3","m3-fixed")}
    need(all(v.get("errors")==[] for v in bandits.values()),"Earlier Bandit errors")
    need([len(bandits[x]["results"]) for x in ("r0","m3","m3-fixed")]==[0,1,0],"Bandit counts mismatch")
    finding=bandits["m3"]["results"][0]
    need(finding["test_id"]=="B608" and finding["filename"].replace("\\","/").endswith("app/database.py")
         and finding["line_number"]==107 and finding["issue_severity"]=="MEDIUM"
         and finding["issue_confidence"]=="MEDIUM" and str(finding["issue_cwe"]["id"])=="89",
         "Reported Bandit finding differs from JSON")
    draft=rep/"t-ai-draft.txt"
    need(draft.exists() and draft.stat().st_size>0,"Recovered t-ai-draft.txt missing")
    # Verify experiment source artifacts are intact enough to link.
    return collected,runmap,controls,bandits

def run(root,args,log):
    env=dict(os.environ); env.pop("PYTEST_ADDOPTS",None); env.pop("PYTEST_PLUGINS",None)
    env["PYTHONDONTWRITEBYTECODE"]="1"; env["PYTHONIOENCODING"]="utf-8"
    start=time.perf_counter()
    with log.open("w",encoding="utf-8") as stream:
        stream.write(subprocess.list2cmdline(args)+"\n")
        with subprocess.Popen(args,cwd=root,env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                              encoding="utf-8",errors="replace",text=True) as proc:
            for line in proc.stdout:
                print(line,end="",flush=True);stream.write(line);stream.flush()
            code=proc.wait()
        elapsed=round(time.perf_counter()-start,3)
        stream.write(f"\nexit_code={code}; elapsed_seconds={elapsed}\n")
    return code,elapsed

def snapshot_db(root):
    paths=set()
    for pattern in ("*.db","*.db-*","*.sqlite","*.sqlite-*","*.sqlite3","*.sqlite3-*"):
        paths.update(root.glob(pattern))
        if (root/"data").exists(): paths.update((root/"data").rglob(pattern))
    return {p.relative_to(root).as_posix():hashlib.sha256(p.read_bytes()).hexdigest() for p in paths if p.is_file()}

def http_security(root,out):
    sys.path.insert(0,str(root))
    from fastapi.testclient import TestClient
    from app.main import create_app
    from app import database
    result={"commit":T1,"test_database":"unique TemporaryDirectory/control.db","checks":[]}
    def record(name,ok,**detail):
        result["checks"].append({"check":name,"passed":bool(ok),**detail})
    with tempfile.TemporaryDirectory(prefix="lr3-security-") as t:
        with TestClient(create_app(Path(t)/"control.db")) as c:
            post=c.post("/issues",json={"title":"O'Brien","priority":"medium"})
            need(post.status_code==201,"Security setup failed")
            original=post.json();path=f"/issues/{original['id']}"
            get=c.get(path)
            record("apostrophe-roundtrip",get.status_code==200 and get.json()==original and original["title"]=="O'Brien",
                   post_status=post.status_code,get_status=get.status_code,title=get.json().get("title"))
            assign=c.patch(path,json={"assignee_id":1});need(assign.status_code==200,"Assignment setup failed")
            before=c.get(path).json()
            for label,body in [
                ("overlong-title",{"title":"x"*121}),("overlong-description",{"description":"x"*2001}),
                ("unknown-field",{"priority":"high","unexpected":True}),("invalid-enum",{"priority":"HIGH"}),
                ("invalid-assignee-atomic",{"priority":"high","assignee_id":999}),
                ("invalid-null",{"title":None})]:
                response=c.patch(path,json=body);after=c.get(path)
                record(label,response.status_code==422 and response.json().get("error",{}).get("code")=="VALIDATION_ERROR"
                       and after.status_code==200 and after.json()==before and "traceback" not in response.text.lower(),
                       status=response.status_code,before=before,after=after.json(),
                       expected_status=422,response=response.json())
            bad=c.post("/issues",json={"title":"Invalid issue","priority":"HIGH"})
            listing=c.get("/issues")
            record("invalid-post-preserves-list",bad.status_code==422 and listing.status_code==200 and listing.json()==[before],
                   status=bad.status_code,after=listing.json())
            for author in (1,2):
                r=c.post(path+"/comments",json={"author_id":author,"text":"Synthetic control comment"})
                record(f"author-id-{author}-without-auth",r.status_code==201 and r.json().get("author_id")==author,
                       status=r.status_code,returned_author=r.json().get("author_id"))
            comments=c.get(path+"/comments")
            r=c.post(path+"/comments",json={"author_id":999,"text":"Synthetic invalid author"})
            latest=c.get(path+"/comments")
            record("invalid-author-preserves-comments",r.status_code==422 and latest.status_code==200 and
                   comments.status_code==200 and latest.json()==comments.json(),status=r.status_code)
            # Only an in-process, synthetic fault; not a change to frozen source/tests.
            with patch.object(database,"insert_issue",side_effect=sqlite3.OperationalError("LR3_PRIVATE_SQL_MARKER")):
                err=c.post("/issues",json={"title":"Synthetic error"})
            after=c.get(path)
            record("no-traceback-or-private-sql",err.status_code==500 and
                   err.json().get("error",{}).get("code")=="INTERNAL_ERROR" and
                   "traceback" not in err.text.lower() and "LR3_PRIVATE_SQL_MARKER" not in err.text and
                   after.status_code==200 and after.json()==before,status=err.status_code,response=err.json())
    result["all_checks_passed"]=all(x["passed"] for x in result["checks"])
    result["trust_boundary"]="Valid author_id identifies a selected directory entry, not an authenticated identity; no authorization."
    save_json(out,result)
    need(result["all_checks_passed"],"HTTP safety controls failed; inspect JSON")

# Heuristic detection only. Never log actual candidate values.
RULES={
 "github-token":re.compile(rb"\b(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{35,})\b"),
 "openai-style-key":re.compile(rb"\bsk-(?:proj-)?[A-Za-z0-9_-]{32,}\b"),
 "aws-access-id":re.compile(rb"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"),
 "private-key":re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----"),
 "credential-assignment":re.compile(rb"""(?im)^\s*["']?(?:api[_-]?key|access[_-]?token|password|client[_-]?secret|secret[_-]?key)["']?\s*[:=]\s*["']([^"'\r\n]{8,})["']"""),
}
def db_path(name):
    n=Path(name).name.lower()
    return bool(re.search(r"\.(?:db|sqlite|sqlite3)(?:-(?:wal|shm|journal))?$",n)) or n==".env" or n.startswith(".env.")
def text_bytes(raw):
    if raw.startswith((b"\xff\xfe",b"\xfe\xff")):
        try:return raw.decode("utf-16").encode("utf-8")
        except UnicodeError:return None
    if b"\0" in raw[:8192]:return None
    try:raw.decode("utf-8-sig");return raw
    except UnicodeError:return None
def git_safety(root,rep,out):
    suspicious=[];binary=0;text_count=0;large=0
    tracked=git(root,"ls-files","-z",binary=True).decode("utf-8").split("\0")
    history=git(root,"log","--all","--format=","--name-only","-z",binary=True).decode("utf-8").split("\0")
    paths=sorted(set(t.strip("\n") for t in tracked+history if t.strip("\n")))
    path_flags=[p for p in paths if db_path(p)]
    def scan(raw,location):
        nonlocal binary,text_count
        if raw.startswith(b"SQLite format 3\0"):
            suspicious.append({"location":location,"rule":"sqlite-file-signature"});return
        text=text_bytes(raw)
        if text is None:binary+=1;return
        text_count+=1
        for label,pattern in RULES.items():
            if pattern.search(text):
                suspicious.append({"location":location,"rule":label})
    objects=git(root,"rev-list","--objects","--all").splitlines()
    for line in objects:
        oid,_,name=line.partition(" ")
        if not name:continue
        if git(root,"cat-file","-t",oid)!="blob":continue
        size=int(git(root,"cat-file","-s",oid))
        if size>5_000_000:large+=1;continue
        scan(git(root,"cat-file","blob",oid,binary=True),f"history:{oid}:{name}")
    # Include tracked working bytes and candidate report files, not ignored local DBs.
    candidates=set(p for p in tracked if p)
    for name in git(root,"ls-files","--others","--exclude-standard","-z","--","reports/lr3",binary=True).decode("utf-8").split("\0"):
        if name:candidates.add(name)
    for name in sorted(candidates):
        p=root/name
        if not p.is_file():continue
        if db_path(name):path_flags.append(name)
        if p.stat().st_size>5_000_000:large+=1;continue
        scan(p.read_bytes(),f"working:{name}")
    result={"path_flags":sorted(set(path_flags)),"candidate_findings":suspicious,
      "text_objects_scanned":text_count,"binary_objects_not_text_scanned":binary,"large_files_skipped":large,
      "working_candidate_files":len(candidates),"scope":"All reachable refs, tracked files and unignored reports/lr3; heuristic only; no raw matched values logged."}
    save_json(out,result)
    return result

def preflight(root,rep):
    need(sys.version_info[:3]==(3,11,9),"Expected Python 3.11.9")
    check_root(root)
    for p in ("docs/lab-03.md","docs/lr3-findings.csv","reports/lr3/test-origins.csv","reports/lr3/final-verification",
              "reports/lr3/bandit-final.json"):
        need(not (root/p).exists(),f"Existing output: {p}; preserve evidence")
    need(not git(root,"status","--porcelain","--","README.md","docs/ai-log.md","docs/traceability.csv"),
         "Review existing documentation edits before running")
    version=re.search(r"(?im)^bandit==([^\r\n]+)$",(rep/"environment-r0.txt").read_text(encoding="utf-8-sig"))
    need(version is not None and importlib.metadata.version("bandit")==version.group(1).strip(),
         "Bandit version differs from R0")
    return version.group(1).strip()

def update_trace(root,ids):
    source=root/"docs/traceability.csv"
    with source.open(encoding="utf-8-sig",newline="") as stream:
        reader=csv.DictReader(stream); fields=reader.fieldnames; rows=list(reader)
    index={r["Критерій приймання"]:r for r in rows if r["Критерій приймання"]}
    column="Тест pytest (фактичний або запланований)"
    for node in ids:
        for ac in NEW[node][1].split("; "):
            need(ac in index,f"Unknown AC {ac}")
            row=index[ac]
            row[column]+="; "+node
            row["Статус"]="Реалізовано; PASS (T1 на R0)"
    for row in rows:
        if row["ID вимоги"]=="ПІДСУМОК":
            row["Статус"]="T1: 407/407 PASS; 58/58 актуальних AC; не покриття коду"
    return csv_text(rows,fields)

def documents(root,rep,out,ids,rows,version,security,audit,final):
    # All assertions above concern the actual saved experimental evidence.
    final_time=final["pytest_seconds"]
    m1_time=read_json(rep/"fix-verification"/"pytest-m1-full-t1-summary.json")["time_seconds"]
    m3_time=read_json(rep/"fix-verification"/"pytest-m3-full-t1-summary.json")["time_seconds"]
    sec_count=len(security["checks"])
    flags=len(audit["path_flags"]);candidates=len(audit["candidate_findings"])
    security_result=("Шляхи БД/.env та кандидати за шаблонами не знайдено."
                     if not flags and not candidates else
                     f"Знайдено {flags} підозрілих шляхів і {candidates} збігів; потрібна ручна перевірка.")
    origin_rows=[]
    for node in ids["T1"]:
        if node in NEW:
            origin,ac,br,why=NEW[node]
        else:
            origin,ac,br,why="Успадковано з T0","","","Незмінний тест ЛР2."
        origin_rows.append({"pytest_nodeid":node,"origin":origin,"AC":ac,"BR":br,"oracle":why,"T1_on_R0":"PASS"})
    save_csv(rep/"test-origins.csv",origin_rows)
    findings=[
      {"джерело":"AI","версія":M["M1"],"твердження":"CLOSED помилково дозволяє OPEN; T10 має виявити дефект","статус":"підтверджено","доказ":"M1 T0/T1 2 failed; контроль 200/OPEN; fix 409/CLOSED; fix-verification/pytest-m1-before.txt"},
      {"джерело":"AI","версія":F["M1"],"твердження":"Відновлення CLOSED: set() усуває дефект без зміни тесту","статус":"підтверджено","доказ":"fix-verification/fix-m1.patch; pytest-m1-full-t1.txt; control-m1-fixed.json"},
      {"джерело":"AI","версія":M["M2"],"твердження":"Передчасний commit пріоритету порушує атомарність при 422","статус":"підтверджено","доказ":"control-M2.json: medium/1 → high/1; T1 2 failed"},
      {"джерело":"AI","версія":M["M3"],"твердження":"Інтерполяція title порушує SQL для O'Brien; T0 імовірно пропустить","статус":"підтверджено","доказ":"control-M3.json: 500; T0 400 passed; T1 1 failed"},
      {"джерело":"AI","версія":F["M3"],"твердження":"Відновлене зв'язування title зберігає допустимий апостроф","статус":"підтверджено","доказ":"fix-verification/fix-m3.patch; pytest-m3-full-t1.txt; control-m3-fixed.json"},
      {"джерело":"Bandit","версія":M["M3"],"твердження":"B608: SQL сформовано з інтерполяцією title; потенційний CWE-89","статус":"підтверджено","доказ":"bandit-m3.json, app/database.py:107, MEDIUM/MEDIUM; огляд diff, контроль 500"},
      {"джерело":"Bandit (межа висновку)","версія":M["M3"],"твердження":"Практична експлуатація SQL-ін'єкції","статус":"не перевірено","доказ":"Експлуатаційних запитів не виконували; B608 сам по собі цього не доводить."},
    ]
    (root/"docs/lr3-findings.csv").write_text(csv_text(findings),encoding="utf-8-sig")
    trace=update_trace(root,sorted(NEW))
    (root/"docs/traceability.csv").write_text(trace,encoding="utf-8-sig")
    report=f"""# Лабораторна робота №3

## Тестування, діагностика та виправлення дефектів

**Автор:** Танцур Ярослав Сергійович, ПЗПІ-23-8  
**Проєкт:** Mini Issue Tracker (Python 3.11.9, FastAPI, SQLite)  
**Формат:** індивідуальна робота, відкритий експеримент; гілка lab03-testing.

## 1. Мета і вихідні версії

Перевірити силу тестів ЛР2, доповнити їх на підставі контракту ЛР1, оцінити три контрольовані мутації, довести причину та результат виправлень M1 і M3. FR-01–FR-07 реалізовано; FR-08 відкладено до ЛР4.

- lab02-implemented / R0 / T0: `{R0}`.
- T1: `{T1}`; дерево tests/: `{TREE}`.
- T1 заморожено до мутацій; app/ і залежності на R0 та T1 ідентичні. Для кожного тесту — окрема БД через tmp_path. Python та версії залежностей: [environment-r0.txt](../reports/lr3/environment-r0.txt).

## 2. Доповнення тестів та оракули

T0 вже охоплював T02, T06, T07–T08, T10 і усі дев’ять пар статусів. Шість AI-випадків прийнято без змістовних змін після зіставлення з AC; сьомий студент підготував за допомогою AI. Усі 407 тестів T1 пройшли на R0. Слабких оракулів, які потребували змістовного виправлення шести прийнятих AI-випадків, студент не зафіксував. Успадковано 400 випадків; [реєстр походження всіх 407](../reports/lr3/test-origins.csv), [трасування](traceability.csv).

| Доповнення | Кількість | Контракт |
|---|---:|---|
| Атомарність PATCH, OPEN та IN_PROGRESS: priority=high, assignee_id=999 | 2 | AC-05-05, AC-07-03, AC-07-06, BR-17/20 |
| Save button та O'Brien: POST, GET, перезапуск | 2 | AC-01-02, AC-02-02, AC-07-01 |
| Опис/пріоритет та перепризначення в IN_PROGRESS | 2 | AC-03-02, AC-05-04, AC-05-02 |
| Власний сценарій: зняття виконавця в IN_PROGRESS та незмінність інших полів | 1 | AC-05-03, BR-09/11 |

Власний сценарій не є прямим оракулом AC-05-04: той критерій стосується *відсутнього* assignee_id, тоді як тут передано null. Первинна відповідь була збережена з порушенням процедури: t-ai-draft.txt спочатку був порожнім і відновлений після запуску тестів. Тому немає незалежного доказу незмінності первинної версії до першого прогону, хоча студент підтверджує прийняття шести AI-випадків без змін.

## 3. Метрики та контрольований експеримент

| Метрика (R0) | T0 | T1 |
|---|---:|---:|
| Пройдено / зібрано | 400/400 | 407/407 |
| Рядки app/ | 374/385 (97,14%) | 374/385 (97,14%) |
| Гілки app/ | 78/88 (88,64%) | 78/88 (88,64%) |
| Повний прогін без coverage, с | 37,765 | 35,816 |
| Виявлено мутацій | 1/3 | 3/3 |
| Mutation score | 33,33% | 100% |

Звіти: [T0 coverage](../reports/lr3/coverage-t0.json), [T1 coverage](../reports/lr3/coverage-t1.json), [матриця прогонів](../reports/lr3/mutation-matrix/mutation-matrix.csv), [час і коди прогонів](../reports/lr3/mutation-matrix/runs.csv), [MS](../reports/lr3/mutation-matrix/mutation-score.json). MS = виявлені / придатні × 100%; знаменник 3. Приріст 66,67 відсоткового пункту. Незмінне структурне покриття не означає однакову якість оракулів; один вимір часу не доводить прискорення.

Три незалежні worktree створено від R0; контрольні запити на кожній копії підтвердили одну задану поведінкову відмінність. Код і тести не змішувалися: T0/T1 переносилися окремо, хеші перевірено. Перший спосіб git archive дав Archive blob mismatch; замінено відновлення на git cat-file blob з перевіркою кожного Git blob. Помилка підготовки не зарахована як виявлення.

| Мутація (коміт) | T0 passed/failed | T1 passed/failed | Виявлено T0 → T1 |
|---|---:|---:|---|
| M1 `{M["M1"]}` | 398/2 | 405/2 | так → так |
| M2 `{M["M2"]}` | 400/0 | 405/2 | ні → так |
| M3 `{M["M3"]}` | 400/0 | 406/1 | ні → так |

[Хеші, патчі й контролі](../reports/lr3/mutation-hashes.csv); [матеріали шести прогонів](../reports/lr3/mutation-matrix/). T0 виявив M1 через T10; T1 додатково виявив M2 (два випадки атомарності) і M3 (випадок apostrophe-title).

## 4. Діагностика і перевірені виправлення

### M1 — заборонене повторне відкриття

FR-04/US-04, AC-04-06, AC-07-04, BR-06, T10. Симптом: тест `test_status_closed_reverse_rejected[OPEN]` отримав 200 замість 409, GET — OPEN замість CLOSED. Попередня гіпотеза студента сформульована за допомогою AI: неправильна множина переходів CLOSED. AI підтвердив причину за таблицею ALLOWED_STATUS_TRANSITIONS та контрактом. Skill tracker-slice v1 (зріз B, ручний режим чату) обмежив зміну файлом app/services.py: відновлено CLOSED: set(), без зміни тестів. Студент підтвердив патч і сам виконав перевірки; незалежного рев'ю не було.

Виправлений коміт `{F["M1"]}`, батько M1; той самий тест FAIL до → PASS після, повторний цільовий PASS; 407 passed ({m1_time:.2f} с), Ruff PASS. Контроль: 409 INVALID_STATUS_TRANSITION, GET — CLOSED, решта полів незмінна. [Diff](../reports/lr3/fix-verification/fix-m1.patch), [fail](../reports/lr3/fix-verification/pytest-m1-before.txt), [pass](../reports/lr3/fix-verification/pytest-m1-after.txt), [повний T1](../reports/lr3/fix-verification/pytest-m1-full-t1.txt), [контроль](../reports/lr3/fix-verification/control-m1-fixed.json), [Skill-план](../reports/lr3/fix-verification/skill-v1-m1-plan.json).

### M2 — часткове збереження відхиленого PATCH

FR-03/05/07, AC-05-05, AC-07-03/06, BR-17/20. Початково OPEN, priority=medium, assignee_id=1. PATCH: priority=high, assignee_id=999; 422 на обох версіях.

| Повторний GET | До PATCH | Після PATCH |
|---|---|---|
| R0 | medium, 1 | medium, 1 |
| M2 | medium, 1 | high, 1 |

[Контроль R0](../reports/lr3/control-r0-M2.json), [M2](../reports/lr3/control-M2.json). У M2 перед повною Pydantic-валідацією передчасно зафіксовано пріоритет в окремій транзакції; подальше 422 не відкочує вже завершений запис. M2 не виправляли за методичкою. Гарантія атомарності: валідувати всі поля до запису або виконувати зміни в єдиній транзакції з rollback.

### M3 — назва з апострофом

FR-01/02/07, AC-01-02, AC-02-02, AC-07-01. Симптом: `test_lr3_title_roundtrip_and_persistence[apostrophe-title]` отримав 500 замість 201; звичайна Save button зберігалася. Гіпотеза студента сформульована з AI: порушено зв'язування title в SQL. AI підтвердив за кодом insert_issue(): інтерполяція title порушує синтаксис для O'Brien. Мінімальний патч повернув placeholder та окремий параметр title; інші параметри не змінено.

Виправлений коміт `{F["M3"]}`, батько M3. Той самий тест FAIL → PASS, повторний PASS; 407 passed ({m3_time:.2f} с), Ruff PASS; обидва POST 201, GET повертає точні назви. [Diff](../reports/lr3/fix-verification/fix-m3.patch), [fail](../reports/lr3/fix-verification/pytest-m3-before.txt), [pass](../reports/lr3/fix-verification/pytest-m3-after.txt), [повний T1](../reports/lr3/fix-verification/pytest-m3-full-t1.txt), [контроль](../reports/lr3/fix-verification/control-m3-fixed.json).

Файли app/ в обох виправлених гілках ідентичні R0; зміни тестів, skip/xfail або послаблення валідації відсутні.

## 5. Безпека та перевірка висновків

Bandit {version}, однакові параметри -r app -f json; усі сканування без помилок.

| Версія | Знахідки |
|---|---|
| [R0](../reports/lr3/bandit-r0.json) | 0 |
| [M3](../reports/lr3/bandit-m3.json) | 1: B608, app/database.py:107, severity MEDIUM, confidence MEDIUM, CWE-89 |
| [M3-fixed](../reports/lr3/bandit-m3-fixed.json) | 0 |

B608 підтверджено оглядом інтерполяції title. Тест з апострофом доводить коректність конкретного запису/читання; огляд SQL — зв'язування параметрів; сканер — наявність або відсутність сигналу. Практична експлуатація SQL-ін'єкції не перевірялася, нуль знахідок не гарантує безпеки.

Додаткові локальні контролі: {sec_count}/{sec_count} PASS — 422 для задовгих, невідомих і недопустимих значень; повторний GET підтвердив незмінність даних; синтетична помилка SQLite повернула 500 без traceback і приватного тексту; author_id=1/2 приймаються без автентифікації, не доводячи особу. Автор невідомого ID відхилений без зміни коментарів. Робоча БД до/після перевірок незмінна (або відсутня в обох станах). [HTTP-контролі](../reports/lr3/final-verification/http-security.json), [ізоляція](../reports/lr3/final-verification/db-isolation.json).

Git-аудит усіх доступних refs, tracked-файлів і кандидатів reports/lr3: {security_result} Перевірка за шляхами, SQLite-сигнатурою та евристичними шаблонами секретів; бінарні зображення й великі файли не перевірено на текстові секрети. Сервіс навчальний, локальний, синтетичні дані; відсутність автентифікації/авторизації не є доведеною безпекою. Перед публікацією студент вручну переглядає diff та артефакти. [Git-аудит](../reports/lr3/final-verification/git-safety.json).

[Реєстр висновків AI і Bandit](lr3-findings.csv): підтверджені повідомлення мають доказ тестом або конкретним шляхом даних. Самостійне виявлення AI не оцінювалося: симптоми та контрольовані мутації були відомі. Хибні спрацювання не зафіксовані; неперевірена експлуатація не враховується як FP.

## 6. Висновок та підготовка до здавання

T1 посилив поведінкові оракули без зміни структурного покриття: MS з 33,33% до 100% на трьох придатних картках. Індивідуальний відкритий експеримент не має незалежного рецензента. Початкові гіпотези були AI-assisted; відновлення пустого t-ai-draft.txt після тестів — документоване відхилення процедури.

Локальна фінальна перевірка на незмінній реалізації R0 і T1: 407 passed ({final_time:.3f} с), Ruff PASS, Bandit без знахідок. [Логи](../reports/lr3/final-verification/). Експериментальні гілки та виправлення залишаються окремими; бізнес-логіку інтеграції не змінено. Фінальні commit, tag lab03-verified, повторний прогін на фінальному коміті та push — після рев'ю документації; тег ще не створено.
"""
    (root/"docs/lab-03.md").write_text(report,encoding="utf-8")
    journal=f"""

## 9. ЛР3 — тестування, діагностика, безпека

### AI-20 — Аналіз T0 та фіксація бази
- Запит: проаналізувати ЛР1/ЛР2, сформувати план, команди R0/T0.
- Прийнято: R0 `{R0}`, T0 400 passed; 37,765 с; Bandit 0.
- Перевірки виконав студент у PowerShell.

### AI-21 — Первинний пакет тестів
- Запит: до 8 додаткових випадків за AC, лише новий файл.
- Прийнято без змістовних правок 6 випадків (див. таблицю нижче); студент додав 1 сценарій за допомогою AI.
- Оракули звірено з контрактом. T1 `{T1}`, дерево `{TREE}`; 407 passed, 35,816 с; Ruff PASS.
- Відхилення процедури: t-ai-draft.txt був порожнім, відновлений після запуску. Незалежна фіксація первинної відповіді до запуску не доведена; не заявляємо протилежного. Доказ: reports/lr3/t-ai-draft.txt; усі походження: reports/lr3/test-origins.csv.

| pytest node ID | Походження/рішення | Оракул |
|---|---|---|
"""
    for node,(origin,ac,br,why) in NEW.items():
        journal+=f"| `{node}` | {origin} | {ac}; {br or '—'}: {why} |\n"
    journal+=f"""
Уточнення: власний тест прямо відповідає AC-05-03 і BR-09/11; AC-05-04 (відсутність assignee_id, а не null) перевіряється окремим AI-тестом.

### AI-22 — Контрольовані мутації
- Запит: незалежні worktree M1/M2/M3, контроль, патчі та хеші.
- Студент виконав локально; 6 контролів PASS. Відкритий експеримент, зміни відомі.
- Сценарій AI для матриці спочатку завершився Archive blob mismatch; студент замінив git archive на git cat-file blob із перевіркою хешів. Це збій підготовки, а не виявлена мутація.
- Фактична матриця: M1 398/2 і 405/2, M2 400/0 і 405/2, M3 400/0 і 406/1 (passed/failed). MS 33,33% → 100%.
- Артефакти: reports/lr3/mutation-hashes.csv, mutation-matrix/.

### AI-23 — M1, tracker-slice v1
- Режим: ручний чат за SKILL.md, references/slices.md, вимогами і контрактом, зріз B; FR-04, AC-04-06/AC-07-04, BR-06, T10.
- Гіпотеза студента за допомогою AI: неправильна множина CLOSED. AI звірив помилку 200 замість 409 із кодом.
- Прийнято після явного підтвердження: змінити тільки app/services.py (CLOSED: set()). Тести не скорочувалися і не змінювалися.
- Студент виконав fail → fix → pass, повторний тест, T1 407 passed, Ruff PASS; контроль 409 і CLOSED. Коміт `{F["M1"]}`. Незалежного рев'ю не було.

### AI-24 — M3/M2 та безпека
- M3: гіпотеза з AI про порушення параметризації title підтвердилася. Відновлено placeholder та параметр; коміт `{F["M3"]}`. T1 407 passed, Ruff PASS, POST 201/GET O'Brien; Bandit B608 зник.
- M2: частковий commit до повної валідації, 422 і GET high/1 замість medium/1. Пояснено транзакцію/валідацію, M2 не виправляли.
- Висновки: [реєстр](lr3-findings.csv); експлуатація SQL-ін'єкції не перевірялася.

### AI-25 — Підготовка матеріалів ЛР3
- AI підготував документацію й локальні контрольні команди, студент виконав їх і має перевірити зміст перед commit/tag/push.
- Відсутнє незалежне студентське рев'ю; самостійну діагностику AI без підказок не оцінено.
- [Звіт ЛР3](lab-03.md); попередні розділи журналу збережено.
"""
    ai=root/"docs/ai-log.md"
    with ai.open("a",encoding="utf-8") as stream:stream.write(journal)
    readme=root/"README.md"
    text=readme.read_text(encoding="utf-8-sig")
    marker="ЛР1 — специфікація; ЛР2 — реалізація FR-01–FR-07, зрізи A–D. FR-08 відкладено до ЛР4."
    if marker in text:
        text=text.replace(marker,marker+"\n\nЛР3 — перевірка тестів, контрольовані мутації, виправлення та аналіз безпеки.",1)
    # Keep the old quickstart and verification history as LR2 evidence.
    text=text.replace("За останніми перевірками: 400 passed", "За підсумками ЛР2: 400 passed",1)
    text+=f"""

## Лабораторна робота №3

- [Звіт ЛР3](docs/lab-03.md), [реєстр висновків AI/Bandit](docs/lr3-findings.csv), [походження тестів](reports/lr3/test-origins.csv), [матриця мутацій](reports/lr3/mutation-matrix/mutation-matrix.csv).
- R0 — lab02-implemented; T1 — `{T1}`. T0: 400/400; T1: 407/407. Рядки 97,14%, гілки 88,64%; MS 33,33% → 100% (3/3 картки).
- M1/M3 виправлено тільки в окремих експериментальних гілках. Інтеграційний код залишається R0, FR-08 не додано.
- Локальна фінальна перевірка: T1 PASS, Ruff PASS, Bandit 0 знахідок; [докази](reports/lr3/final-verification/).
- Локальний навчальний API без автентифікації; author_id — вибір запису з довідника, не доказ особи. Не використовувати дефектні гілки для розгортання.
- Для переходу до версії ЛР3 після отримання гілки: `git switch lab03-testing`. Тег lab03-verified створюється після рев'ю; команда з тегом lab02-implemented вище збережена для відтворення ЛР2.
"""
    readme.write_text(text,encoding="utf-8")

def main(root):
    rep=root/"reports"/"lr3"
    version=preflight(root,rep)
    ids,rows,controls,bandits=evidence(root,rep)
    out=rep/"final-verification";out.mkdir()
    before=snapshot_db(root)
    # Additional controls run before writing documentation. No new tracked tests.
    http_security(root,out/"http-security.json")
    with tempfile.TemporaryDirectory(prefix="lr3-final-pytest-") as tmp:
        junit=out/"pytest-final.xml"
        code,elapsed=run(root,[sys.executable,"-m","pytest","-q","--color=no",
                               "--maxfail=0","-p","no:cacheprovider",f"--basetemp={Path(tmp)/'db-tmp'}",
                               f"--junitxml={junit}"],out/"pytest-final.txt")
    cases=ET.parse(junit).getroot().findall(".//testcase") if junit.exists() else []
    passed=sum(not any(c.find(t) is not None for t in ("failure","error","skipped")) for c in cases)
    need(code==0 and len(cases)==passed==407,"Final pytest did not pass all 407 cases")
    rc,rt=run(root,[sys.executable,"-m","ruff","check","app","tests","--select","E4,E7,E9,F,I"],out/"ruff-final.txt")
    need(rc==0,"Final Ruff failed")
    bc,bt=run(root,[sys.executable,"-m","bandit","-r","app","-f","json","-o",str(rep/"bandit-final.json")],out/"bandit-final.txt")
    bandit=read_json(rep/"bandit-final.json")
    need(bc==0 and bandit["errors"]==[] and bandit["results"]==[],"Final Bandit needs review")
    same=before==snapshot_db(root)
    save_json(out/"db-isolation.json",{"commit":T1,"working_db_files_before":list(before),
       "working_db_files_after":list(snapshot_db(root)),"unchanged":same,
       "note":"Comparison uses SHA-256 in memory; no working database content copied."})
    need(same,"Working database changed")
    audit=git_safety(root,rep,out/"git-safety.json")
    final={"commit":T1,"tests_tree":TREE,"pytest_passed":passed,"pytest_exit":code,"pytest_seconds":elapsed,
           "ruff_exit":rc,"ruff_seconds":rt,"bandit_exit":bc,"bandit_seconds":bt,
           "bandit_version":version,"bandit_findings":0}
    save_json(out/"final-results.json",final)
    # The draft records actual heuristic findings rather than declaring absolute safety.
    documents(root,rep,out,ids,rows,version,read_json(out/"http-security.json"),audit,final)
    check_root(root)
    print("Documentation created; inspect Git diff and reports. No commit/tag/push was performed.")
    if audit["path_flags"] or audit["candidate_findings"]:
        print("REVIEW REQUIRED: inspect Git safety flags without exposing credential values.")
        return 2
    return 0

if __name__=="__main__":
    sys.stdout.reconfigure(errors="backslashreplace")
    sys.exit(main(Path(sys.argv[1]).resolve()))

'@
$HelperCode | Set-Content -LiteralPath $Helper -Encoding UTF8
& $Python $Helper $Root
$FinalExit = $LASTEXITCODE
Write-Host "Final preparation exit code: $FinalExit"
if ($FinalExit -eq 0) {
    Get-Content -LiteralPath (Join-Path $Reports "final-verification\final-results.json")
    & git -C $Root status --short
} elseif ($FinalExit -eq 2) {
    Write-Warning "Docs prepared with actual Git safety flags; review before any commit or push."
} else {
    throw "Verification stopped. Preserve saved reports and inspect the failing step."
}

