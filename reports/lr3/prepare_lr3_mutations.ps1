# Windows PowerShell 5.1 / PowerShell 7
# Run from the root of mini_issue_trackerlab. Local lab only.
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

function Invoke-GitChecked {
    & git @args
    if ($LASTEXITCODE -ne 0) {
        throw "Git failed (exit $LASTEXITCODE): $($args -join ' ')"
    }
}

function Invoke-PythonChecked {
    & $script:Python @args
    if ($LASTEXITCODE -ne 0) {
        throw "Python failed (exit $LASTEXITCODE): $($args -join ' ')"
    }
}

$R0 = "2ec7434f5261057696cb43ff1b19cbba6c269253"
$T1 = "7ba78e5eeea436264f4d9b219b56fd4c16ec75b7"
$ExpectedT1Tree = "625ab8ca1cfff771641945589ffefc8553fe07e1"

$Root = (Invoke-GitChecked rev-parse --show-toplevel).Trim()
$Python = Join-Path $Root ".venv\Scripts\python.exe"
$Reports = Join-Path $Root "reports\lr3"
$WorkRoot = Join-Path (Split-Path $Root -Parent) "mini_issue_trackerlab-lr3-worktrees"
$Helper = Join-Path $Reports "lr3_mutation_helper.py"
$Manifest = Join-Path $Reports "mutation-hashes.csv"

if ((Invoke-GitChecked -C $Root branch --show-current).Trim() -ne "lab03-testing") {
    throw "Switch to lab03-testing before running this script."
}
if ((Invoke-GitChecked -C $Root rev-parse HEAD).Trim() -ne $T1) {
    throw "Integration HEAD is not the frozen T1 commit."
}
if ((Invoke-GitChecked -C $Root rev-parse 'lab02-implemented^{commit}').Trim() -ne $R0) {
    throw "lab02-implemented does not match R0."
}
if ((Invoke-GitChecked -C $Root rev-parse "${T1}:tests").Trim() -ne $ExpectedT1Tree) {
    throw "T1 tree does not match the frozen tests."
}
$T0Tree = (Invoke-GitChecked -C $Root rev-parse "${R0}:tests").Trim()

if (@(Invoke-GitChecked -C $Root diff --name-only $R0 $T1 -- app requirements-lock.txt).Count -ne 0) {
    throw "App or dependency lock differs between R0 and T1."
}
if (@(Invoke-GitChecked -C $Root status --porcelain --untracked-files=no).Count -ne 0) {
    throw "Commit/stash your tracked working changes yourself before running."
}
if (@(Invoke-GitChecked -C $Root status --porcelain -- app tests requirements-lock.txt).Count -ne 0) {
    throw "App, tests or the lock file have local changes."
}
if (-not (Test-Path -LiteralPath $Python -PathType Leaf)) {
    throw "Existing .venv Python was not found."
}
$PythonVersion = (& $Python --version)
if ($LASTEXITCODE -ne 0 -or $PythonVersion -ne "Python 3.11.9") {
    throw "Expected Python 3.11.9 in the existing .venv; observed $PythonVersion."
}

$Cards = @(
    [pscustomobject]@{ Name = "M1"; Branch = "lab03-m1"; File = "app/services.py" }
    [pscustomobject]@{ Name = "M2"; Branch = "lab03-m2"; File = "app/routes.py" }
    [pscustomobject]@{ Name = "M3"; Branch = "lab03-m3"; File = "app/database.py" }
)

# No force, no reset, no deletion and no overwriting existing evidence.
if (Test-Path -LiteralPath $Helper) { throw "Existing helper: $Helper" }
if (Test-Path -LiteralPath $Manifest) { throw "Existing manifest: $Manifest" }
foreach ($Card in $Cards) {
    $Work = Join-Path $WorkRoot $Card.Name
    if (Test-Path -LiteralPath $Work) {
        throw "Existing worktree path: $Work"
    }
    & git -C $Root show-ref --verify --quiet "refs/heads/$($Card.Branch)"
    if ($LASTEXITCODE -eq 0) { throw "Existing branch: $($Card.Branch)" }
    if ($LASTEXITCODE -ne 1) { throw "Could not check branch $($Card.Branch)" }

    foreach ($Name in @("control-r0-$($Card.Name).json",
                        "control-$($Card.Name).json",
                        "mutation-$($Card.Name).patch")) {
        if (Test-Path -LiteralPath (Join-Path $Reports $Name)) {
            throw "Existing evidence: $Name"
        }
    }
}

New-Item -ItemType Directory -Force -Path $Reports, $WorkRoot | Out-Null

# This helper is saved outside tests/. It does not modify the frozen tests.
$HelperCode = @'
import json
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

def replace_once(text, old, new):
    if text.count(old) != 1:
        raise RuntimeError("Expected exactly one matching source fragment")
    return text.replace(old, new, 1)

def mutate(root, name):
    paths = {"M1": "app/services.py", "M2": "app/routes.py",
             "M3": "app/database.py"}
    path = root / paths[name]
    raw = path.read_bytes()
    eol = "\r\n" if b"\r\n" in raw else "\n"
    text = raw.decode("utf-8").replace("\r\n", "\n")
    if name == "M1":
        text = replace_once(text, '    "CLOSED": set(),',
                            '    "CLOSED": {"OPEN"},')
    elif name == "M2":
        text = replace_once(text,
            "from fastapi.routing import APIRoute\n",
            "from fastapi.routing import APIRoute\nfrom pydantic import ValidationError\n")
        old = "                return await original_handler(request)"
        new = """                # M2: premature commit before full payload validation.
                if self.path == "/issues/{id}" and request.method == "PATCH":
                    body = await request.json()
                    assignee = body.get("assignee_id")
                    if (
                        type(assignee) is int
                        and assignee > 2
                        and "priority" in body
                    ):
                        try:
                            partial = IssueUpdate.model_validate(
                                {
                                    key: value
                                    for key, value in body.items()
                                    if key != "assignee_id"
                                }
                            )
                            issue_id = parse_issue_id(request.path_params["id"])
                            update_issue(
                                request.app.state.db_path,
                                issue_id,
                                IssueUpdate(priority=partial.priority),
                            )
                        except (
                            ValidationError,
                            InputValidationError,
                            IssueNotFoundError,
                            IssueClosedError,
                            sqlite3.Error,
                        ):
                            pass

                return await original_handler(request)"""
        text = replace_once(text, old, new)
    else:
        old = """        cursor = connection.execute(
            \"\"\"
            INSERT INTO issues (
                title,
                description,
                priority,
                status,
                assignee_id,
                created_at
            )
            VALUES (?, ?, ?, ?, NULL, ?)
            \"\"\",
            (
                title,
                description,"""
        new = """        cursor = connection.execute(
            f\"\"\"
            INSERT INTO issues (
                title,
                description,
                priority,
                status,
                assignee_id,
                created_at
            )
            VALUES ('{title}', ?, ?, ?, NULL, ?)
            \"\"\",
            (
                description,"""
        text = replace_once(text, old, new)
    path.write_bytes(text.replace("\n", eol).encode("utf-8"))

def control(root, name, mode, sha, output):
    sys.path.insert(0, str(root))
    from fastapi.testclient import TestClient
    from app.main import create_app

    report = {"card": name, "version": mode, "commit": sha, "events": []}

    def require(condition, message):
        if not condition:
            raise AssertionError(message)

    try:
        with TemporaryDirectory(prefix=f"lr3-{name.lower()}-") as tmp:
            with TestClient(create_app(Path(tmp) / "control.db")) as client:
                def send(method, path, body=None):
                    options = {} if body is None else {"json": body}
                    response = client.request(method, path, **options)
                    try:
                        data = response.json()
                    except ValueError:
                        data = response.text
                    report["events"].append({
                        "method": method, "path": path, "request": body,
                        "status": response.status_code, "response": data,
                    })
                    return response.status_code, data

                require(send("GET", "/health") == (200, {"status": "ok"}),
                        "Health check failed")

                if name == "M1":
                    code, issue = send("POST", "/issues", {"title": "Status control"})
                    require(code == 201, "Create failed")
                    path = f"/issues/{issue['id']}"
                    code, closed = send("PATCH", path + "/status", {"status": "CLOSED"})
                    require(code == 200 and closed["status"] == "CLOSED", "Close failed")
                    code, result = send("PATCH", path + "/status", {"status": "OPEN"})
                    read_code, after = send("GET", path)
                    if mode == "R0":
                        require(code == 409 and result["error"]["code"] ==
                                "INVALID_STATUS_TRANSITION", "Expected 409")
                        expected = closed
                    else:
                        require(code == 200, "Expected illegal reopening to succeed")
                        expected = {**closed, "status": "OPEN"}
                        require(result == expected, "Unexpected reopen response")
                    require(read_code == 200 and after == expected, "Wrong stored issue")
                elif name == "M2":
                    code, users = send("GET", "/users")
                    require(code == 200 and 1 in {u["id"] for u in users}
                            and 999 not in {u["id"] for u in users}, "Invalid fixture")
                    code, issue = send("POST", "/issues",
                                       {"title": "Atomicity control", "priority": "medium"})
                    require(code == 201 and issue["priority"] == "medium", "Create failed")
                    path = f"/issues/{issue['id']}"
                    code, assigned = send("PATCH", path, {"assignee_id": 1})
                    require(code == 200 and assigned == {**issue, "assignee_id": 1},
                            "Assignment failed")
                    code, before = send("GET", path)
                    require(code == 200 and before == assigned, "Unexpected initial state")
                    code, error = send("PATCH", path,
                                       {"priority": "high", "assignee_id": 999})
                    read_code, after = send("GET", path)
                    require(code == 422 and error["error"]["code"] == "VALIDATION_ERROR",
                            "Expected 422 validation error")
                    expected = before if mode == "R0" else {**before, "priority": "high"}
                    require(read_code == 200 and after == expected,
                            "Wrong state after rejected PATCH")
                else:
                    code, ordinary = send("POST", "/issues", {"title": "Save button"})
                    require(code == 201 and ordinary["title"] == "Save button",
                            "Ordinary title failed")
                    require(send("GET", f"/issues/{ordinary['id']}") == (200, ordinary),
                            "Ordinary title round trip failed")
                    title = "O'Brien"
                    code, apostrophe = send("POST", "/issues", {"title": title})
                    if mode == "R0":
                        require(code == 201 and apostrophe["title"] == title,
                                "Valid apostrophe title was rejected or changed")
                        require(send("GET", f"/issues/{apostrophe['id']}") == (200, apostrophe),
                                "Apostrophe round trip failed")
                    else:
                        require(code == 500 and apostrophe["error"]["code"] == "INTERNAL_ERROR",
                                "Expected title persistence error")
                        require(send("GET", "/issues") == (200, [ordinary]),
                                "Unexpected row after failed POST")
        report["result"] = "PASS"
    except Exception as exc:
        report["result"] = "FAIL"
        report["error"] = f"{type(exc).__name__}: {exc}"
    output.write_text(json.dumps(report, ensure_ascii=True, indent=2) + "\n",
                      encoding="utf-8")
    print(f"{name} {mode}: {report['result']} ({output})")
    if report["result"] != "PASS":
        raise SystemExit(1)

if __name__ == "__main__":
    action, name, root = sys.argv[1:4]
    root = Path(root).resolve()
    if action == "patch":
        mutate(root, name)
    elif action == "control":
        mode, sha, output = sys.argv[4:7]
        control(root, name, mode, sha, Path(output))
    else:
        raise ValueError(action)

'@
$HelperCode | Set-Content -LiteralPath $Helper -Encoding UTF8

foreach ($Card in $Cards) {
    $Name = $Card.Name
    $Work = Join-Path $WorkRoot $Name
    Write-Host ""
    Write-Host "=== $Name : $($Card.Branch) ==="

    Invoke-GitChecked -C $Root worktree add -b $Card.Branch $Work $R0

    $WorkHead = (Invoke-GitChecked -C $Work rev-parse HEAD).Trim()
    if ($WorkHead -ne $R0) { throw "$Name did not start at R0." }
    if ((Invoke-GitChecked -C $Work rev-parse 'HEAD:tests').Trim() -ne $T0Tree) {
        throw "$Name does not contain original T0."
    }

    # Independent preflight control on unchanged R0.
    $BaselineControl = Join-Path $Reports "control-r0-$Name.json"
    Invoke-PythonChecked $Helper control $Name $Work R0 $R0 $BaselineControl

    # Exact replacement with guards; one application file only.
    Invoke-PythonChecked $Helper patch $Name $Work
    $Changed = @(Invoke-GitChecked -C $Work diff --name-only $R0)
    if ($Changed.Count -ne 1 -or $Changed[0] -ne $Card.File) {
        throw "$Name changed unexpected tracked files."
    }
    Invoke-GitChecked -C $Work diff --check
    Invoke-PythonChecked -m compileall -q (Join-Path $Work "app")

    # Local experimental commit; never edit integration or push.
    Invoke-GitChecked -C $Work add -- $Card.File
    Invoke-GitChecked -C $Work commit -m "experiment(lr3): controlled mutation $Name"
    $Commit = (Invoke-GitChecked -C $Work rev-parse HEAD).Trim()
    $Parent = (Invoke-GitChecked -C $Work rev-parse 'HEAD^').Trim()
    $TestsTree = (Invoke-GitChecked -C $Work rev-parse 'HEAD:tests').Trim()
    if ($Parent -ne $R0 -or $TestsTree -ne $T0Tree) {
        throw "$Name has an unexpected parent or changed T0 tree."
    }
    $CommittedFiles = @(Invoke-GitChecked -C $Work diff --name-only $R0 $Commit)
    if ($CommittedFiles.Count -ne 1 -or $CommittedFiles[0] -ne $Card.File) {
        throw "$Name commit includes unexpected files."
    }

    $Patch = Join-Path $Reports "mutation-$Name.patch"
    Invoke-GitChecked -C $Work diff --binary "--output=$Patch" $R0 $Commit -- app

    $ControlPath = Join-Path $Reports "control-$Name.json"
    $Entry = [pscustomobject]@{
        Mutation = $Name
        Branch = $Card.Branch
        R0 = $R0
        Commit = $Commit
        Parent = $Parent
        T0Tree = $TestsTree
        T1 = $T1
        T1Tree = $ExpectedT1Tree
        ChangedFile = $Card.File
        Patch = "mutation-$Name.patch"
        BaselineControl = "control-r0-$Name.json"
        MutationControl = "control-$Name.json"
        Worktree = $Work
    }
    $Entry | Export-Csv -LiteralPath $Manifest -NoTypeInformation -Append -Encoding UTF8

    # Confirm exact behavior on this committed defective version.
    Invoke-PythonChecked $Helper control $Name $Work $Name $Commit $ControlPath
    Write-Host "$Name commit: $Commit"
}

if ((Invoke-GitChecked -C $Root rev-parse HEAD).Trim() -ne $T1) {
    throw "Integration HEAD changed unexpectedly."
}
if ((Invoke-GitChecked -C $Root rev-parse 'HEAD:tests').Trim() -ne $ExpectedT1Tree) {
    throw "Integration test tree changed unexpectedly."
}
if (@(Invoke-GitChecked -C $Root status --porcelain -- app tests requirements-lock.txt).Count -ne 0) {
    throw "Integration code or tests changed unexpectedly."
}

Write-Host ""
Write-Host "All six controls passed. T0/T1 mutation-matrix runs are NOT executed."
Invoke-GitChecked -C $Root worktree list
Import-Csv -LiteralPath $Manifest | Format-Table Mutation, Branch, Commit, Parent -AutoSize
