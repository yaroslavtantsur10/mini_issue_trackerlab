# Windows PowerShell 5.1 / PowerShell 7.
# Run in the existing Mini Issue Tracker repository, on lab03-testing.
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
$Helper = Join-Path $Reports "lr3_matrix_helper.py"
$Output = Join-Path $Reports "mutation-matrix"
if (-not (Test-Path -LiteralPath $Python -PathType Leaf)) {
    throw "Existing .venv Python not found."
}
if (-not (Test-Path -LiteralPath (Join-Path $Reports "mutation-hashes.csv") -PathType Leaf)) {
    throw "Missing mutation-hashes.csv. Complete preparation first."
}
if (Test-Path -LiteralPath $Helper) {
    throw "Existing matrix helper. Do not overwrite previous evidence."
}
if (Test-Path -LiteralPath $Output) {
    throw "Existing matrix reports. Do not overwrite previous evidence."
}
$HelperCode = @'
import csv
import hashlib
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path

R0 = "2ec7434f5261057696cb43ff1b19cbba6c269253"
T1 = "7ba78e5eeea436264f4d9b219b56fd4c16ec75b7"
T1_TREE = "625ab8ca1cfff771641945589ffefc8553fe07e1"
MUTATIONS = {
    "M1": ("84b6f466222c53874ac10c8e8943ed706fea7bd1", "lab03-m1"),
    "M2": ("44c658341e9f03f5652c62d8fbc9b784a0cecc4f", "lab03-m2"),
    "M3": ("ae5237b04abb7bf5d10788d3d8a7b7c341074bb6", "lab03-m3"),
}
SETS = {"T0": (R0, 400), "T1": (T1, 407)}

def require(condition, message):
    if not condition:
        raise RuntimeError(message)

def git(root, *args, binary=False):
    result = subprocess.run(
        ["git", "-C", str(root), *args], capture_output=True, check=True
    ).stdout
    return result if binary else result.decode("utf-8").strip()

def save_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=True, indent=2) + "\n",
                    encoding="utf-8")

def load_json(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))

def save_csv(path, rows):
    with path.open("w", encoding="utf-8-sig", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)

def common_git_dir(root):
    value = Path(git(root, "rev-parse", "--git-common-dir"))
    return (value if value.is_absolute() else root / value).resolve()

def check_worktree(root, work, mutation, tests_tree):
    sha, branch = MUTATIONS[mutation]
    require(work.resolve() == Path(git(work, "rev-parse", "--show-toplevel")).resolve(),
            f"{mutation}: wrong worktree root")
    require(common_git_dir(work) == common_git_dir(root),
            f"{mutation}: different Git repository")
    require(git(work, "branch", "--show-current") == branch, f"{mutation}: wrong branch")
    require(git(work, "rev-parse", "HEAD") == sha, f"{mutation}: wrong HEAD")
    require(git(work, "rev-list", "--parents", "-n", "1", "HEAD").split() == [sha, R0],
            f"{mutation}: not an independent child of R0")
    require(git(work, "rev-parse", "HEAD:tests") == tests_tree,
            f"{mutation}: original tests tree changed")
    require(not git(work, "status", "--porcelain", "--untracked-files=all",
                    "--", "app", "tests", "requirements-lock.txt"),
            f"{mutation}: dirty application/tests/lock")
    app_tree = git(work, "rev-parse", "HEAD:app")
    require(app_tree == git(root, "rev-parse", f"{sha}:app"),
            f"{mutation}: wrong application tree")
    require(not (work / "data" / "tracker.db").exists(),
            f"{mutation}: default database exists; inspect before proceeding")
    return app_tree

def check_integration(root):
    require(git(root, "branch", "--show-current") == "lab03-testing",
            "Run from lab03-testing")
    require(git(root, "rev-parse", "HEAD") == T1, "Integration HEAD must be frozen T1")
    require(git(root, "rev-parse", "HEAD:tests") == T1_TREE, "Integration T1 tree changed")
    require(not git(root, "diff", "--name-only", R0, T1, "--", "app", "requirements-lock.txt"),
            "Application or lock differs between R0 and T1")
    require(not git(root, "status", "--porcelain", "--untracked-files=all",
                    "--", "app", "tests", "requirements-lock.txt"),
            "Integration application/tests/lock dirty")

def blob_hash(data):
    return hashlib.sha1(b"blob " + str(len(data)).encode("ascii") + b"\0" + data).hexdigest()

def frozen_files(root, commit):
    result = {}
    for item in git(root, "ls-tree", "-r", "-z", commit, "--", "tests", binary=True).split(b"\0"):
        if not item:
            continue
        meta, name = item.split(b"\t", 1)
        mode, kind, blob = meta.decode("ascii").split()
        path = name.decode("utf-8")
        require(kind == "blob" and mode in {"100644", "100755"}
                and path.startswith("tests/") and ".." not in Path(path).parts,
                f"Unexpected tests tree member: {path}")
        result[path] = blob
    require("tests/conftest.py" in result, "Missing frozen conftest.py")
    return result

def verify_stage(stage, files):
    actual = {p.relative_to(stage).as_posix() for p in (stage / "tests").rglob("*")
              if p.is_file()}
    require(actual == set(files), "Staged tests file list differs from frozen commit")
    for path, expected in files.items():
        require(blob_hash((stage / path).read_bytes()) == expected,
                f"Frozen file hash mismatch: {path}")

def stage_tests(root, commit, stage):
    files = frozen_files(root, commit)
    data = git(root, "archive", "--format=zip", commit, "tests", binary=True)
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        names = {p.filename for p in archive.infolist() if not p.is_dir()}
        require(names == set(files), "git archive file list differs from Git tree")
        for name, blob in files.items():
            raw = archive.read(name)
            require(blob_hash(raw) == blob, f"Archive blob mismatch: {name}")
            target = stage / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(raw)
    verify_stage(stage, files)
    return files

class Recorder:
    def __init__(self):
        self.collected = []
        self.collection_errors = []
        self.reports = []

    def pytest_collection_finish(self, session):
        self.collected = [item.nodeid for item in session.items]

    def pytest_collectreport(self, report):
        if report.failed:
            self.collection_errors.append({"nodeid": report.nodeid,
                                           "longrepr": str(report.longrepr)})

    def pytest_runtest_logreport(self, report):
        self.reports.append({
            "nodeid": report.nodeid, "phase": report.when,
            "outcome": report.outcome, "duration": report.duration,
            "wasxfail": getattr(report, "wasxfail", None),
            "longrepr": str(report.longrepr) if report.failed or report.skipped else "",
        })

def worker(work, stage, junit, result_path):
    import pytest
    sys.path.insert(0, str(work))
    import app
    require(Path(app.__file__).resolve().parent == (work / "app").resolve(),
            "Imported app does not belong to the mutation worktree")
    recorder = Recorder()
    options = [
        "-q", "-ra", "--tb=long", "--color=no", "--maxfail=0",
        "-p", "no:cacheprovider", "-o", "addopts=",
        f"--rootdir={stage}", f"--basetemp={stage / 'db-tmp'}",
        f"--junitxml={junit}", str(stage / "tests"),
    ]
    code = 3
    exception = None
    try:
        code = int(pytest.main(options, plugins=[recorder]))
    except Exception as exc:
        exception = f"{type(exc).__name__}: {exc}"
        raise
    finally:
        save_json(result_path, {
            "pytest_exit_code": code, "pytest_version": pytest.__version__,
            "app_import": str(Path(app.__file__).resolve()), "options": options,
            "exception": exception, "collected_nodeids": recorder.collected,
            "collection_errors": recorder.collection_errors, "reports": recorder.reports,
        })
    return code

ORACLES = {
    "M1": (
        "test_status.py::test_status_closed_reverse_rejected[OPEN]",
        r"assert\s+200\s*==\s*409",
    ),
    "M2": (
        "test_lr3_ai.py::test_lr3_invalid_assignee_patch_is_atomic[",
        r"""assert\s+['"]high['"]\s*==\s*['"]medium['"]""",
    ),
    "M3": (
        "test_lr3_ai.py::test_lr3_title_roundtrip_and_persistence[apostrophe-title]",
        r"assert\s+500\s*==\s*201",
    ),
}

def classify(mutation, expected_count, exit_code, data):
    collected = data.get("collected_nodeids", [])
    reports = data.get("reports", [])
    calls = [r for r in reports if r["phase"] == "call"]
    passed = [r for r in calls if r["outcome"] == "passed"]
    failed = [r for r in calls if r["outcome"] == "failed"]
    noncall_failures = [r for r in reports if r["phase"] != "call" and r["outcome"] == "failed"]
    skips = [r for r in reports if r["outcome"] == "skipped" or r.get("wasxfail")]
    valid = (
        exit_code in (0, 1) and data.get("pytest_exit_code") == exit_code
        and not data.get("exception") and not data.get("collection_errors")
        and len(collected) == expected_count and len(set(collected)) == expected_count
        and len(calls) == expected_count
        and sorted(r["nodeid"] for r in calls) == sorted(collected)
        and len(passed) + len(failed) == expected_count
        and not noncall_failures and not skips
        and ((exit_code == 0 and not failed) or (exit_code == 1 and bool(failed)))
    )
    target, pattern = ORACLES[mutation]
    matching = [r for r in failed if target in r["nodeid"]
                and re.search(pattern, r["longrepr"])]
    if not valid:
        outcome = "INVALID_RUN"
    elif exit_code == 0:
        outcome = "SURVIVED"
    elif matching:
        outcome = "DETECTED"
    else:
        outcome = "REVIEW_REQUIRED"
    return outcome, collected, passed, failed, matching, noncall_failures, skips

def run_one(root, work, mutation, suite, source, expected_count, tests_tree, output):
    sha = MUTATIONS[mutation][0]
    app_tree = check_worktree(root, work, mutation, tests_tree)
    suite_tree = git(root, "rev-parse", f"{source}:tests")
    stem = f"{mutation.lower()}-{suite.lower()}"
    log_path = output / f"pytest-{stem}.log"
    result_path = output / f"pytest-{stem}-results.json"
    junit = output / f"pytest-{stem}-junit.xml"
    print(f"\n=== {mutation} / {suite} ({expected_count} cases) ===", flush=True)
    with tempfile.TemporaryDirectory(prefix=f"lr3-{stem}-") as temp:
        stage = Path(temp).resolve()
        files = stage_tests(root, source, stage)
        save_json(output / f"pytest-{stem}-test-blobs.json", {
            "code_commit": sha, "app_tree": app_tree,
            "tests_commit": source, "tests_tree": suite_tree, "files": files,
        })
        env = dict(os.environ)
        env.pop("PYTEST_ADDOPTS", None)
        env.pop("PYTEST_PLUGINS", None)
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        command = [sys.executable, str(Path(__file__).resolve()), "worker",
                   str(work), str(stage), str(junit), str(result_path)]
        start = time.perf_counter()
        with log_path.open("w", encoding="utf-8", newline="\n") as log:
            log.write(f"mutation={mutation}; code={sha}; app_tree={app_tree}\n"
                      f"suite={suite}; tests_commit={source}; tests_tree={suite_tree}\n"
                      f"unique_basetemp={stage / 'db-tmp'}\n")
            log.flush()
            with subprocess.Popen(command, cwd=work, env=env, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, text=True,
                                  encoding="utf-8", errors="replace", bufsize=1) as proc:
                for line in proc.stdout:
                    log.write(line)
                    log.flush()
                    print(line, end="", flush=True)
                exit_code = proc.wait()
            elapsed = round(time.perf_counter() - start, 3)
            log.write(f"\npytest_exit_code={exit_code}; elapsed_seconds={elapsed}\n")
        # Frozen bytes must not have been edited during the run.
        verify_stage(stage, files)
        require(check_worktree(root, work, mutation, tests_tree) == app_tree,
                "Application modified during test run")
    data = load_json(result_path) if result_path.exists() else {}
    status, collected, passed, failed, matching, noncall, skipped = classify(
        mutation, expected_count, exit_code, data)
    all_failed = [r for r in data.get("reports", []) if r["outcome"] == "failed"]
    lines = []
    for report in all_failed:
        lines.append(f"{report['nodeid']} [{report['phase']}]\n{report['longrepr']}\n")
    for report in data.get("collection_errors", []):
        lines.append(f"{report['nodeid']} [collection]\n{report['longrepr']}\n")
    (output / f"pytest-{stem}-failures.txt").write_text(
        "\n".join(lines) if lines else "No recorded failures. See log for exit code.\n",
        encoding="utf-8")
    row = {
        "mutation": mutation, "suite": suite, "code_commit": sha, "app_tree": app_tree,
        "tests_commit": source, "tests_tree": suite_tree, "expected_collected": expected_count,
        "collected": len(collected), "passed": len(passed), "failed": len(failed),
        "noncall_errors": len(noncall), "collection_errors": len(data.get("collection_errors", [])),
        "skipped_or_xfail_reports": len(skipped), "exit_code": exit_code,
        "time_seconds": elapsed, "outcome": status,
        "failed_nodeids": " | ".join(r["nodeid"] for r in all_failed),
        "matched_oracles": " | ".join(r["nodeid"] for r in matching),
        "log": log_path.name,
    }
    save_json(output / f"pytest-{stem}-summary.json", row)
    print(f"{mutation}/{suite}: {status}; exit={exit_code}; elapsed={elapsed}s", flush=True)
    return row

def summarize(output, rows):
    save_csv(output / "runs.csv", rows)
    matrix = []
    for card in MUTATIONS:
        line = {"mutation": card, "code_commit": MUTATIONS[card][0]}
        for suite in SETS:
            match = next((r for r in rows if r["mutation"] == card and r["suite"] == suite), None)
            for key in ("outcome", "collected", "passed", "failed", "exit_code",
                        "time_seconds", "matched_oracles", "failed_nodeids"):
                line[f"{suite}_{key}"] = match[key] if match else "NOT_RUN"
        matrix.append(line)
    save_csv(output / "mutation-matrix.csv", matrix)
    scores = {}
    for suite in SETS:
        statuses = [r[f"{suite}_outcome"] for r in matrix]
        count = statuses.count("DETECTED")
        survived = statuses.count("SURVIVED")
        scores[suite] = {
            "detected": count, "survived": survived, "valid_mutations": 3,
            "unresolved": 3 - count - survived,
            "mutation_score_percent": round(100 * count / 3, 2) if count + survived == 3 else None,
        }
    save_json(output / "mutation-score.json", scores)
    lines = ["Mutation | T0 | T1"]
    lines.extend(f"{r['mutation']} | {r['T0_outcome']} | {r['T1_outcome']}" for r in matrix)
    for suite, score in scores.items():
        percent = score["mutation_score_percent"]
        lines.append(f"{suite}: {score['detected']}/3 confirmed; score="
                     + (f"{percent:.2f}%" if percent is not None else "PENDING REVIEW"))
    (output / "matrix-summary.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print("\n".join(lines), flush=True)

def main(root):
    require(sys.version_info[:3] == (3, 11, 9), "Use existing Python 3.11.9")
    check_integration(root)
    reports = root / "reports" / "lr3"
    manifest = reports / "mutation-hashes.csv"
    with manifest.open(encoding="utf-8-sig", newline="") as stream:
        entries = {row["Mutation"]: row for row in csv.DictReader(stream)}
    require(set(entries) == set(MUTATIONS), "Missing or extra mutation manifest rows")
    t0_tree = git(root, "rev-parse", f"{R0}:tests")
    require(git(root, "rev-parse", f"{T1}:tests") == T1_TREE, "Frozen T1 tree mismatch")
    works = {}
    for mutation, (sha, branch) in MUTATIONS.items():
        entry = entries[mutation]
        require(entry["Commit"] == sha and entry["R0"] == R0
                and entry["Parent"] == R0 and entry["Branch"] == branch
                and entry["T0Tree"] == t0_tree and entry["T1"] == T1
                and entry["T1Tree"] == T1_TREE, f"{mutation}: manifest mismatch")
        work = Path(entry["Worktree"]).resolve()
        check_worktree(root, work, mutation, t0_tree)
        for filename, version, commit in (
            (f"control-r0-{mutation}.json", "R0", R0),
            (f"control-{mutation}.json", mutation, sha),
        ):
            control = load_json(reports / filename)
            require(control["result"] == "PASS" and control["commit"] == commit
                    and control["card"] == mutation and control["version"] == version,
                    f"{mutation}: invalid control report {filename}")
        works[mutation] = work
    output = reports / "mutation-matrix"
    output.mkdir(exist_ok=False)
    save_json(output / "experiment.json", {
        "R0": R0, "T0_commit": R0, "T0_tree": t0_tree,
        "T1_commit": T1, "T1_tree": T1_TREE, "mutations": MUTATIONS,
        "expected_counts": {"T0": 400, "T1": 407},
        "baseline": "User confirmed all 400/407 cases pass on frozen R0",
        "python": sys.version, "python_executable": sys.executable,
        "worktrees": {key: str(value) for key, value in works.items()},
    })
    rows = []
    for mutation in MUTATIONS:
        for suite, (source, expected) in SETS.items():
            row = run_one(root, works[mutation], mutation, suite, source,
                          expected, t0_tree, output)
            rows.append(row)
            summarize(output, rows)
    check_integration(root)
    for mutation, work in works.items():
        check_worktree(root, work, mutation, t0_tree)
    print("Finished all six runs; integration and mutation trees verified unchanged.",
          flush=True)
    return 0 if all(row["outcome"] in {"DETECTED", "SURVIVED"} for row in rows) else 2

if __name__ == "__main__":
    # Preserve Unicode in reports while tolerating older Windows console encodings.
    sys.stdout.reconfigure(errors="backslashreplace")
    if sys.argv[1] == "worker":
        sys.exit(worker(*(Path(arg).resolve() for arg in sys.argv[2:6])))
    sys.exit(main(Path(sys.argv[1]).resolve()))

'@
$HelperCode | Set-Content -LiteralPath $Helper -Encoding UTF8
& $Python $Helper $Root
$MatrixExit = $LASTEXITCODE
Write-Host "Matrix runner exit code: $MatrixExit"
if ($MatrixExit -eq 0) {
    Get-Content -LiteralPath (Join-Path $Output "matrix-summary.txt")
} elseif ($MatrixExit -eq 2) {
    Write-Warning "All six runs attempted, but one or more require review. Inspect the reports."
} else {
    throw "Matrix runner hit a preflight or integrity error; preserve the existing reports."
}
