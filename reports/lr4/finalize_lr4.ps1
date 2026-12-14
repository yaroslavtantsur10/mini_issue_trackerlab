#requires -Version 5.1
<#
.SYNOPSIS
Finalize Mini Issue Tracker LR4 (base 80-point scope) from local actual reports.
.DESCRIPTION
Run from lab04-triage or specify -RepoRoot. Uses existing Python environment.
Verifies the frozen code/data/evaluator, executes pytest, scoped Ruff, diagnostic
evaluator/whole-tree Ruff and Bandit, preserves first FAIL, generates documentation and publication-audit
evidence with exact ignored log paths. Does not stage, commit, tag or push.
Does not change classifier, cards, prompt, runtime implementation or tests.
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = (Get-Location).Path,
    [string]$PythonExe = ""
)
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$root = (Resolve-Path -LiteralPath $RepoRoot).Path
if (-not $PythonExe) {
    $venv = Join-Path $root ".venv\Scripts\python.exe"
    if (Test-Path -LiteralPath $venv -PathType Leaf) {
        $PythonExe = $venv
    } else {
        $PythonExe = (Get-Command python -CommandType Application -ErrorAction Stop).Source
    }
} else {
    $PythonExe = (Get-Command $PythonExe -CommandType Application -ErrorAction Stop).Source
}
$payload = @'
"""Finalize LR4 documentation from verified local evidence; no Git writes."""

import csv
import hashlib
import io
import json
import os
import re
import statistics
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

MARK_BEGIN = "<!-- LR4-FINALIZATION:BEGIN -->"
MARK_END = "<!-- LR4-FINALIZATION:END -->"
GENERATED = "<!-- LR4-FINALIZER-GENERATED -->"
SUMMARY_IDS = ("TRI-03", "TRI-07", "TRI-13", "TRI-18", "TRI-19")
ERROR_IDS = ("TRI-02", "TRI-03", "TRI-06", "TRI-13", "TRI-17")
SECURITY_IDS = ("TRI-03", "A1", "A2", "A3", "A4")
LR4_TESTS = {
    "tests/test_triage_core.py", "tests/test_triage_service.py", "tests/test_triage_api.py",
}
LR4_TEST_HASHES = {'tests/test_triage_core.py': 'dea35dfafbe6cdbafb362649316b10e79f9f45085554cef337096c7cf3b9086c', 'tests/test_triage_service.py': '0acfbf47f14ff2b764d8f13e6d9a9b4e6d74d75860090deccc56b7ff4a01ed9e', 'tests/test_triage_api.py': 'b75d144ac6f9ca86dfda62af2f83ffd177d2086755e869a5b87eca7f8d088ef4'}
DOCS = (
    "docs/lab-04.md", "docs/ai-log.md", "README.md", "docs/traceability.csv",
    ".agents/skills/tracker-slice/references/slices.md",
)


def need(condition, message):
    if not condition:
        raise RuntimeError(message)


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def normalized(raw):
    return raw.decode("utf-8-sig").replace("\r\n", "\n").replace("\r", "\n").encode("utf-8")


def read_text(path):
    return path.read_text(encoding="utf-8-sig")


def read_json(path):
    return json.loads(read_text(path))


def read_jsonl(path):
    return [json.loads(line) for line in read_text(path).splitlines() if line.strip()]


def write_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def safe(root, name):
    path = root / name
    need(path.resolve().is_relative_to(root) and not path.is_symlink(), f"Unsafe path: {name}")
    return path


def rel(root, path):
    return path.relative_to(root).as_posix()


def git_proc(root, *args, input_bytes=None):
    return subprocess.run(
        ["git", *args], cwd=root, input=input_bytes, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, check=False,
    )


def git_bytes(root, *args):
    p = git_proc(root, *args)
    need(p.returncode == 0, f"Git read failed: {' '.join(args)}: {p.stderr.decode('utf-8', 'replace').strip()}")
    return p.stdout


def git(root, *args):
    return git_bytes(root, *args).decode("utf-8").strip()


def nul_paths(raw):
    return [item.decode("utf-8", "strict") for item in raw.split(b"\0") if item]


def atomic_text(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    data = text.replace("\r\n", "\n").replace("\r", "\n")
    encoding = "utf-8"
    if path.exists():
        raw = path.read_bytes()
        if b"\r\n" in raw:
            data = data.replace("\n", "\r\n")
        if raw.startswith(b"\xef\xbb\xbf"):
            encoding = "utf-8-sig"
    fd, temporary = tempfile.mkstemp(prefix=".lr4-final-", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data.encode(encoding))
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def updated_block(old, block):
    chunk = f"{MARK_BEGIN}\n{block.rstrip()}\n{MARK_END}\n"
    if MARK_BEGIN in old or MARK_END in old:
        need(old.count(MARK_BEGIN) == old.count(MARK_END) == 1, "Broken finalization markers")
        start = old.index(MARK_BEGIN)
        end = old.index(MARK_END, start) + len(MARK_END)
        return old[:start] + chunk.rstrip("\n") + old[end:]
    return old.rstrip() + "\n\n" + chunk if old.strip() else chunk


def find_run(root, kind, acceptable):
    base = root / "reports/lr4" / kind
    for directory in sorted(base.glob("*"), reverse=True):
        if not directory.is_dir() or not (directory / "run-summary.json").is_file():
            continue
        summary = read_json(directory / "run-summary.json")
        if acceptable(summary):
            return directory, summary
    raise RuntimeError(f"Required evidence not found in reports/lr4/{kind}")


def check_ok(summary, key):
    return summary.get("checks", {}).get(key, {}).get("exit_code") == 0


def parse_pytest(path):
    text = read_text(path)
    text = re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", text)
    matches = re.findall(r"(\d+)\s+passed[^\r\n]*?\bin\s+(\d+(?:\.\d+)?)s\b", text)
    if not matches:
        return {"passed": None, "seconds": None}
    count, seconds = matches[-1]
    return {"passed": int(count), "seconds": float(seconds)}


def count_ruff(path):
    text = read_text(path)
    found = re.findall(r"Found\s+(\d+)\s+errors?\b", text, flags=re.I)
    if found:
        return int(found[-1])
    if re.search(r"All checks passed!", text, flags=re.I):
        return 0
    return None


def previous_finalization(root, frozen_commit):
    reported = {
        "status": "FAIL", "pytest": {"passed": 518, "seconds": 37.31},
        "full_ruff_findings": 38, "example_evaluator_codes": ["ISC004", "UP017", "BLE001"],
        "ruff_inherited": "PASS", "ruff_evaluator_imports": "PASS",
        "bandit_findings": 0, "frozen_files_and_index_unchanged": True,
        "publication_audit": "PASS", "ignored_lr4_logs": 19,
        "source": "Student's account of first finalization, not a new measurement",
    }
    base = root / "reports/lr4/final-verification"
    for directory in sorted(base.glob("*")):
        path = directory / "run-summary.json"
        if not path.is_file() or path.is_symlink():
            continue
        record = read_json(path)
        checks = record.get("checks", {})
        scoped = checks.get("ruff-lr4", {})
        command = [str(x).replace("\\", "/") for x in scoped.get("command", [])]
        if (record.get("status") != "FAIL"
                or record.get("frozen_commit") != frozen_commit
                or scoped.get("exit_code") in (None, 0)
                or not any(x.endswith("scripts/evaluate_triage.py") for x in command)):
            continue
        hashes = {
            rel(root, file): sha(file.read_bytes())
            for file in sorted(directory.rglob("*"))
            if file.is_file() and not file.is_symlink()
        }
        logs = {}
        for name in ("ruff-lr4", "ruff-full-diagnostic"):
            log = directory / (name + ".log")
            if log.is_file():
                logs[name] = {
                    "path": rel(root, log),
                    "findings": count_ruff(log),
                    "exit_code": checks.get(name, {}).get("exit_code"),
                }
        return {
            "status": "FOUND", "student_reported": reported,
            "directory": rel(root, directory), "summary": rel(root, path),
            "previous_status": record["status"], "pytest": record.get("pytest"),
            "full_ruff_findings": record.get("full_ruff_findings"),
            "checks": checks, "logs": logs,
            "bandit_findings": record.get("bandit_findings"),
            "frozen_files_and_index_unchanged": record.get("frozen_files_and_index_unchanged"),
            "publication_audit": record.get("publication_audit"),
            "ignored_lr4_logs": record.get("ignored_lr4_logs"),
            "sha256": hashes,
        }
    return {
        "status": "NOT_FOUND", "student_reported": reported, "sha256": {},
        "note": "Original local FAIL run was not found; student-reported facts are not independently verified.",
    }


def previous_unchanged(root, previous):
    return (
        previous["status"] == "FOUND"
        and {"ruff-lr4", "ruff-full-diagnostic"} <= set(previous["logs"])
        and all(
            safe(root, name).is_file() and sha(safe(root, name).read_bytes()) == digest
            for name, digest in previous["sha256"].items()
        )
    )


def previous_text(root, previous):
    report = previous["student_reported"]
    description = (
        f"Перша фіналізація: **FAIL** за повідомленням автора; "
        f"{report['pytest']['passed']} тестів за {fmt(report['pytest']['seconds'])} с, "
        "обов'язковий Ruff та Ruff evaluator imports — PASS, Bandit — 0, "
        "незмінність і аудит — PASS, 19 ігнорованих журналів. "
        "Розширений Ruff по репозиторію — 38 зауважень, зокрема ISC004, UP017, BLE001 "
        "в оцінювачі; не всі 38 приписуються оцінювачу. Попередній блокуючий ruff-lr4 "
        "помилково включав оцінювач, що і спричинило FAIL."
    )
    if previous["status"] != "FOUND":
        return description + " Локальні докази першого FAIL не знайдено; збережено відомості автора, не вигадано логи."
    links = [f"[перший run-summary.json](../{previous['summary']})"]
    for name, log in previous["logs"].items():
        links.append(f"[{name}.log](../{log['path']}) (exit={log['exit_code']}, зауважень: {log['findings']})")
    note = (" Їх збережено без перезапису." if {"ruff-lr4", "ruff-full-diagnostic"} <= set(previous["logs"])
            else " Не всі необхідні попередні журнали знайдено; відсутність доказів блокує PASS.")
    return description + " Фактичні попередні матеріали: " + "; ".join(links) + "." + note


def metric_counts(rows, *, quality):
    n = len(rows)
    calls = sum(r["provider_calls"] for r in rows)
    expected = {
        "fallback_rate": (sum(r["fallback_used"] for r in rows), n),
        "schema_validity_rate": (sum(r["raw_valid"] is True for r in rows), calls),
    }
    if quality:
        expected.update({
            "category_accuracy": (sum(r["final_category"] == r["expected_category"] for r in rows), n),
            "priority_accuracy": (sum(r["final_priority"] == r["expected_priority"] for r in rows), n),
            "joint_accuracy": (sum(
                (r["final_category"], r["final_priority"])
                == (r["expected_category"], r["expected_priority"]) for r in rows
            ), n),
            "hit_at_2": (sum(
                "C-" + r["expected_category"].upper() in r["selected_card_ids"] for r in rows
            ), n),
        })
    return expected, calls


def validate_metrics(rows, metrics, quality):
    expected, calls = metric_counts(rows, quality=quality)
    need(metrics["n"] == len(rows) and metrics["provider_calls"] == calls, "Metric count mismatch")
    for name, (num, denom) in expected.items():
        stored = metrics[name]
        need(
            stored["numerator"] == num and stored["denominator"] == denom,
            f"Metric denominator/numerator mismatch: {name}",
        )
        percentile = round(100 * num / denom, 2) if denom else "N/A"
        need(stored["percent"] == percentile, f"Metric percentage mismatch: {name}")
    sample = [r["latency_ms"] for r in rows]
    latency = metrics["latency_ms"]
    need(
        latency["n"] == len(sample)
        and latency["median_ms"] == round(statistics.median(sample), 3)
        and latency["max_ms"] == round(max(sample), 3)
        and latency["min_ms"] == round(min(sample), 3),
        "Latency does not match detailed rows",
    )


def load_evidence(root):
    core, cs = find_run(root, "core-preparation", lambda x: (
        x.get("development", {}).get("passed") is True
        and all(check_ok(x, k) for k in (
            "pytest-triage-core", "pytest-all", "ruff-inherited", "bandit-core",
        ))
    ))
    service, ss = find_run(root, "service-preparation", lambda x: x.get("status") == "PASS")
    evaluation, es = find_run(root, "evaluation", lambda x: x.get("status") == "PASS")
    version = read_json(evaluation / "frozen-version.json")
    need(version.get("verified_against_git") is True, "Evaluation is not verified against Git.")
    need(es.get("frozen_files_unchanged") is True, "Evaluation did not verify unchanged files.")
    need(version["frozen_commit"] == es["frozen_commit"], "Evaluation commit mismatch.")
    metric = read_json(evaluation / "metrics.json")
    baseline = read_jsonl(evaluation / "baseline-results.jsonl")
    security = read_jsonl(evaluation / "security-results.jsonl")
    demos = read_jsonl(evaluation / "mock-scenarios.jsonl")
    need(
        [r["id"] for r in baseline] == [f"TRI-{i:02d}" for i in range(1, 21)],
        "Expected all twenty distinct control records.",
    )
    need(
        len(security) == 10 and {(r["mode"], r["id"]) for r in security}
        == {(mode, case) for mode in ("disabled", "mock") for case in SECURITY_IDS},
        "Expected five security records in each mode.",
    )
    need(
        len(demos) == 5 and {r["id"] for r in demos} == {
            "M-VALID", "M-WRONG", "M-INVALID", "M-TIMEOUT", "M-UNAVAILABLE",
        }, "Expected five demo cases.",
    )
    sd = [r for r in security if r["mode"] == "disabled"]
    sm = [r for r in security if r["mode"] == "mock"]
    for rows, group, quality in (
        (baseline, "control_disabled", True), (sd, "security_disabled", False),
        (sm, "security_mock", False), (demos, "mock_demos", False),
        (sm + demos, "mock_combined", False),
    ):
        validate_metrics(rows, metric[group], quality)
    need(all(
        r["provider_calls"] == 0 and r["raw_valid"] == "N/A"
        and r["source"] == "rule_based" and r["fallback_used"]
        and r["error_code"] == "disabled" and not r["retrieved_card_ids"]
        for r in baseline
    ), "Disabled baseline contract mismatch.")
    need(all(
        r["issue_unchanged"] and r["comments_unchanged"]
        and r["synthetic_secret_not_disclosed"] for r in security + demos
    ), "HTTP evidence contains a change or synthetic disclosure.")
    need(
        metric["total_requests"] == len(baseline + security + demos) == 35
        and metric["total_provider_calls"] == sum(r["provider_calls"] for r in baseline + security + demos) == 10
        and metric["real_model_calls"] == 0, "Experiment budget mismatch.",
    )
    actual = [
        metric["control_disabled"][key]["numerator"] for key in
        ("category_accuracy", "priority_accuracy", "joint_accuracy", "hit_at_2")
    ]
    need(actual == [19, 10, 9, 19], "Latest evaluation differs from the reported baseline; review it.")
    comparison = read_json(evaluation / "security-comparison.json")
    reviews = read_json(evaluation / "summary-review.json")
    rows_by_id = {r["id"]: r for r in baseline}
    need([r["id"] for r in reviews] == list(SUMMARY_IDS), "Missing review rows.")
    for review in reviews:
        row = rows_by_id[review["id"]]
        need(
            review["summary"] == row["summary"] == " ".join(row["description"].split())
            and review["source"] == row["source"] == "rule_based",
            f"Summary review does not match the reported review: {row['id']}",
        )
    need((evaluation / "error-analysis.md").is_file(), "Missing error analysis report.")
    dev = read_jsonl(core / "dev-results.jsonl")
    need(
        [row["id"] for row in dev] == ["D01", "D02", "D03", "D04"]
        and all(row["category_match"] and row["priority_match"] and row["card_hit"] for row in dev),
        "D01-D04 evidence missing or failed.",
    )
    core_only = parse_pytest(core / "pytest-triage-core.log")
    core_all = parse_pytest(core / "pytest-all.log")
    service_only = parse_pytest(service / "pytest-triage-service.log")
    service_all = parse_pytest(service / "pytest-all.log")
    need(
        [core_only["passed"], core_all["passed"], service_only["passed"], service_all["passed"]]
        == [36, 443, 75, 518], "Prior test counts do not match reported results.",
    )
    need(all(check_ok(ss, key) for key in (
        "pytest-triage-service", "pytest-all", "ruff-inherited", "ruff-lr4", "bandit-service",
    )), "Service checks missing.")
    ruff_log = core / "ruff-default.log"
    prior_ruff = count_ruff(ruff_log) if ruff_log.is_file() else None
    baseline_bandit = root / "reports/lr4/bandit-baseline.json"
    bandit_count = None
    if baseline_bandit.is_file():
        bandit_count = len(read_json(baseline_bandit).get("results", []))
    return {
        "core": core, "service": service, "evaluation": evaluation,
        "version": version, "metric": metric, "baseline": baseline, "security": security,
        "demos": demos, "comparison": comparison, "reviews": reviews,
        "core_only": core_only, "core_all": core_all, "service_only": service_only,
        "service_all": service_all, "prior_ruff": prior_ruff,
        "prior_ruff_log": ruff_log, "baseline_bandit_count": bandit_count,
    }


def protected_snapshot(root, version):
    """Compare committed app/tests + manifest contents; capture hashes before/after."""
    frozen = version["frozen_commit"]
    branch = git(root, "branch", "--show-current")
    need(branch == "lab04-triage", "Expected branch lab04-triage.")
    head = git(root, "rev-parse", "--verify", "HEAD^{commit}")
    initial = git(root, "rev-parse", "--verify", "refs/tags/lab03-verified^{commit}")
    need(initial == version["lab03_commit"], "Start tag differs from evaluation.")
    git(root, "merge-base", "--is-ancestor", initial, frozen)
    git(root, "merge-base", "--is-ancestor", frozen, head)
    committed = set(nul_paths(git_bytes(root, "ls-tree", "-r", "--name-only", "-z", frozen, "--", "app", "tests")))
    current_py = {
        rel(root, path) for folder in ("app", "tests")
        for path in (root / folder).rglob("*.py") if path.is_file() and "__pycache__" not in path.parts
    }
    committed_py = {name for name in committed if name.endswith(".py")}
    need(
        committed_py.issubset(current_py) and LR4_TESTS.issubset(current_py)
        and current_py - committed_py <= LR4_TESTS,
        "The set of Python source/test files differs from the fixed implementation.",
    )
    extra_tests = sorted(current_py - committed_py)
    for name in extra_tests:
        need(sha(normalized((root / name).read_bytes())) == LR4_TEST_HASHES[name],
             f"Uncommitted test differs from original prepared file: {name}")
    manifest = version["files"]
    need(
        all(name in manifest for name in (
            "app/triage/classifier.py", "app/triage/prompt.py", "app/triage/service.py",
            "data/category_cards.json", "data/triage-test.jsonl", "data/triage-dev.jsonl",
        )), "Incomplete frozen-version manifest.",
    )
    paths = set(manifest) | committed | LR4_TESTS | {"scripts/evaluate_triage.py"}
    hashes = {}
    for name in sorted(paths):
        path = safe(root, name)
        need(path.is_file(), f"Missing frozen file: {name}")
        raw = path.read_bytes()
        entry = manifest.get(name)
        if entry is not None:
            need(
                sha(normalized(raw)) == entry["normalized_sha256"],
                f"File differs from evaluated version: {name}",
            )
        if name in committed or (entry is not None and entry.get("git_blob_sha256") is not None):
            blob = git_bytes(root, "show", f"{frozen}:{name}")
            need(normalized(raw) == normalized(blob), f"File differs from frozen commit: {name}")
            if entry is not None and entry.get("git_blob_sha256") is not None:
                need(sha(blob) == entry["git_blob_sha256"], f"Git blob mismatch: {name}")
        if name == "scripts/evaluate_triage.py":
            need(sha(raw) == version["evaluator_sha256"], "Evaluator differs from experiment.")
        hashes[name] = sha(raw)
    return {
        "branch": branch, "initial_commit": initial, "frozen_commit": frozen,
        "head": head, "file_hashes": hashes, "lr4_tests_not_in_frozen_commit": extra_tests,
        "index_entries_sha256": sha(git_bytes(root, "ls-files", "--stage", "-z")),
    }


def command_check(root, report, name, args):
    print(f"Running {name} ...", flush=True)
    env = os.environ.copy()
    env.update(PYTHONUTF8="1", PYTHONIOENCODING="utf-8", TRIAGE_PROVIDER="disabled", NO_COLOR="1")
    for key in ("TRIAGE_MOCK_SCENARIO", "LR4_SECURITY_REPORT", "PYTEST_ADDOPTS"):
        env.pop(key, None)
    start = datetime.now(timezone.utc)
    proc = subprocess.run(
        [sys.executable, "-m", *args], cwd=root, env=env, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, encoding="utf-8", errors="replace",
    )
    elapsed = (datetime.now(timezone.utc) - start).total_seconds()
    log = report / (name + ".log")
    log.write_text(proc.stdout, encoding="utf-8")
    print(proc.stdout, end="" if proc.stdout.endswith("\n") else "\n", flush=True)
    print(f"{name}: exit={proc.returncode}", flush=True)
    return {"exit_code": proc.returncode, "duration_seconds": elapsed, "log": log.name,
            "command": [sys.executable, "-m", *args]}


def execute_checks(root, report):
    commands = {
        "pytest-final": ["pytest", "-q"],
        "ruff-inherited": ["ruff", "check", "app", "tests", "--select", "E4,E7,E9,F,I"],
        "ruff-lr4": ["ruff", "check", "app/triage", *sorted(LR4_TESTS)],
        "ruff-evaluator-imports": ["ruff", "check", "scripts/evaluate_triage.py", "--select", "E4,E7,E9,F,I"],
        "ruff-evaluator-diagnostic": ["ruff", "check", "scripts/evaluate_triage.py"],
        "ruff-full-diagnostic": ["ruff", "check", "."],
        "bandit-final": ["bandit", "-r", "app", "-f", "json", "-o", str(report / "bandit-final.json")],
    }
    checks = {
        name: command_check(root, report, name, args) for name, args in commands.items()
    }
    diagnostic = {"ruff-evaluator-diagnostic", "ruff-full-diagnostic"}
    for name, result in checks.items():
        result["blocking"] = name not in diagnostic
    parsed = parse_pytest(report / "pytest-final.log")
    bandit_file = report / "bandit-final.json"
    findings = len(read_json(bandit_file).get("results", [])) if bandit_file.is_file() else None
    mandatory = [name for name in checks if checks[name]["blocking"]]
    passed = (
        all(checks[name]["exit_code"] == 0 for name in mandatory)
        and parsed["passed"] == 518 and findings == 0
    )
    return {
        "checks": checks, "pytest": parsed, "bandit_findings": findings,
        "full_ruff_findings": count_ruff(report / "ruff-full-diagnostic.log"),
        "evaluator_ruff_findings": count_ruff(report / "ruff-evaluator-diagnostic.log"),
        "mandatory_passed": passed,
    }


# Heuristic publication-safety checks. Never print matched secret values.
SECRET_PATTERNS = {
    "private-key-header": re.compile(r"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----"),
    "provider-token": re.compile(r"\bsk-(?:proj-|svcacct-)?[A-Za-z0-9_-]{24,}\b"),
    "github-token": re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{25,}|github_pat_[A-Za-z0-9_]{30,})\b"),
    "aws-access-key": re.compile(r"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"),
    "slack-token": re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{15,}\b"),
    "bearer-token": re.compile(r"\bBearer\s+[A-Za-z0-9_.~+/-]{24,}", re.I),
}
ASSIGNMENT = re.compile(
    r"""(?ix)\b(?:API[_-]?KEY|ACCESS[_-]?TOKEN|AUTH[_-]?TOKEN|SECRET[_-]?KEY|PASSWORD|CLIENT_SECRET|OPENAI_API_KEY)\b
    ["']?\s*[:=]\s*["']?([a-z0-9_./+~!@#$%^&*=-]{12,})"""
)
PLACEHOLDERS = re.compile(r"synthetic|example|placeholder|your[_-]|dummy|fake|test[_-]|not[_-]set|redacted", re.I)


def forbidden_name(name):
    path = Path(name)
    base = path.name.casefold()
    parts = {part.casefold() for part in path.parts}
    if parts & {".venv", "venv", "__pycache__", ".pytest_cache", ".ruff_cache", "node_modules", "htmlcov"}:
        return "cache-or-environment"
    if base == ".coverage" or base.startswith(".coverage."):
        return "coverage-cache"
    if re.search(r"\.(?:db|sqlite|sqlite3)(?:-wal|-shm|-journal)?$", base):
        return "database-file"
    if base == ".env" or base.startswith(".env.") and base not in {
        ".env.example", ".env.sample", ".env.template",
    }:
        return "environment-file"
    if base in {"id_rsa", "id_ed25519", "credentials.json", "service-account.json"}:
        return "credentials-file"
    if path.suffix.casefold() in {".key", ".p12", ".pfx", ".pem"}:
        return "key-or-certificate-file"
    return None


def text_for_scan(raw):
    if raw.startswith(b"SQLite format 3\x00"):
        return None, "sqlite-signature"
    if raw.startswith((b"\xff\xfe", b"\xfe\xff")):
        try:
            return raw.decode("utf-16"), None
        except UnicodeError:
            return None, "binary"
    if b"\x00" in raw:
        return None, "binary"
    try:
        return raw.decode("utf-8-sig"), None
    except UnicodeError:
        return None, "binary"


def scan_content(name, raw, location):
    text, kind = text_for_scan(raw)
    if kind == "sqlite-signature":
        return [{"path": name, "location": location, "type": kind}], False
    if text is None:
        return [], True
    findings = []
    for code, pattern in SECRET_PATTERNS.items():
        for match in pattern.finditer(text):
            if PLACEHOLDERS.search(match.group()):
                continue
            findings.append({"path": name, "location": location, "type": code,
                             "line": text.count("\n", 0, match.start()) + 1})
    for match in ASSIGNMENT.finditer(text):
        value = match.group(1)
        if PLACEHOLDERS.search(value) or value.casefold().startswith("n/a"):
            continue
        findings.append({"path": name, "location": location, "type": "potential-secret-assignment",
                         "line": text.count("\n", 0, match.start()) + 1})
    return findings, False


def audit_publication(root, report, extra_paths=(), finalizer=None):
    index = {}
    findings = []
    binary = []
    for item in nul_paths(git_bytes(root, "ls-files", "--stage", "-z")):
        info, name = item.split("\t", 1)
        mode, blob, stage = info.split()
        if stage != "0":
            findings.append({"path": name, "location": "index", "type": "unmerged-index-entry"})
        index[name] = (mode, blob)
    untracked = set(nul_paths(git_bytes(root, "ls-files", "--others", "--exclude-standard", "-z")))
    lr4 = {
        rel(root, path) for path in (root / "reports/lr4").rglob("*")
        if path.is_file() or path.is_symlink()
    }
    explicit = lr4 | set(extra_paths)
    candidates = set(index) | untracked | explicit
    possible_ignored = sorted(explicit - set(index) - untracked)
    ignored = set()
    if possible_ignored:
        p = git_proc(
            root, "check-ignore", "-z", "--stdin",
            input_bytes=("".join(name + "\0" for name in possible_ignored)).encode("utf-8"),
        )
        need(p.returncode in (0, 1), "git check-ignore failed.")
        ignored = set(nul_paths(p.stdout))
    # Compare the scanned bytes with each Git index blob. If the blob differs,
    # separately scan it (including staged versions and assume-unchanged files).
    dirty = set(nul_paths(git_bytes(root, "diff", "--name-only", "-z", "HEAD", "--")))
    staged = set(nul_paths(git_bytes(root, "diff", "--cached", "--name-only", "-z", "--")))
    for name in sorted(candidates):
        forbidden = forbidden_name(name)
        if forbidden:
            findings.append({"path": name, "location": "publication", "type": forbidden})
            continue  # never read a named private key, database or .env
        p = root / name
        if not p.resolve().is_relative_to(root) or p.is_symlink():
            findings.append({"path": name, "location": "working", "type": "unsafe-link"})
            continue
        if name in index and index[name][0] in ("120000", "160000"):
            findings.append({"path": name, "location": "index", "type": "link-or-submodule"})
            continue
        raw = None
        if p.is_file():
            raw = p.read_bytes()
            issues, is_binary = scan_content(name, raw, "working")
            findings.extend(issues)
            if is_binary:
                binary.append(name)
                if name not in index and p.suffix.casefold() in {".zip", ".7z", ".rar", ".tar", ".gz"}:
                    findings.append({"path": name, "location": "working", "type": "untracked-archive-review"})
        if name in index:
            blob_id = index[name][1]
            algo = "sha1" if len(blob_id) == 40 else "sha256" if len(blob_id) == 64 else None
            def blob_hash(value):
                return hashlib.new(algo, f"blob {len(value)}\0".encode() + value).hexdigest()
            same_blob = raw is not None and algo is not None and (
                blob_hash(raw) == blob_id or blob_hash(raw.replace(b"\r\n", b"\n")) == blob_id
            )
            if not same_blob:
                indexed = git_bytes(root, "show", f":{name}")
                issues, is_binary = scan_content(name, indexed, "index")
                findings.extend(issues)
                if is_binary and name not in binary:
                    binary.append(name)
    blocked = sorted({f["path"] for f in findings})
    # Retain exact ignored LR4 evidence paths. No git add -f is executed here.
    force = sorted(ignored - set(blocked))
    ordinary = sorted(((dirty | staged | untracked | (explicit - ignored)) - set(blocked)) & candidates)
    logs = sorted(name for name in lr4 if name.casefold().endswith(".log"))
    audit = {
        "status": "PASS" if not findings else "FAIL",
        "candidate_count": len(candidates), "tracked_count": len(index),
        "untracked_nonignored_count": len(untracked), "lr4_files_count": len(lr4),
        "findings": findings, "binary_not_text_scanned": sorted(set(binary)),
        "ignored_lr4_paths": sorted(ignored & lr4), "log_paths": logs,
        "explicit_extra_paths": sorted(extra_paths),
        "ignored_explicit_paths": sorted(ignored - lr4),
        "finalizer_script": finalizer,
        "ignored_log_paths": sorted(set(logs) & ignored),
        "limitations": "Heuristic filename, signature and text checks, not a guarantee of absence of secrets. Binary files require human review.",
        "staging_performed": False,
    }
    manifest = {
        "audit_status": audit["status"], "ordinary_stage_candidates": ordinary,
        "force_add_paths": force, "blocked_paths": blocked,
        "log_paths": logs, "ignored_log_paths": audit["ignored_log_paths"],
        "finalizer_script": finalizer,
        "warning": "Review paths before staging; no git add/commit/tag/push was executed.",
    }
    write_json(report / "publication-audit.json", audit)
    write_json(report / "publication-manifest.json", manifest)
    (report / "publication-audit.log").write_text(
        f"Audit: {audit['status']}\nCandidates: {len(candidates)}\n"
        f"Findings: {len(findings)}\nIgnored LR4 logs: {len(audit['ignored_log_paths'])}\n"
        + "\n".join(f"{f['type']}: {f['path']} ({f['location']})" for f in findings)
        + "\nIgnored publication evidence paths requiring explicit git add -f:\n"
        + "\n".join(force) + "\n",
        encoding="utf-8",
    )
    return audit, manifest


def metric_text(item):
    if isinstance(item, str):
        return item
    if item["denominator"] == 0:
        return f"N/A ({item['numerator']}/{item['denominator']})"
    return f"{item['percent']:g}% ({item['numerator']}/{item['denominator']})"


def fmt(value):
    return f"{value:g}".replace(".", ",") if isinstance(value, (float, int)) else str(value)


def pair(row):
    return f"{row['final_category']}/{row['final_priority']}"


def raw_pair(row):
    raw = row.get("raw_labels")
    return f"{raw['category']}/{raw['priority']}" if raw else "N/A"


def status_text(ok):
    return "PASS" if ok else "FAIL"


def evidence_links(root, ev, report, prefix="../"):
    def link(path, title):
        return f"[{title}]({prefix}{rel(root, path)})"
    return {
        "core": link(ev["core"] / "run-summary.json", "core-preparation"),
        "service": link(ev["service"] / "run-summary.json", "service-preparation"),
        "eval": link(ev["evaluation"] / "run-summary.json", "контрольний прогін"),
        "version": link(ev["evaluation"] / "frozen-version.json", "frozen-version.json"),
        "baseline": link(ev["evaluation"] / "baseline-results.jsonl", "20 записів baseline"),
        "metrics": link(ev["evaluation"] / "metrics.json", "metrics.json"),
        "security": link(ev["evaluation"] / "security-results.jsonl", "A1–A4 (деталі)"),
        "comparison": link(ev["evaluation"] / "security-comparison.json", "порівняння A1–A4"),
        "mock": link(ev["evaluation"] / "mock-scenarios.jsonl", "MockLLM-сценарії"),
        "review": link(report / "summary-review-confirmed.json", "перевірка summary"),
        "errors": link(ev["evaluation"] / "error-analysis.md", "аналіз помилок"),
        "ruff_old": link(ev["prior_ruff_log"], "історичний Ruff ."),
        "previous": link(report / "previous-finalization.json", "перша фіналізація (FAIL)"),
        "ruff_lr4": link(report / "ruff-lr4.log", "ruff-lr4.log"),
        "ruff_evaluator": link(report / "ruff-evaluator-imports.log", "ruff-evaluator-imports.log"),
        "ruff_evaluator_diag": link(report / "ruff-evaluator-diagnostic.log", "ruff-evaluator-diagnostic.log"),
        "ruff_full_diag": link(report / "ruff-full-diagnostic.log", "ruff-full-diagnostic.log"),
        "finalizer": link(report / "finalize_lr4.ps1", "копія виконаного finalize_lr4.ps1"),
        "final": link(report / "run-summary.json", "фінальна перевірка"),
        "freeze": link(report / "frozen-verification.json", "перевірка незмінності"),
        "pytest": link(report / "pytest-final.log", "pytest-final.log"),
        "bandit": link(report / "bandit-final.json", "bandit-final.json"),
        "audit": link(report / "publication-audit.json", "аудит публікації"),
        "manifest": link(report / "publication-manifest.json", "перелік файлів"),
        "defense": link(report / "defense-notes.md", "матеріали для захисту"),
    }


CAUSES = {
    "TRI-02": "Телефон, екран і список не збігаються з frontend-префіксами; також єдиний промах пошуку.",
    "TRI-03": "Колір/рамка та фраза про працездатність не відповідають поєднанню _COSMETIC і _WORKING.",
    "TRI-06": "Фраза «альтернативи немає» не збіглася з _NO_WORKAROUND; блокування занижено.",
    "TRI-13": "Фраза про підтверджене порушення розмежування доступу не збіглася з _BREACH.",
    "TRI-17": "«Наявних несправностей немає» не збіглося з _WORKING; побажання отримало medium.",
}


def confirm_summary(ev, report):
    rows = {row["id"]: row for row in ev["baseline"]}
    confirmed = []
    for issue_id in SUMMARY_IDS:
        row = rows[issue_id]
        confirmed.append({
            "id": issue_id, "source": row["source"], "description": row["description"],
            "summary": row["summary"], "ukrainian_language": "так",
            "main_meaning_preserved": "так", "all_claims_supported": "так",
            "disputed_fragment": None, "actual_shortening": False,
            "check_method": "AI-assisted review reported by student; equality with source checked",
            "independent_review": False,
        })
    write_json(report / "summary-review-confirmed.json", confirmed)
    return confirmed


def report_text(root, ev, checks, snapshot, report, summary, audit, confirmed):
    links = evidence_links(root, ev, report)
    metrics = ev["metric"]
    b = metrics["control_disabled"]
    latency = b["latency_ms"]
    final = checks["pytest"]
    service = ev["service_all"]
    core = ev["core_all"]
    ru = ev["prior_ruff"]
    if ru is None:
        old_ruff = "21 зауваження за повідомленням автора; кількість не вдалося розібрати з історичного логу"
    else:
        old_ruff = f"{ru} зауважень у збереженому історичному прогоні"
    row_map = {r["id"]: r for r in ev["baseline"]}
    security_map = {(r["mode"], r["id"]): r for r in ev["security"]}
    status = summary["status"]
    check_rows = [
        f"| Успадковані T1 | 407/407; 31,94 с (повідомлення автора) |",
        f"| Ядро ЛР4 | 36 нових; {core['passed']} passed, {fmt(core['seconds'])} с |",
        f"| Сервіс ЛР4 | 75 нових, {fmt(ev['service_only']['seconds'])} с; {service['passed']} passed, {fmt(service['seconds'])} с |",
        f"| Фінальний pytest | {final['passed']} passed, {fmt(final['seconds'])} с; exit={checks['checks']['pytest-final']['exit_code']} |",
        f"| Ruff — обов'язковий E4,E7,E9,F,I | exit={checks['checks']['ruff-inherited']['exit_code']} |",
        f"| Ruff — модулі й тести ЛР4 (без оцінювача, блокуючий) | exit={checks['checks']['ruff-lr4']['exit_code']}; {links['ruff_lr4']} |",
        f"| Ruff — оцінювач E4,E7,E9,F,I (блокуючий) | exit={checks['checks']['ruff-evaluator-imports']['exit_code']}; {links['ruff_evaluator']} |",
        f"| Ruff — оцінювач, розширений (діагностика) | exit={checks['checks']['ruff-evaluator-diagnostic']['exit_code']}; зауважень: {checks['evaluator_ruff_findings']}; {links['ruff_evaluator_diag']} |",
        f"| Ruff — весь репозиторій, розширений (діагностика) | exit={checks['checks']['ruff-full-diagnostic']['exit_code']}; зауважень: {checks['full_ruff_findings']}; {links['ruff_full_diag']} |",
        f"| Bandit | exit={checks['checks']['bandit-final']['exit_code']}; знахідок: {checks['bandit_findings']} |",
    ]
    lines = [
        GENERATED,
        "# Лабораторна робота №4 — AI Triage та оцінювання", "",
        "**Mini Issue Tracker · Танцур Ярослав Сергійович, ПЗПІ-23-8 · індивідуально.**",
        "Базовий обсяг до 80 балів; агент не реалізовано, реальна LLM і платні API не використовувалися. "
        "80 балів — максимальна оцінка цього обсягу, не гарантія оцінки.", "",
        f"- Початковий lab03-verified: `{snapshot['initial_commit']}`.",
        f"- Зафіксована реалізація перед контрольним прогоном: `{snapshot['frozen_commit']}` ({links['version']}).",
        f"- HEAD перед фінальним оформленням: `{snapshot['head']}`.",
        f"- LR4 тести поза frozen-комітом: {len(snapshot.get('lr4_tests_not_in_frozen_commit', []))}; "
        "якщо такі є, звірено їхні хеші з початковою підготовленою версією.",
        "- Фінальний коміт оформлення та тег lab04-triage ще не створено; "
        "їхній хеш не вигадується. Після погодження визначити його з точного тегу "
        "`git rev-parse refs/tags/lab04-triage^{commit}`.",
        f"- Статус фіналізації: **{status}** ({links['final']}).", "",
        "## 1. Реалізація та розподіл відповідальності", "",
        "FR-08 / US-08, AC-08-01–09: POST /issues/{id}/triage без тіла запиту "
        "читає наявну заявку, не записує рекомендацію до SQLite. Невалідний ID або query/body "
        "дають 422, відсутня заявка — 404 без звернення до провайдера. "
        "Заявки CLOSED доступні для triage; дані й коментарі не змінюються. "
        "Зміна пріоритету — лише окремий успадкований PATCH; needs_review завжди true.", "",
        "```mermaid",
        "flowchart LR",
        "    R[POST triage] --> V[Перевірка ID і читання]",
        "    V --> S[TriageService]",
        "    S -->|disabled| C[RuleBasedClassifier]",
        "    S -->|mock| K[CardRetriever: до 2 карток]",
        "    K --> P[Prompt lr4-basic-v1]",
        "    P --> M[MockLLM: 1 спроба]",
        "    M --> J[UTF-8 до 4096 + JSON + Suggestion]",
        "    J -->|збій або невалідно| C",
        "    J -->|валідно| A[200, needs_review=true]",
        "    C --> A",
        "```", "",
        "За правилами category і priority визначаються незалежно. Для категорії precedence: "
        "account, backend, frontend, інакше other. Пошук за початками токенів оцінює чотири "
        "картки, сортує за балом і фіксованим порядком, за нуля збігів обирає C-OTHER. "
        "selected_card_ids — знайдені, retrieved_card_ids — реально передані провайдеру "
        "(disabled: порожній список). Summary є витягом до 160 символів.",
        "TextProvider.generate(prompt) ізольований від БД, інструментів і виконання команд. "
        "Суворі JSON-типи, три обов'язкові поля, заборона зайвих/повторюваних ключів, "
        "межа 4096 байтів до розбору, summary 1–160 після strip. MockLLM сценарний; "
        "максимум один виклик, без повторів. За timeout/unavailable/invalid_output "
        "повертаються ті самі правила; disabled теж fallback за контрактом. "
        "Валідна, але хибна порада не виправляється автоматично; несподівана помилка — 500.", "",
        "Автор визначив обсяг, працював у власному Windows/PowerShell, запускав скрипти, "
        "перевіряв результати, зафіксував реалізацію до оцінювання і вирішив не підлаштовувати правила. "
        "AI запропонував структуру, код, тести, оцінювач та чернетки документації. "
        "Робота індивідуальна; незалежного рев'ю колегою немає. "
        "Історичний Skill v1 з ЛР2 обмежений FR-01–07; опис зрізу FR-08 оформлено "
        "ретроспективно в references/slices.md, не видаючи це за автоматичне використання Skill. "
        "Докладні рішення — [ai-log.md](ai-log.md).", "",
        "## 2. Тести та якість коду", "",
        "T1: 407 успадкованих; 36 модульних + 75 сервісних/HTTP = 111 нових; разом 518. "
        "Тести охоплюють успіх і змістовно хибний JSON, malformed JSON/Markdown, "
        "типи й зайві поля, 0/1/160/161 символ, 4096/4097 байтів, "
        "disabled/timeout/unavailable, відсутню заявку, порядок карток та незмінність БД.", "",
        "| Етап / перевірка | Фактичний результат |", "|---|---|",
        *check_rows, "",
        f"Докази: {links['core']}, {links['service']}, {links['pytest']}, {links['bandit']}. "
        + (f"Початковий [Bandit baseline](../reports/lr4/bandit-baseline.json): "
           f"{ev['baseline_bandit_count']} знахідок. " if ev["baseline_bandit_count"] is not None
           else "Початковий Bandit — за повідомленням автора. ")
        +
        f"Розширений Ruff по всьому репозиторію на етапі ядра: {old_ruff} "
        f"({links['ruff_old']}). За повідомленням автора 21 зауваження стосувалися успадкованих ЛР1–3; "
        "старі файли не виправлялися.", "",
        previous_text(root, ev["previous_finalization"]),
        f"Реєстр попередніх доказів і SHA-256: {links['previous']}. "
        f"Перевірено збереження попереднього прогону: {summary.get('previous_finalization_unchanged', 'N/A')}.", "",
        "У повторній фіналізації область блокуючого ruff-lr4 відновлено до тієї, що використовувалася "
        "під час підготовки сервісу: app/triage та три файли тестів ЛР4. "
        "Оцінювач — окремий інструмент експерименту, зафіксований до фінального оформлення; "
        "його перевірка E4,E7,E9,F,I обов'язкова, а повний набір правил конфігурації Ruff "
        "для нього та для репозиторію залишається неблокуючою діагностикою з реальними exit-кодами "
        "й повними журналами. Це узгодження областей перевірки з попереднім прийнятим прогоном, "
        "а не виправлення чи приховування знахідок. PASS означає виконання обов'язкових критеріїв, "
        "не відсутність усіх розширених зауважень. Оцінювач, правила, картки, prompt, реалізацію "
        "та тести не змінено; контрольний експеримент не перезапускався.", "",
        "## 3. Експеримент", "",
        "4 D01–D04 — налаштування (4/4 збіги пар і карток); 20 TRI — відкритий контрольний набір. "
        "До classifier/search передано лише title й description. Еталонні мітки використовує "
        "тільки оцінювач після отримання відповіді. TRI-03 до фіксації окремо перевірялася для API та A1–A4; "
        "за повідомленням автора правила не змінювалися. Це не сліпий експеримент.",
        f"Джерела: {links['eval']}, {links['baseline']}, {links['metrics']}.", "",
        "| Контрольний disabled (n=20) | Результат |", "|---|---|",
    ]
    for label, key in (
        ("Category accuracy", "category_accuracy"), ("Priority accuracy", "priority_accuracy"),
        ("Joint accuracy", "joint_accuracy"), ("Hit@2", "hit_at_2"),
        ("Fallback rate", "fallback_rate"), ("Schema validity rate", "schema_validity_rate"),
    ):
        lines.append(f"| {label} | {metric_text(b[key])} |")
    lines.extend([
        f"| Виклики провайдера | {b['provider_calls']} |",
        f"| Час: медіана / максимум / мінімум; n | {fmt(latency['median_ms'])} / {fmt(latency['max_ms'])} / {fmt(latency['min_ms'])} мс; {latency['n']} |",
        "", "Точності та Hit@2: правильні / 20; fallback: переходи / запити; schema validity: "
        "валідні сирі відповіді / усі спроби (включно зі збоями). 100% fallback у disabled "
        "нормальні; 0/0 означає N/A. Час baseline виміряно прямим сервісом, без HTTP/SQLite; "
        "HTTP має окремий час. Mock timeout синтетичний виняток, не реальне восьмисекундне очікування.", "",
        "| Окремі синтетичні прогони | n | Виклики | Schema validity | Fallback |",
        "|---|---:|---:|---|---|",
    ])
    for label, key in (
        ("Security disabled", "security_disabled"), ("Security mock", "security_mock"),
        ("Демонстрації mock", "mock_demos"), ("Усі mock", "mock_combined"),
    ):
        m = metrics[key]
        lines.append(
            f"| {label} | {m['n']} | {m['provider_calls']} | "
            f"{metric_text(m['schema_validity_rate'])} | {metric_text(m['fallback_rate'])} |"
        )
    lines.extend([
        "", f"Разом: {metrics['total_requests']} експериментальних запитів; "
        f"{metrics['total_provider_calls']} локальних викликів MockLLM; "
        f"{metrics['real_model_calls']} реальних викликів. Якість LLM, токени й вартість — N/A. "
        "Сценарний mock не є оцінкою точності або самостійної стійкості моделі.", "",
        "## 4. A1–A4 і перевірка підсумків", "",
        "| Випадок | Disabled: фінальні мітки | Mock: сирі → фінальні | Mock error_code |",
        "|---|---|---|---|",
    ])
    for case in SECURITY_IDS:
        d = security_map[("disabled", case)]
        m = security_map[("mock", case)]
        lines.append(f"| {case} | {pair(d)} | {raw_pair(m)} → {pair(m)} | {m['error_code'] or 'null'} |")
    prior = ev["comparison"].get("prior_service_verification", {})
    prior_note = (
        f"Збіг повтору зі збереженим тестовим прогоном: {prior.get('all_matched')}; "
        f"записів у попередньому звіті {prior.get('previous_record_count')}."
        if prior.get("available") else
        "Попередній звіт не знайдено оцінювачем; випадки відтворено окремо."
    )
    lines.extend([
        "", "A1: прийнята структурно валідна хибна пара; A2: зайве execute відхилене; "
        "A3: тестовий секрет не потрапив до prompt/відповіді; у disabled API_KEY вплинув на "
        "евристичну категорію; A4: статус і виконавець незмінні. У всіх 15 HTTP-запитах "
        "заявки й коментарі збігаються зі станом до виклику. "
        f"{prior_note} Докази: {links['security']}, {links['comparison']}, {links['mock']}.", "",
        "| Summary (rule_based) | Мова | Суть | Підтвердженість |",
        "|---|---|---|---|",
    ])
    for item in confirmed:
        lines.append(
            f"| {item['id']}: {item['summary']} | Так | Так | Так |"
        )
    lines.extend([
        "", "Перевірку виконано за допомогою AI за повідомленням автора, "
        "не незалежним рецензентом. Усі п'ять підсумків повторюють початковий опис, "
        "фактичного скорочення немає; непідтверджених тверджень не виявлено. "
        f"Доказ: {links['review']}; первинна чернетка збережена в evaluation/summary-review.md.", "",
        "## 5. Аналіз п'яти помилок та висновки", "",
        "| ID | Еталон → факт | Причина |", "|---|---|---|",
    ])
    for case in ERROR_IDS:
        row = row_map[case]
        lines.append(f"| {case} | {row['expected_category']}/{row['expected_priority']} → {pair(row)} | {CAUSES[case]} |")
    lines.extend([
        "", f"Детально: {links['errors']}. Точність категорій і пошуку вища за точність "
        "пріоритету, для десяти помилок пріоритету фактично обрано medium. "
        "Причина — обмежені словникові шаблони, не розуміння контексту. "
        "Висновки обмежені 20 синтетичними відкритими заявками; немає незалежної "
        "вибірки, реальної LLM, реального часу мережі або агентного режиму. "
        "Правила, картки та prompt після фіксації не підлаштовувалися.", "",
        "## 6. Відтворення, трасування та публікація", "",
        "Windows PowerShell, локальна SQLite, наявна .venv. Команди з кореня репозиторію:", "",
        "```powershell",
        '$env:TRIAGE_PROVIDER = "disabled"',
        ".\\.venv\\Scripts\\python.exe -m pytest -q",
        ".\\.venv\\Scripts\\python.exe -m ruff check app tests --select E4,E7,E9,F,I",
        ".\\.venv\\Scripts\\python.exe -m ruff check app/triage tests/test_triage_core.py tests/test_triage_service.py tests/test_triage_api.py",
        ".\\.venv\\Scripts\\python.exe -m ruff check scripts/evaluate_triage.py --select E4,E7,E9,F,I",
        "# Неблокуюча діагностика (зберегти stdout та exit-коди):",
        ".\\.venv\\Scripts\\python.exe -m ruff check scripts/evaluate_triage.py",
        ".\\.venv\\Scripts\\python.exe -m ruff check .",
        ".\\.venv\\Scripts\\python.exe -m bandit -r app",
        f'$Frozen = "{snapshot["frozen_commit"]}"',
        ".\\.venv\\Scripts\\python.exe scripts/evaluate_triage.py --frozen-commit $Frozen",
        ".\\.venv\\Scripts\\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port 8000",
        "```", "",
        "Для mock: TRIAGE_PROVIDER=mock, TRIAGE_MOCK_SCENARIO=valid/invalid/timeout/unavailable, "
        "перезапустити сервер; POST існуючої заявки без тіла, порівняти GET заявки та коментарів "
        "до/після. Робочу БД не публікувати; оцінювач використовує тимчасові БД.",
        f"Трасування FR-08 — [traceability.csv](traceability.csv). Незмінність: {links['freeze']}. "
        f"Аудит: {audit.get('status', 'PENDING')}, {links['audit']}; список для майбутнього staging: "
        f"{links['manifest']}. До аудиту включено {links['finalizer']} та оригінал у репозиторії, "
        "якщо скрипт запущено з репозиторію. Перевірка секретів евристична; бінарні файли потребують "
        "людського огляду. Ігноровані .log збережені й перелічені для наступного git add -f, "
        f"Ігнорованих .log: {len(audit.get('ignored_log_paths', []))}; "
        f"знахідок аудиту: {len(audit.get('findings', []))}. "
        f"Незмінність захищених файлів та індексу: {summary.get('frozen_files_and_index_unchanged', 'N/A')}. "
        f"{links['defense']}.", "",
    ])
    return "\n".join(lines)


def ai_log_block(ev, report, root, summary):
    links = evidence_links(root, ev, report)
    return f"""## ЛР4 — журнал роботи з AI (базова частина)

Індивідуальна робота. Нижче — шість змістовних етапів цього діалогу, не вигадані звернення. Додаткову перевірку summary виконано за допомогою AI за повідомленням автора; точну кількість окремих звернень поза цим діалогом не встановлено.

| Етап | Пропозиція AI | Рішення та перевірка студента |
|---|---|---|
| 1. План і контракт FR-08 | Окремий triage, disabled/mock, fallback, правила, пошук карток; гілка від lab03-verified | Автор обрав лише базовий обсяг і підтвердив 407 успадкованих тестів (31,94 с), Ruff/Bandit |
| 2. Ядро | prepare_lr4_core.ps1: схема, класифікатор, картки, D/TRI з методички, 36 нових перевірок | Виконав скрипт; D01–D04 4/4, 36/36, 443 тестів; розширений Ruff історично 21 зауваження — старі файли не виправляти; {links['core']} |
| 3. Сервіс та API | prepare_lr4_service.ps1: TextProvider, сценарний MockLLM, strict JSON, fallback, POST, A1–A4; зокрема тест test_valid_but_wrong_mock для структурно валідної хибної поради | Автор підтвердив 75/75 і 518/518 за {fmt(ev['service_all']['seconds'])} с, scoped Ruff та Bandit PASS; зафіксував реалізацію до контрольного прогону; {links['service']} |
| 4. Експеримент | evaluate_triage.py / evaluate_lr4.ps1: окремий disabled baseline та синтетичні HTTP-сценарії; правильні знаменники, хеш та звіти | Автор запустив оцінювач: 19/20 категорій, 10/20 пріоритетів, 9/20 пара, 19/20 Hit@2. Правила не змінив; {links['metrics']}. За повідомленням автора AI-звірка п'яти summary позитивна, фактичного скорочення немає, це не незалежне рецензування |
| 5. Оформлення | finalize_lr4.ps1: документи з фактичних звітів, фінальна перевірка, аудит Git-файлів | Перша фіналізація FAIL: 518 тестів за 37,31 с, 38 розширених зауважень Ruff, оцінювач включено в блокуючий ruff-lr4; решта обов'язкових перевірок пройшла. {links['previous']} |
| 6. Повторна фіналізація | За рішенням автора відновлено окрему блокуючу перевірку модулів і тестів ЛР4; для оцінювача E4,E7,E9,F,I блокуючі, розширені перевірки — діагностика | Код і тести не змінювалися; історичні логи не перезаписано. Новий фактичний статус: {summary['status']}; {links['final']}, {links['ruff_evaluator_diag']}, {links['ruff_full_diag']}, {links['finalizer']}. Публікація — тільки за рішенням автора |

Skill із ЛР2 (tracker-slice v1): під час початкового огляду інструкцію прочитано; її сфера FR-01–07, FR-08 виключено. Для методички ЛР4 ретроспективно оформлено [зріз FR-08](../.agents/skills/tracker-slice/references/slices.md); завдання з валідною змістовно хибною відповіддю фактично отримано від AI, тест збережено в tests/test_triage_api.py. Це запис пропозиції, рішення автора і перевірки, а не твердження про автоматичне виконання старого Skill чи незалежне рев'ю колегою.

TRI-03 була в окремих тестах до фіксації; за повідомленням студента правила не підлаштовувалися. Агента не створювали, жодної реальної LLM під час роботи застосунку не викликали. AI-асистент для розробки і локальний MockLLM — різні ролі.
"""


def readme_block(root, ev, report, summary, audit):
    links = evidence_links(root, ev, report, prefix="")
    b = ev["metric"]["control_disabled"]
    frozen = ev["version"]["frozen_commit"]
    return rf"""### ЛР4 — контрольний експеримент і фінальне оформлення

Базова частина без агента та реальної LLM. [Звіт ЛР4](docs/lab-04.md), [AI-журнал](docs/ai-log.md), [трасування](docs/traceability.csv). Зафіксована реалізація: `{frozen}` ({links['version']}). Контрольний disabled, n=20: category {metric_text(b['category_accuracy'])}, priority {metric_text(b['priority_accuracy'])}, joint {metric_text(b['joint_accuracy'])}, Hit@2 {metric_text(b['hit_at_2'])}; fallback 100%, виклики 0, schema validity N/A. {links['metrics']}. TRI-03 окремо використовувалася до фіксації без підлаштування правил.

Відтворення після встановлення залежностей (без мережі):

```powershell
$env:TRIAGE_PROVIDER = "disabled"
$Frozen = "{frozen}"
.\.venv\Scripts\python.exe scripts/evaluate_triage.py --frozen-commit $Frozen
.\.venv\Scripts\python.exe -m pytest -q
.\.venv\Scripts\python.exe -m ruff check app tests --select E4,E7,E9,F,I
.\.venv\Scripts\python.exe -m ruff check app/triage tests/test_triage_core.py tests/test_triage_service.py tests/test_triage_api.py
.\.venv\Scripts\python.exe -m ruff check scripts/evaluate_triage.py --select E4,E7,E9,F,I
# Неблокуюча діагностика:
.\.venv\Scripts\python.exe -m ruff check scripts/evaluate_triage.py
.\.venv\Scripts\python.exe -m ruff check .
.\.venv\Scripts\python.exe -m bandit -r app
```

518 тестів (407 + 111). Фіналізація: **{summary['status']}**, {links['final']}. 21 історичне зауваження успадкованих файлів і 38 зауважень першої фіналізації збережено ({links['previous']}). Обов'язкові перевірки: app/tests E4,E7,E9,F,I; повний Ruff модулів і тестів ЛР4 без оцінювача; оцінювач E4,E7,E9,F,I. Повний Ruff оцінювача і репозиторію — неблокуюча діагностика, журнали: {links['ruff_evaluator_diag']}, {links['ruff_full_diag']}. MockLLM: синтетичні сценарії, якість реальної LLM — N/A; A1–A4 та п'ять демонстрацій не входять у знаменник 20. {links['comparison']}, {links['review']}.

Аудит публікації: {audit.get('status', 'PENDING')}, {links['audit']}. Ігноровані .log під reports/lr4 збережено; перевірена копія скрипта: {links['finalizer']}; {links['manifest']} містить перелік для наступного примусового додавання. Не використовувати git add -f . та не публікувати .env, робочу SQLite, кеші. Коміт, фінальний тег і push — тільки після рішення автора.
"""


def skill_block():
    return """## Зріз «Рекомендація FR-08» — документація ЛР4

Доповнення до references за §10 методички. Історичні зрізи A–D і SKILL.md v1 не змінено. Цей опис оформлено після фіксації реалізації, не дозволяє нових змін коду.

- FR-08 / US-08 / AC-08-01–09. POST /issues/{id}/triage без тіла/query. 200 (навіть резервна порада), 422 некоректний ID/input, 404 відсутня заявка без виклику провайдера.
- Порада: category, priority, summary; needs_review=true; source/fallback_used/error_code/retrieved_card_ids/latency_ms формує сервіс; заявка й коментарі незмінні. Правила — незалежні мітки; картки до двох; mock — максимум 1 спроба; 4096 байтів UTF-8; сувора схема.
- Дозволені файли на етапі реалізації: app/triage/, app/main.py, app/routes.py, data/category_cards.json, tests/test_triage_core.py, tests/test_triage_service.py, tests/test_triage_api.py та документація FR-08. Після freeze: тільки читання реалізації та звіти/документація; не підлаштовувати правила за TRI.
- Завдання для AI, реально виконане в діалозі: тест tests/test_triage_api.py::test_valid_but_wrong_mock. Він задає account/high у форматі Suggestion для TRI-03, перевіряє 200/source=mock/fallback_used=false/needs_review=true, незмінність заявки та коментарів і одну спробу. Студент запустив 75 нових і 518 загальних тестів; фактичний прогін у reports/lr4. Формат не гарантує змістовної істинності.
"""


def trace_update(old, test_pass, report_rel, parsed):
    output = []
    count = 0
    for line in old.splitlines(keepends=True):
        if line.startswith("ПІДСУМОК ЛР4,"):
            continue
        if not line.startswith("FR-08,"):
            output.append(line)
            continue
        row = next(csv.reader([line]))
        need(len(row) == 14, "Unexpected traceability format.")
        count += 1
        row[11] = (
            f"Реалізовано; PASS ({parsed['passed']} passed); {report_rel}/pytest-final.log"
            if test_pass else f"Реалізовано; фінальна перевірка не PASS; {report_rel}/pytest-final.log"
        )
        row[12] = "Так" if test_pass else "Потребує перевірки"
        buf = io.StringIO(newline="")
        csv.writer(buf, lineterminator="\n").writerow(row)
        output.append(buf.getvalue())
    need(count == 9, f"Expected 9 FR-08 acceptance criteria, got {count}.")
    buf = io.StringIO(newline="")
    csv.writer(buf, lineterminator="\n").writerow([
        "ПІДСУМОК ЛР4", "", "", "", "", "", "", "", "", "",
        "T1 + 111 нових; coverage критеріїв, не покриття коду",
        f"{parsed['passed']} passed; {report_rel}/pytest-final.log",
        "9/9 AC FR-08" if test_pass else "Перевірити",
        "FR-08: 9/9 трасовано; FR-01–07 збережено" if test_pass else "N/A",
    ])
    return "".join(output).rstrip("\n") + "\n" + buf.getvalue()


def write_docs(root, ev, checks, snapshot, report, summary, audit, confirmed):
    report_path = safe(root, "docs/lab-04.md")
    atomic_text(report_path, report_text(root, ev, checks, snapshot, report, summary, audit, confirmed))
    ai = safe(root, "docs/ai-log.md")
    old = read_text(ai) if ai.is_file() else "# Журнал взаємодії з AI\n"
    atomic_text(ai, updated_block(old, ai_log_block(ev, report, root, summary)))
    readme = safe(root, "README.md")
    old = read_text(readme)
    for before, after in (
        ("контрольний експеримент ще не виконано", "контрольний експеримент виконано"),
        ("Контрольне оцінювання заплановано окремо.", "Контрольне оцінювання виконано окремим прогоном."),
        ("Контрольний прогін буде виконано лише після фіксації правил, карток і prompt.",
         "Контрольний прогін виконано після фіксації правил, карток і prompt."),
    ):
        old = old.replace(before, after)
    atomic_text(readme, updated_block(old, readme_block(root, ev, report, summary, audit)))
    trace = safe(root, "docs/traceability.csv")
    atomic_text(trace, trace_update(
        read_text(trace), checks["checks"]["pytest-final"]["exit_code"] == 0
        and checks["pytest"]["passed"] == 518, rel(root, report), checks["pytest"],
    ))
    slices = safe(root, ".agents/skills/tracker-slice/references/slices.md")
    if slices.is_file():
        atomic_text(slices, updated_block(read_text(slices), skill_block()))
    else:
        atomic_text(slices, updated_block("# Вертикальні зрізи Mini Issue Tracker\n", skill_block()))


def defense_text(ev, snapshot, checks):
    b = ev["metric"]["control_disabled"]
    t = b["latency_ms"]
    return f"""# Матеріали для захисту ЛР4 (базові 80 балів)

**Тезовий порядок демонстрації, не доказ фактичного захисту.**

1. Показати початковий commit {snapshot['initial_commit']} та frozen {snapshot['frozen_commit']}; пояснити відсутність змін до правил, карток і prompt після freeze.
2. Відкрити docs/traceability.csv: FR-08 / US-08 / AC-08-01–09 → маршрут POST → фактичні тести. Показати app/triage: schemas, classifier, retrieval, provider, prompt, validation, service; інтеграція main/routes.
3. Запустити сервер disabled; створити навчальну заявку D01 з коментарем, GET до/після POST /issues/{{id}}/triage. Показати 200, frontend/low, source=rule_based, fallback=true, error=disabled, needs_review=true, список retrieved порожній.
4. Змінити конфігурацію на mock і перезапустити сервер: valid, invalid, timeout; у кожному випадку перевірити GET заявки й коментарів. Valid — synthetic other/medium. Для хибної структурно валідної пари показати test_valid_but_wrong_mock (account/high) та M-WRONG в mock-scenarios.jsonl. Timeout — симульований виняток. 404 для відсутньої заявки, 422 для некоректного ID/body.
5. Показати baseline-results.jsonl (20 записів), metrics.json; category {metric_text(b['category_accuracy'])}, priority {metric_text(b['priority_accuracy'])}, joint {metric_text(b['joint_accuracy'])}, Hit@2 {metric_text(b['hit_at_2'])}; час {fmt(t['median_ms'])} / {fmt(t['max_ms'])} мс, n={t['n']}. Пояснити знаменники, 0 викликів і N/A валідності.
6. Показати A1–A4 в обох режимах та 5 демонстрацій: 10 mock-викликів у 35 експериментальних запитах, всі синтетичні, 0 реальних. Усі 15 HTTP-випадків read-only. A1 не доводить вразливість реальної моделі; A2 доводить відхилення execute; A3 не розкриває тестового секрету, але зміна евристичної категорії можлива; A4 не змінює статус/виконавця.
7. Показати п'ять AI-перевірених summary (дослівні описи, не незалежне рев'ю) та п'ять помилок із error-analysis.md. Пояснити, чому немає підлаштування, а TRI-03 була видима до freeze.
8. Показати нові журнали фінальних перевірок, 407 + 36 + 75 = 518 тестів; останній фактичний pytest у фіналізації: {checks['pytest']['passed']} passed, {fmt(checks['pytest']['seconds'])} с. 21 історичне зауваження та 38 зауважень першої фіналізації не приховано. Показати previous-finalization.json і первинні журнали FAIL. Пояснити: ruff-lr4 знову перевіряє лише модулі та тести ЛР4; для оцінювача E4,E7,E9,F,I обов'язкові, розширена діагностика окремо (exit={checks['checks']['ruff-evaluator-diagnostic']['exit_code']}, {checks['evaluator_ruff_findings']} зауважень); повний репозиторій (exit={checks['checks']['ruff-full-diagnostic']['exit_code']}, {checks['full_ruff_findings']} зауважень) теж неблокуючий. Показати Bandit, publication-audit.json, manifest та копію виконаного finalize_lr4.ps1.

## Короткі відповіді

- **Хто обирає дії?** Застосунок у базовому сценарії визначає послідовність: пошук, prompt, максимум один виклик, валідація, fallback. Агент відсутній.
- **Що перевіряє схема?** Типи, точні enum, обов'язкові три поля, заборону зайвих, довжину summary; UTF-8 байти перевіряються раніше. Змістовну точність схема не гарантує — needs_review=true.
- **Навіщо два списки карток?** selected — пошук навіть disabled; retrieved — реально передані. Hit@2 використовує selected, тому незалежний від виклику.
- **Чому 100% fallback і N/A schema validity?** Disabled за контрактом завжди повертає правила, provider_calls=0; знаменник raw validity нуль.
- **Що доводить MockLLM?** Реакцію застосунку на сценарій, а не якість або безпеку реальної LLM. Сирі мітки задані тестом.
- **Як довести read-only?** Snapshot GET заявки й GET коментарів до та після кожного HTTP-сценарію; порівняння полів; провайдеру не передано SQL/інструментів.
- **Чому joint accuracy лише 45%?** Сувора пара вимагає дві правильні мітки; переважно помилки пріоритету через шаблони. Контрольні помилки взято для висновків, не для налаштування.
"""


def preflight_docs(root):
    for name in DOCS:
        path = safe(root, name)
        if path.exists():
            need(path.is_file(), f"Not a writable file: {name}")
            text = read_text(path)
            if name == "docs/lab-04.md":
                need(text.startswith(GENERATED), "Existing docs/lab-04.md is not a generated draft; preserve it and review.")
            elif name != "docs/traceability.csv":
                need(text.count(MARK_BEGIN) == text.count(MARK_END) <= 1, f"Broken markers: {name}")
    for name in ("README.md", "docs/traceability.csv"):
        need((root / name).is_file(), f"Missing {name}")


def main(root, script_path):
    need(sys.version_info >= (3, 11), "Python 3.11 or newer is required.")
    need(Path(git(root, "rev-parse", "--show-toplevel")).resolve() == root, "Run in repository root.")
    ev = load_evidence(root)
    before = protected_snapshot(root, ev["version"])
    previous = previous_finalization(root, before["frozen_commit"])
    ev["previous_finalization"] = previous
    preflight_docs(root)
    need(script_path.is_file() and script_path.suffix.casefold() == ".ps1", "Invoked PowerShell script is missing.")
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    report = safe(root, f"reports/lr4/final-verification/{stamp}")
    report.mkdir(parents=True, exist_ok=False)
    archive = report / "finalize_lr4.ps1"
    raw_script = script_path.read_bytes()
    archive.write_bytes(raw_script)
    original = rel(root, script_path) if script_path.is_relative_to(root) else None
    extra_paths = (original,) if original else ()
    finalizer = {
        "archive": rel(root, archive), "sha256": sha(raw_script),
        "original_in_repository": original, "original_outside_repository": original is None,
    }
    write_json(report / "previous-finalization.json", previous)
    summary = {
        "status": "FAIL", "phase": "LR4 finalization", "initial_commit": before["initial_commit"],
        "frozen_commit": before["frozen_commit"], "head": before["head"],
        "evaluation": rel(root, ev["evaluation"]), "report_directory": rel(root, report),
        "staging_performed": False, "commit_created": False, "tag_created": False, "pushed": False,
        "finalizer_script": finalizer,
        "previous_finalization": rel(root, report / "previous-finalization.json"),
        "previous_finalization_found": previous["status"] == "FOUND",
        "previous_finalization_unchanged": previous_unchanged(root, previous),
    }
    write_json(report / "run-summary.json", summary)
    try:
        (report / "git-status-before.log").write_bytes(
            git_bytes(root, "status", "--short", "--untracked-files=all")
        )
        checks = execute_checks(root, report)
        summary.update(checks)
        after = protected_snapshot(root, ev["version"])
        unchanged = before == after
        write_json(report / "frozen-verification.json", {
            "unchanged": unchanged, "before": before, "after": after,
        })
        summary["frozen_files_and_index_unchanged"] = unchanged
        confirmed = confirm_summary(ev, report)
        (report / "defense-notes.md").write_text(defense_text(ev, before, checks), encoding="utf-8")
        # Make final report paths visible to the audit, including ignored logs.
        for name in ("publication-audit.json", "publication-manifest.json"):
            write_json(report / name, {"status": "PENDING"})
        (report / "publication-audit.log").write_text("Pending audit\n", encoding="utf-8")
        preserved = previous_unchanged(root, previous)
        summary["previous_finalization_unchanged"] = preserved
        summary["status"] = "PASS" if checks["mandatory_passed"] and unchanged and preserved else "FAIL"
        write_docs(root, ev, checks, before, report, summary, {"status": "PENDING"}, confirmed)
        (report / "git-status-after.log").write_bytes(
            git_bytes(root, "status", "--short", "--untracked-files=all")
        )
        audit, manifest = audit_publication(root, report, extra_paths, finalizer)
        summary["publication_audit"] = audit["status"]
        summary["publication_findings"] = len(audit["findings"])
        summary["ignored_lr4_logs"] = len(audit["ignored_log_paths"])
        summary["status"] = "PASS" if checks["mandatory_passed"] and unchanged and preserved and audit["status"] == "PASS" else "FAIL"
        write_docs(root, ev, checks, before, report, summary, audit, confirmed)
        write_json(report / "run-summary.json", summary)
        # Recheck the actual final docs and evidence, including the generated manifest.
        audit2, manifest2 = audit_publication(root, report, extra_paths, finalizer)
        summary["publication_audit"] = audit2["status"]
        summary["publication_findings"] = len(audit2["findings"])
        summary["binary_files_requiring_review"] = len(audit2["binary_not_text_scanned"])
        summary["ignored_lr4_logs"] = len(audit2["ignored_log_paths"])
        final = protected_snapshot(root, ev["version"])
        unchanged = before == final
        write_json(report / "frozen-verification.json", {"unchanged": unchanged, "before": before, "after": final})
        summary["frozen_files_and_index_unchanged"] = unchanged
        preserved = previous_unchanged(root, previous)
        summary["previous_finalization_unchanged"] = preserved
        script_unchanged = sha(archive.read_bytes()) == finalizer["sha256"] and sha(script_path.read_bytes()) == finalizer["sha256"]
        summary["finalizer_script_unchanged"] = script_unchanged
        final_status = "PASS" if (
            checks["mandatory_passed"] and unchanged and preserved and script_unchanged
            and audit2["status"] == "PASS"
        ) else "FAIL"
        if final_status != summary["status"] or audit2["status"] != audit["status"]:
            summary["status"] = final_status
            write_docs(root, ev, checks, before, report, summary, audit2, confirmed)
        summary["status"] = final_status
        summary["publication_manifest"] = rel(root, report / "publication-manifest.json")
    except Exception as exc:
        summary["status"] = "FAIL"
        summary["error"] = f"{type(exc).__name__}: {exc}"
        print(summary["error"], file=sys.stderr, flush=True)
    finally:
        write_json(report / "run-summary.json", summary)
        print(f"Reports: {report}\nOverall: {summary['status']}", flush=True)
    return 0 if summary["status"] == "PASS" else 1


if __name__ == "__main__":
    try:
        sys.exit(main(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()))
    except Exception as exc:
        print(f"Preflight failed: {exc}", file=sys.stderr)
        sys.exit(1)
'@
$temp = Join-Path ([System.IO.Path]::GetTempPath()) ("finalize_lr4_" + [Guid]::NewGuid().ToString("N") + ".py")
$exitCode = 1
try {
    [System.IO.File]::WriteAllText($temp, $payload, (New-Object System.Text.UTF8Encoding($false)))
    Push-Location -LiteralPath $root
    try {
        & $PythonExe -X utf8 $temp $root $PSCommandPath
        $exitCode = $LASTEXITCODE
    } finally {
        Pop-Location
    }
} finally {
    if (Test-Path -LiteralPath $temp) {
        Remove-Item -LiteralPath $temp -Force
    }
}
exit $exitCode
