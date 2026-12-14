# Windows PowerShell 5.1 / PowerShell 7.
# Run from root of mini_issue_trackerlab on the frozen lab03-testing branch.
[CmdletBinding()]
param()
$ErrorActionPreference = "Stop"

$Root = (& git rev-parse --show-toplevel)
if ($LASTEXITCODE -ne 0 -or -not $Root) { throw "Run from the repo root." }
$Root = $Root.Trim()
$Python = Join-Path $Root ".venv\Scripts\python.exe"
$Reports = Join-Path $Root "reports\lr3"
$Helper = Join-Path $Reports "lr3_fix_helper.py"
$Output = Join-Path $Reports "fix-verification"

if (-not (Test-Path -LiteralPath $Python -PathType Leaf)) {
    throw "Existing .venv Python not found."
}
if (Test-Path -LiteralPath $Helper) { throw "Existing helper; preserve evidence." }
if (Test-Path -LiteralPath $Output) { throw "Existing verification; preserve evidence." }
Write-Host "tracker-slice v1 / slice B / FR-04 / AC-04-06 / T10"
Write-Host "M1 allowed file: app/services.py; restore CLOSED: set()"
Write-Host "M3 allowed file: app/database.py; restore title parameter binding"
Write-Host "Plan: reproduce target failure, create independent fix branch, review one-file diff,"
Write-Host "then target pass, full T1, repeat target, Ruff, separate controls; M3 Bandit before/after."
Write-Host "Frozen T1 will be copied via git cat-file into unique temporary test directories."
Write-Host "No mutation branches or integration tracked code/tests will be changed."
$Approval = Read-Host "Review proposed changes; type APPLY to approve both fixes"
if ($Approval -cne "APPLY") {
    Write-Host "Not approved. No changes or test runs were performed."
    return
}
$HelperCode = @'
import csv
import hashlib
import importlib.metadata
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET
from pathlib import Path

R0 = "2ec7434f5261057696cb43ff1b19cbba6c269253"
T1 = "7ba78e5eeea436264f4d9b219b56fd4c16ec75b7"
T1_TREE = "625ab8ca1cfff771641945589ffefc8553fe07e1"
MUTATIONS = {
    "M1": ("84b6f466222c53874ac10c8e8943ed706fea7bd1", "lab03-m1"),
    "M2": ("44c658341e9f03f5652c62d8fbc9b784a0cecc4f", "lab03-m2"),
    "M3": ("ae5237b04abb7bf5d10788d3d8a7b7c341074bb6", "lab03-m3"),
}
FIXES = {
    "M1": ("app/services.py", "tests/test_status.py::test_status_closed_reverse_rejected[OPEN]", r"assert\s+200\s*==\s*409"),
    "M3": ("app/database.py", "tests/test_lr3_ai.py::test_lr3_title_roundtrip_and_persistence[apostrophe-title]", r"assert\s+500\s*==\s*201"),
}

def require(condition, message):
    if not condition:
        raise RuntimeError(message)

def git(root, *args, binary=False):
    result = subprocess.run(["git", "-C", str(root), *args],
                            capture_output=True, check=True).stdout
    return result if binary else result.decode("utf-8").strip()

def write_json(path, data):
    path.write_text(json.dumps(data, ensure_ascii=True, indent=2) + "\n", encoding="utf-8")

def read_json(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))

def write_csv(path, rows):
    with path.open("w", encoding="utf-8-sig", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)

def clean(root):
    require(not git(root, "status", "--porcelain", "--untracked-files=all",
                    "--", "app", "tests", "requirements-lock.txt"),
            f"Dirty code, tests or lock: {root}")
    require(not (root / "data" / "tracker.db").exists(), f"Default SQLite DB exists: {root}")

def check_main(root):
    require(git(root, "branch", "--show-current") == "lab03-testing", "Wrong integration branch")
    require(git(root, "rev-parse", "HEAD") == T1, "Wrong integration HEAD")
    require(git(root, "rev-parse", "HEAD:tests") == T1_TREE, "Frozen T1 tree mismatch")
    require(not git(root, "diff", "--name-only", R0, T1, "--", "app", "requirements-lock.txt"),
            "T1 application differs from R0")
    require(not git(root, "status", "--porcelain", "--untracked-files=all",
                    "--", "app", "tests", "requirements-lock.txt"),
            "Integration application/tests/lock dirty")

def check_mutation(work, name, t0_tree):
    sha, branch = MUTATIONS[name]
    require(git(work, "branch", "--show-current") == branch, f"{name}: wrong branch")
    require(git(work, "rev-list", "--parents", "-n", "1", "HEAD").split() == [sha, R0],
            f"{name}: wrong commit or parent")
    require(git(work, "rev-parse", "HEAD:tests") == t0_tree, f"{name}: T0 tree mismatch")
    clean(work)

def blob_hash(data):
    return hashlib.sha1(b"blob " + str(len(data)).encode("ascii") + b"\0" + data).hexdigest()

def test_blobs(root):
    result = {}
    for item in git(root, "ls-tree", "-r", "-z", T1, "--", "tests", binary=True).split(b"\0"):
        if not item:
            continue
        meta, name = item.split(b"\t", 1)
        mode, kind, blob = meta.decode("ascii").split()
        path = name.decode("utf-8")
        require(kind == "blob" and mode in {"100644", "100755"}
                and path.startswith("tests/") and ".." not in Path(path).parts,
                f"Unexpected test member: {path}")
        result[path] = blob
    require("tests/conftest.py" in result, "T1 conftest missing")
    return result

def stage_tests(root, stage, files):
    # Read exact object bytes: git archive can alter blob content via attributes.
    for name, blob in files.items():
        raw = git(root, "cat-file", "blob", blob, binary=True)
        require(blob_hash(raw) == blob, f"Blob mismatch: {name}")
        path = stage / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(raw)
    verify_tests(stage, files)

def verify_tests(stage, files):
    actual = {p.relative_to(stage).as_posix() for p in (stage / "tests").rglob("*") if p.is_file()}
    require(actual == set(files), "Frozen staged test file list changed")
    for name, blob in files.items():
        require(blob_hash((stage / name).read_bytes()) == blob, f"Test changed: {name}")

def run_logged(args, cwd, log, extra_env=None):
    env = dict(os.environ)
    env.pop("PYTEST_ADDOPTS", None)
    env.pop("PYTEST_PLUGINS", None)
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    env["PYTHONIOENCODING"] = "utf-8"
    if extra_env:
        env.update(extra_env)
    start = time.perf_counter()
    with log.open("w", encoding="utf-8", newline="\n") as stream:
        stream.write("Command: " + subprocess.list2cmdline(args) + "\n")
        stream.flush()
        with subprocess.Popen(args, cwd=cwd, env=env, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, encoding="utf-8",
                              errors="replace", bufsize=1) as proc:
            for line in proc.stdout:
                stream.write(line)
                stream.flush()
                print(line, end="", flush=True)
            code = proc.wait()
        duration = round(time.perf_counter() - start, 3)
        stream.write(f"\nexit_code={code}; elapsed_seconds={duration}\n")
    return code, duration

def pytest_run(root, work, output, name, phase, files, full=False, expect_fail=False):
    sha = git(work, "rev-parse", "HEAD")
    app_tree = git(work, "rev-parse", "HEAD:app")
    clean(work)
    stem = f"{name.lower()}-{phase}"
    log = output / f"pytest-{stem}.txt"
    junit = output / f"pytest-{stem}.xml"
    with tempfile.TemporaryDirectory(prefix=f"lr3-{stem}-") as temp:
        stage = Path(temp).resolve()
        stage_tests(root, stage, files)
        target = FIXES[name][1]
        file, node = target.split("::", 1)
        selection = str(stage / "tests") if full else str(stage / file) + "::" + node
        command = [sys.executable, "-m", "pytest", "-q", "-ra", "--tb=long",
                   "--color=no", "--maxfail=0", "-p", "no:cacheprovider", "-o", "addopts=",
                   f"--rootdir={stage}", f"--basetemp={stage / 'db-tmp'}",
                   f"--junitxml={junit}", selection]
        code, duration = run_logged(command, work, log, {"PYTHONPATH": str(work)})
        verify_tests(stage, files)
    clean(work)
    require(git(work, "rev-parse", "HEAD") == sha
            and git(work, "rev-parse", "HEAD:app") == app_tree, "App changed during pytest")
    cases = ET.parse(junit).getroot().findall(".//testcase") if junit.exists() else []
    failures = [c for c in cases if c.find("failure") is not None]
    errors = [c for c in cases if c.find("error") is not None]
    skipped = [c for c in cases if c.find("skipped") is not None]
    passed = len(cases) - len(failures) - len(errors) - len(skipped)
    expected_count = 407 if full else 1
    valid = len(cases) == expected_count and not errors and not skipped
    failure_text = "\n".join("".join(c.find("failure").itertext()) for c in failures)
    if expect_fail:
        valid = valid and code == 1 and len(failures) == 1 and bool(
            re.search(FIXES[name][2], failure_text))
    else:
        valid = valid and code == 0 and passed == expected_count and not failures
    meta = {
        "mutation": name, "phase": phase, "code_commit": sha, "app_tree": app_tree,
        "tests_commit": T1, "tests_tree": T1_TREE, "selection": "full T1" if full else target,
        "collected": len(cases), "passed": passed, "failed": len(failures),
        "errors": len(errors), "skipped": len(skipped), "exit_code": code,
        "time_seconds": duration, "expected": "FAIL" if expect_fail else "PASS",
        "verified": bool(valid), "failed_testcases": [c.attrib for c in failures],
        "failure_text": failure_text,
    }
    write_json(output / f"pytest-{stem}-summary.json", meta)
    require(valid, f"{name} {phase}: unexpected outcome; see {log}")
    return meta

def ruff_run(root, work, output, name, files):
    with tempfile.TemporaryDirectory(prefix=f"lr3-{name.lower()}-ruff-") as temp:
        stage = Path(temp).resolve()
        stage_tests(root, stage, files)
        code, duration = run_logged(
            [sys.executable, "-m", "ruff", "check", "app", str(stage / "tests"),
             "--select", "E4,E7,E9,F,I"], work, output / f"ruff-{name.lower()}-fixed.txt")
        verify_tests(stage, files)
    write_json(output / f"ruff-{name.lower()}-fixed-summary.json", {
        "code_commit": git(work, "rev-parse", "HEAD"), "tests_commit": T1,
        "tests_tree": T1_TREE, "exit_code": code, "time_seconds": duration,
    })
    require(code == 0, f"{name}: Ruff failed")

def bandit_run(work, reports, output, label, expected_version):
    report = reports / f"bandit-{label}.json"
    log = output / f"bandit-{label}-output.txt"
    version = importlib.metadata.version("bandit")
    require(version == expected_version, "Bandit version differs from R0")
    code, duration = run_logged([sys.executable, "-m", "bandit", "-r", "app",
                                 "-f", "json", "-o", str(report)], work, log)
    data = read_json(report) if report.exists() else {}
    meta = {"code_commit": git(work, "rev-parse", "HEAD"), "bandit_version": version,
            "parameters": "-r app -f json", "report": report.name,
            "exit_code": code, "time_seconds": duration,
            "findings": len(data.get("results", [])), "errors": data.get("errors"),
            "rules": [r.get("test_id") for r in data.get("results", [])]}
    write_json(output / f"bandit-{label}-summary.json", meta)
    require(code in (0, 1) and "results" in data and data.get("errors") == []
            and (code == 1) == bool(data["results"]),
            f"Bandit {label} did not complete normally; see {log}")
    return meta

def control(work, name, output, commit):
    # No modification of T1: a separate control scenario in an isolated SQLite DB.
    sys.path.insert(0, str(work))
    from fastapi.testclient import TestClient
    from app.main import create_app
    import app
    require(Path(app.__file__).resolve().parent == (work / "app").resolve(),
            "Wrong application imported in control")
    report = {"mutation": name, "version": f"{name}-fixed", "commit": commit, "events": []}
    try:
        with tempfile.TemporaryDirectory(prefix=f"lr3-{name.lower()}-fixed-control-") as tmp:
            with TestClient(create_app(Path(tmp) / "control.db")) as client:
                def send(method, path, body=None):
                    response = client.request(method, path, **({"json": body} if body is not None else {}))
                    data = response.json()
                    report["events"].append({"method": method, "path": path, "request": body,
                                             "status": response.status_code, "response": data})
                    return response.status_code, data
                if name == "M1":
                    code, issue = send("POST", "/issues", {"title": "Status control"})
                    require(code == 201, "Create failed")
                    path = f"/issues/{issue['id']}"
                    code, closed = send("PATCH", path + "/status", {"status": "CLOSED"})
                    require(code == 200 and closed["status"] == "CLOSED", "Close failed")
                    code, error = send("PATCH", path + "/status", {"status": "OPEN"})
                    require(code == 409 and error["error"]["code"] == "INVALID_STATUS_TRANSITION",
                            "Expected 409 after fix")
                    require(send("GET", path) == (200, closed), "CLOSED issue changed after rejection")
                else:
                    for title in ("Save button", "O'Brien"):
                        code, issue = send("POST", "/issues", {"title": title})
                        require(code == 201 and issue["title"] == title, "Creation/title failed")
                        require(send("GET", f"/issues/{issue['id']}") == (200, issue),
                                "Title roundtrip failed")
        report["result"] = "PASS"
    except Exception as exc:
        report["result"] = "FAIL"
        report["error"] = f"{type(exc).__name__}: {exc}"
    write_json(output, report)
    require(report["result"] == "PASS", f"{name}: fixed control failed")
    print(f"{name}-fixed control: PASS")

def verify_original_patch(root, name, sha):
    file = FIXES[name][0]
    require(git(root, "diff", "--name-only", R0, sha).splitlines() == [file],
            f"{name}: unexpected mutated files")
    original = git(root, "show", f"{R0}:{file}", binary=True)
    actual = git(root, "show", f"{sha}:{file}", binary=True)
    if name == "M1":
        old, new = b'    "CLOSED": set(),', b'    "CLOSED": {"OPEN"},'
        require(original.count(old) == 1 and original.replace(old, new, 1) == actual,
                "M1 does not match original known mutation")
    else:
        old = b'        cursor = connection.execute(\n            """\n            INSERT INTO issues ('
        new = b'        cursor = connection.execute(\n            f"""\n            INSERT INTO issues ('
        old_values = b'            VALUES (?, ?, ?, ?, NULL, ?)\n            """,\n            (\n                title,\n'
        new_values = b"            VALUES ('{title}', ?, ?, ?, NULL, ?)\n            \"\"\",\n            (\n"
        require(original.count(old) == original.count(old_values) == 1
                and original.replace(old, new, 1).replace(old_values, new_values, 1) == actual,
                "M3 does not match original known mutation")

def main(root):
    require(sys.version_info[:3] == (3, 11, 9), "Use existing Python 3.11.9")
    check_main(root)
    t0_tree = git(root, "rev-parse", f"{R0}:tests")
    r0_app = git(root, "rev-parse", f"{R0}:app")
    reports = root / "reports" / "lr3"
    with (reports / "mutation-hashes.csv").open(encoding="utf-8-sig", newline="") as stream:
        entries = {row["Mutation"]: row for row in csv.DictReader(stream)}
    require(set(entries) == set(MUTATIONS), "Unexpected mutation manifest")
    worktrees = {}
    for name, (sha, branch) in MUTATIONS.items():
        require(entries[name]["Commit"] == sha and entries[name]["Parent"] == R0,
                f"{name}: manifest mismatch")
        work = Path(entries[name]["Worktree"]).resolve()
        check_mutation(work, name, t0_tree)
        worktrees[name] = work
        if name in FIXES:
            verify_original_patch(root, name, sha)
    with (reports / "environment-r0.txt").open(encoding="utf-8-sig") as stream:
        match = re.search(r"(?im)^bandit==([^\r\n]+)$", stream.read())
    require(match is not None, "Could not determine Bandit version used for R0")
    expected_version = match.group(1).strip()
    require(importlib.metadata.version("bandit") == expected_version,
            f"Bandit must match R0 version {expected_version}")
    r0_report = read_json(reports / "bandit-r0.json")
    require("results" in r0_report and r0_report.get("errors") == [],
            "R0 Bandit report incomplete")
    output = reports / "fix-verification"
    require(not output.exists(), "Existing fix-verification directory")
    for label in ("m3", "m3-fixed"):
        require(not (reports / f"bandit-{label}.json").exists(), "Existing Bandit evidence")
    targets = {}
    for name in FIXES:
        branch = f"lab03-{name.lower()}-fixed"
        work = worktrees[name].parent / f"{name}-fixed"
        require(not work.exists(), f"Existing worktree: {work}")
        probe = subprocess.run(["git", "-C", str(root), "show-ref", "--verify", "--quiet",
                                f"refs/heads/{branch}"]).returncode
        require(probe == 1, f"Branch already exists or Git error: {branch}")
        targets[name] = (branch, work)
    output.mkdir()
    write_json(output / "skill-v1-m1-plan.json", {
        "mode": "chat, student applies reviewed patch and runs local checks",
        "skill": "tracker-slice v1", "source_commit": R0, "slice": "B",
        "skill_blob": git(root, "rev-parse", f"{R0}:.agents/skills/tracker-slice/SKILL.md"),
        "slices_blob": git(root, "rev-parse", f"{R0}:.agents/skills/tracker-slice/references/slices.md"),
        "requirements": ["FR-04", "US-04", "AC-04-06", "AC-07-04", "BR-06", "T10"],
        "allowed_changes": ["app/services.py"],
        "frozen_test": FIXES["M1"][1], "tests_commit": T1, "tests_tree": T1_TREE,
        "student_hypothesis": "AI-assisted hypothesis: wrong allowed transitions from CLOSED",
        "approval": "Student confirmed APPLY at interactive PowerShell prompt",
        "plan": ["reproduce frozen target failure", "restore CLOSED: set() in derived branch",
                 "review one-file diff", "run frozen target, full T1, repeat target and Ruff"],
    })
    files = test_blobs(root)
    write_json(output / "frozen-t1-blobs.json", {"T1": T1, "tree": T1_TREE, "files": files})
    write_json(output / "bandit-r0-reference.json", {
        "code_commit": R0, "version": expected_version, "report": "bandit-r0.json",
        "parameters": "-r app -f json", "findings": len(r0_report["results"]),
    })
    patch_rows = []
    for name, (file, node, pattern) in FIXES.items():
        sha = MUTATIONS[name][0]
        original = worktrees[name]
        print(f"\n=== {name}: fail before fix ===", flush=True)
        pytest_run(root, original, output, name, "before", files, expect_fail=True)
        if name == "M3":
            bandit_run(original, reports, output, "m3", expected_version)
        branch, work = targets[name]
        git(root, "worktree", "add", "-b", branch, str(work), sha)
        require(git(work, "rev-parse", "HEAD") == sha, "New branch not based on mutation")
        # Exactly undo the one verified changed file, not the experiment branch or tests.
        git(work, "restore", f"--source={R0}", "--worktree", "--", file)
        require(git(work, "diff", "--name-only").splitlines() == [file], "Unexpected patch scope")
        git(work, "diff", "--check")
        git(work, "add", "--", file)
        require(git(work, "diff", "--cached", "--name-only").splitlines() == [file],
                "Unexpected staged files")
        git(work, "commit", "-m", f"fix(lr3): repair {name} contract violation")
        fixed = git(work, "rev-parse", "HEAD")
        require(git(work, "rev-list", "--parents", "-n", "1", "HEAD").split() == [fixed, sha],
                "Wrong fix parent")
        require(git(work, "rev-parse", "HEAD:tests") == t0_tree, "Committed T0 changed")
        require(git(work, "rev-parse", "HEAD:app") == r0_app, "Fixed app tree does not match R0")
        require(not git(work, "diff", "--name-only", R0, fixed), "Unexpected change beyond undoing mutation")
        clean(work)
        patch = output / f"fix-{name.lower()}.patch"
        git(work, "diff", "--binary", f"--output={patch}", sha, fixed, "--", file)
        patch_rows.append({"mutation": name, "before_commit": sha, "fixed_commit": fixed,
                           "parent": sha, "fix_branch": branch, "changed_file": file,
                           "tests_commit": T1, "tests_tree": T1_TREE,
                           "app_tree": r0_app, "diff": patch.name, "worktree": str(work)})
        write_csv(output / "fix-hashes.csv", patch_rows)
        print(f"=== {name}: verify fix {fixed} ===", flush=True)
        pytest_run(root, work, output, name, "after", files)
        pytest_run(root, work, output, name, "full-t1", files, full=True)
        pytest_run(root, work, output, name, "target-repeat", files)
        ruff_run(root, work, output, name, files)
        run_logged_control = [sys.executable, str(Path(__file__).resolve()), "control",
                              str(work), name, str(output / f"control-{name.lower()}-fixed.json"), fixed]
        code, _ = run_logged(run_logged_control, work, output / f"control-{name.lower()}-fixed.txt")
        require(code == 0, f"{name}: fixed control failed")
        if name == "M3":
            bandit_run(work, reports, output, "m3-fixed", expected_version)
        clean(work)
        check_mutation(original, name, t0_tree)
    check_main(root)
    for name, original in worktrees.items():
        check_mutation(original, name, t0_tree)
    print("All targeted fail/fix/pass, full T1, repeat target, Ruff, controls and Bandit scans completed.",
          flush=True)
    print("Original mutation worktrees and integration branch remained unchanged.", flush=True)

if __name__ == "__main__":
    sys.stdout.reconfigure(errors="backslashreplace")
    if sys.argv[1] == "control":
        control(Path(sys.argv[2]).resolve(), sys.argv[3], Path(sys.argv[4]).resolve(), sys.argv[5])
    else:
        main(Path(sys.argv[1]).resolve())

'@
$HelperCode | Set-Content -LiteralPath $Helper -Encoding UTF8
& $Python $Helper $Root
$FixExit = $LASTEXITCODE
Write-Host "Fix verification runner exit code: $FixExit"
if ($FixExit -ne 0) {
    throw "Verification stopped. Preserve current worktrees/reports; inspect the failure."
}
Import-Csv -LiteralPath (Join-Path $Output "fix-hashes.csv") |
    Format-Table mutation, before_commit, fixed_commit, fix_branch -AutoSize
