import re
import sqlite3

import pytest

from app import database
from app.services import matches_status

ISSUE_FIELDS = {
    "id",
    "title",
    "description",
    "status",
    "priority",
    "assignee_id",
    "created_at",
}


def assert_error(response, status_code, code):
    assert response.status_code == status_code

    payload = response.json()
    assert set(payload) == {"error"}

    error = payload["error"]
    assert set(error) == {"code", "message", "details"}
    assert error["code"] == code
    assert isinstance(error["message"], str)
    assert error["message"]
    assert isinstance(error["details"], list)

    if status_code == 422:
        assert error["details"]

        for detail in error["details"]:
            assert set(detail) == {"location", "field", "message"}
            assert detail["location"] in {"body", "path", "query"}
            assert detail["field"] is None or isinstance(
                detail["field"], str
            )
            assert isinstance(detail["message"], str)
            assert detail["message"]
    else:
        assert error["details"] == []

    return error


def create_issue(client, **fields):
    response = client.post("/issues", json=fields)
    assert response.status_code == 201
    return response.json()


# AC-01-01
def test_create_issue_with_fields(client):
    issue = create_issue(
        client,
        title="  Login error  ",
        description="  Original description  ",
        priority="high",
    )

    assert set(issue) == ISSUE_FIELDS
    assert type(issue["id"]) is int
    assert issue["id"] > 0
    assert issue["title"] == "Login error"
    assert issue["description"] == "  Original description  "
    assert issue["priority"] == "high"
    assert issue["status"] == "OPEN"
    assert issue["assignee_id"] is None

    assert re.fullmatch(
        r"[0-9]{4}-[0-9]{2}-[0-9]{2}T"
        r"[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{6}Z",
        issue["created_at"],
    )


# AC-01-02 / T01
def test_create_issue_defaults(client):
    issue = create_issue(client, title="Default issue")

    assert set(issue) == ISSUE_FIELDS
    assert issue["id"] > 0
    assert issue["title"] == "Default issue"
    assert issue["description"] == ""
    assert issue["priority"] == "medium"
    assert issue["status"] == "OPEN"
    assert issue["assignee_id"] is None


# AC-01-03 / T02
@pytest.mark.parametrize("length", [3, 120])
def test_title_valid_boundaries(client, length):
    title = "a" * length

    issue = create_issue(client, title=f"  {title}  ")

    assert issue["title"] == title


# AC-01-04 / T02
@pytest.mark.parametrize("title", ["ab", "a" * 121, "", "   "])
def test_title_invalid_boundaries(client, title):
    response = client.post(
        "/issues",
        json={"title": f"  {title}  "},
    )

    error = assert_error(response, 422, "VALIDATION_ERROR")
    assert any(
        item["field"] == "title"
        for item in error["details"]
    )
    assert client.get("/issues").json() == []


# AC-01-05
@pytest.mark.parametrize("description", ["a" * 2001, None])
def test_description_invalid(client, description):
    response = client.post(
        "/issues",
        json={
            "title": "Valid issue",
            "description": description,
        },
    )

    assert_error(response, 422, "VALIDATION_ERROR")
    assert client.get("/issues").json() == []


# AC-01-06
@pytest.mark.parametrize(
    "priority",
    ["HIGH", "urgent", "", None],
)
def test_priority_invalid(client, priority):
    response = client.post(
        "/issues",
        json={
            "title": "Valid issue",
            "priority": priority,
        },
    )

    assert_error(response, 422, "VALIDATION_ERROR")
    assert client.get("/issues").json() == []


# AC-01-07
@pytest.mark.parametrize(
    ("field", "value"),
    [
        ("id", 100),
        ("created_at", "2026-01-15T10:00:00.000000Z"),
        ("status", "OPEN"),
        ("assignee_id", None),
        ("assignee_id", 1),
        ("unknown", "value"),
    ],
)
def test_create_forbidden_fields(client, field, value):
    response = client.post(
        "/issues",
        json={
            "title": "Valid issue",
            field: value,
        },
    )

    assert_error(response, 422, "VALIDATION_ERROR")
    assert client.get("/issues").json() == []


# AC-02-01 / T03
def test_list_issues_creation_order(client):
    first = create_issue(client, title="First issue")
    second = create_issue(client, title="Second issue")
    third = create_issue(client, title="Third issue")

    response = client.get("/issues")

    assert response.status_code == 200
    assert response.json() == [first, second, third]
    assert first["id"] < second["id"] < third["id"]


# AC-02-02 / T03
def test_get_issue(client):
    issue = create_issue(client, title="Readable issue")

    response = client.get(f"/issues/{issue['id']}")

    assert response.status_code == 200
    assert response.json() == issue

    response = client.get(f"/issues/00{issue['id']}")

    assert response.status_code == 200
    assert response.json() == issue


# AC-02-07 / T03
def test_get_issue_not_found(client):
    response = client.get("/issues/999")

    assert_error(response, 404, "ISSUE_NOT_FOUND")


# AC-02-09
def test_list_issues_id_tiebreak(client, db_path):
    timestamp = "2026-01-15T10:00:00.000000Z"

    with database.get_connection(db_path) as connection:
        connection.executemany(
            """
            INSERT INTO issues (id, title, created_at)
            VALUES (?, ?, ?)
            """,
            [
                (10, "Issue ten", timestamp),
                (2, "Issue two", timestamp),
                (20, "Issue twenty", timestamp),
            ],
        )

    response = client.get("/issues")

    assert response.status_code == 200
    assert [
        issue["id"] for issue in response.json()
    ] == [2, 10, 20]


def test_list_issues_empty(client):
    response = client.get("/issues")

    assert response.status_code == 200
    assert response.json() == []


@pytest.mark.parametrize(
    "payload",
    [
        {},
        {"title": None},
        {"title": 123},
        {"title": True},
        {"title": []},
        {"title": "Valid issue", "description": 123},
        {"title": "Valid issue", "priority": True},
    ],
)
def test_create_invalid_json_types(client, payload):
    response = client.post("/issues", json=payload)

    assert_error(response, 422, "VALIDATION_ERROR")
    assert client.get("/issues").json() == []


@pytest.mark.parametrize(
    "body",
    [
        "",
        "{",
        "null",
        "[]",
        "123",
        '"text"',
        "true",
        '{"title":"First","title":"Second"}',
        '{"title":NaN}',
    ],
)
def test_create_invalid_json_body(client, body):
    response = client.post(
        "/issues",
        content=body,
        headers={"Content-Type": "application/json"},
    )

    assert_error(response, 422, "VALIDATION_ERROR")
    assert client.get("/issues").json() == []


@pytest.mark.parametrize(
    "content_type",
    [None, "text/plain", "application/xml"],
)
def test_create_invalid_content_type(client, content_type):
    headers = {}

    if content_type is not None:
        headers["Content-Type"] = content_type

    response = client.post(
        "/issues",
        content='{"title":"Valid issue"}',
        headers=headers,
    )

    assert_error(response, 422, "VALIDATION_ERROR")
    assert client.get("/issues").json() == []


@pytest.mark.parametrize(
    "issue_id",
    [
        "0",
        "-1",
        "abc",
        "1.5",
        "+1",
        "9223372036854775808",
        "1e2",
        "\u0661",
    ],
)
def test_get_issue_invalid_id(client, issue_id):
    response = client.get(f"/issues/{issue_id}")

    assert_error(response, 422, "VALIDATION_ERROR")


@pytest.mark.parametrize(
    ("method", "path"),
    [
        ("POST", "/issues?unexpected=value"),
        ("GET", "/issues?unknown=value"),
        ("GET", "/issues/999?unexpected=value"),
        ("GET", "/health?unexpected=value"),
        ("GET", "/users?unexpected=value"),
    ],
)
def test_unexpected_query_parameters(client, method, path):
    options = {}

    if method == "POST":
        options["json"] = {"title": "Valid issue"}

    response = client.request(method, path, **options)

    assert_error(response, 422, "VALIDATION_ERROR")


@pytest.mark.parametrize(
    "path",
    ["/issues", "/issues/999", "/health", "/users"],
)
def test_get_with_body_rejected(client, path):
    response = client.request(
        "GET",
        path,
        json={"unexpected": True},
    )

    assert_error(response, 422, "VALIDATION_ERROR")


def test_invalid_create_preserves_data(client):
    original = create_issue(client, title="Original issue")

    response = client.post(
        "/issues",
        json={
            "title": "Another issue",
            "priority": "INVALID",
        },
    )

    assert_error(response, 422, "VALIDATION_ERROR")
    assert client.get("/issues").json() == [original]


@pytest.mark.parametrize(
    ("method", "path", "operation"),
    [
        ("POST", "/issues", "insert_issue"),
        ("GET", "/issues", "get_issues"),
        ("GET", "/issues/1", "get_issue"),
        ("GET", "/users", "get_users"),
    ],
)
def test_database_error_response(
    client, monkeypatch, method, path, operation
):
    def fail(*args, **kwargs):
        raise sqlite3.OperationalError("private SQL details")

    monkeypatch.setattr(database, operation, fail)

    options = {}
    if method == "POST":
        options["json"] = {"title": "Valid issue"}

    response = client.request(method, path, **options)

    assert_error(response, 500, "INTERNAL_ERROR")
    assert "private SQL details" not in response.text
    assert "traceback" not in response.text.lower()


# Slice B: partial issue updates and assignment.


def assert_patch_success(client, issue, changes, expected_changes=None):
    path = f"/issues/{issue['id']}"
    response = client.patch(path, json=changes)

    assert response.status_code == 200

    expected = {
        **issue,
        **(changes if expected_changes is None else expected_changes),
    }

    assert response.json() == expected

    stored = client.get(path)
    assert stored.status_code == 200
    assert stored.json() == expected

    return expected


def assert_patch_rejected(client, issue, changes, status_code, code):
    path = f"/issues/{issue['id']}"
    before = client.get("/issues").json()

    response = client.patch(path, json=changes)
    assert_error(response, status_code, code)

    stored = client.get(path)
    assert stored.status_code == 200
    assert stored.json() == issue
    assert client.get("/issues").json() == before


def create_closed_issue_for_patch(client, assignee_id=None):
    issue = create_issue(
        client,
        title="Closed issue",
        description="Original description",
        priority="high",
    )

    if assignee_id is not None:
        issue = assert_patch_success(
            client,
            issue,
            {"assignee_id": assignee_id},
        )

    response = client.patch(
        f"/issues/{issue['id']}/status",
        json={"status": "CLOSED"},
    )

    assert response.status_code == 200
    assert response.json() == {**issue, "status": "CLOSED"}

    return response.json()


# T07: partial updates.
@pytest.mark.parametrize("status", ["OPEN", "IN_PROGRESS"])
def test_patch_title_only(client, status):
    issue = create_issue(
        client,
        title="Original title",
        description="Original description",
        priority="high",
    )

    if status == "IN_PROGRESS":
        response = client.patch(
            f"/issues/{issue['id']}/status",
            json={"status": status},
        )
        assert response.status_code == 200
        issue = response.json()

    assert_patch_success(
        client,
        issue,
        {"title": "  Updated title  "},
        {"title": "Updated title"},
    )


def test_patch_description_priority(client):
    issue = create_issue(client, title="Original title")

    assert_patch_success(
        client,
        issue,
        {
            "description": "  Updated description  ",
            "priority": "high",
        },
    )


def test_clear_description(client):
    issue = create_issue(
        client,
        title="Original title",
        description="Original description",
    )

    assert_patch_success(client, issue, {"description": ""})


@pytest.mark.parametrize("field", ["title", "description", "priority"])
def test_patch_null_rejected(client, field):
    issue = create_issue(client, title="Original title")

    assert_patch_rejected(
        client,
        issue,
        {field: None},
        422,
        "VALIDATION_ERROR",
    )


# T14: empty PATCH and forbidden fields.
def test_patch_empty_rejected(client):
    issue = create_issue(client, title="Original title")

    assert_patch_rejected(
        client,
        issue,
        {},
        422,
        "VALIDATION_ERROR",
    )


@pytest.mark.parametrize(
    ("field", "value"),
    [
        ("id", 10),
        ("created_at", "2026-01-15T10:00:00.000000Z"),
        ("status", "CLOSED"),
        ("unknown", "value"),
    ],
)
def test_patch_unknown_forbidden_fields(client, field, value):
    issue = create_issue(client, title="Original title")

    assert_patch_rejected(
        client,
        issue,
        {"title": "Updated title", field: value},
        422,
        "VALIDATION_ERROR",
    )


def test_patch_atomic_invalid_priority(client):
    issue = create_issue(
        client,
        title="Original title",
        description="Original description",
        priority="high",
    )

    assert_patch_rejected(
        client,
        issue,
        {
            "title": "Updated title",
            "description": "Updated description",
            "priority": "invalid",
            "assignee_id": 1,
        },
        422,
        "VALIDATION_ERROR",
    )


@pytest.mark.parametrize(
    "changes",
    [
        {"title": "Updated title"},
        {"description": "Updated description"},
        {"priority": "low"},
        {"title": "Closed issue"},
        {"title": "Updated title", "assignee_id": 1},
    ],
)
def test_patch_closed_rejected(client, changes):
    issue = create_closed_issue_for_patch(client)

    assert_patch_rejected(
        client,
        issue,
        changes,
        409,
        "ISSUE_CLOSED",
    )


def test_patch_missing_issue(client):
    issue = create_issue(client, title="Existing issue")

    response = client.patch(
        "/issues/999",
        json={"title": "Updated title"},
    )

    assert_error(response, 404, "ISSUE_NOT_FOUND")
    assert client.get("/issues").json() == [issue]


# T08: assign, reassign and unassign.
def test_assign_agent_a(client):
    issue = create_issue(client, title="Original title")
    assert_patch_success(client, issue, {"assignee_id": 1})


def test_reassign_agent_b(client):
    issue = create_issue(client, title="Original title")
    issue = assert_patch_success(client, issue, {"assignee_id": 1})
    assert_patch_success(client, issue, {"assignee_id": 2})


def test_unassign_agent(client):
    issue = create_issue(client, title="Original title")
    issue = assert_patch_success(client, issue, {"assignee_id": 2})
    assert_patch_success(client, issue, {"assignee_id": None})


def test_patch_omitted_assignee(client):
    issue = create_issue(client, title="Original title")
    issue = assert_patch_success(client, issue, {"assignee_id": 1})

    assert_patch_success(
        client,
        issue,
        {
            "title": "Updated title",
            "description": "",
            "priority": "high",
        },
    )


@pytest.mark.parametrize("assignee_id", [0, -1, 3, 999])
def test_assign_invalid_id(client, assignee_id):
    issue = create_issue(client, title="Original title")

    assert_patch_rejected(
        client,
        issue,
        {"assignee_id": assignee_id},
        422,
        "VALIDATION_ERROR",
    )


@pytest.mark.parametrize(
    "assignee_id",
    ["1", "2", 1.0, 2.0, 1.5, True, False, [], {}],
)
def test_assign_strict_type(client, assignee_id):
    issue = create_issue(client, title="Original title")

    assert_patch_rejected(
        client,
        issue,
        {"assignee_id": assignee_id},
        422,
        "VALIDATION_ERROR",
    )


def test_assign_closed_rejected(client):
    issue = create_closed_issue_for_patch(client)

    assert_patch_rejected(
        client,
        issue,
        {"assignee_id": 1},
        409,
        "ISSUE_CLOSED",
    )


def test_unassign_closed_rejected(client):
    issue = create_closed_issue_for_patch(client, assignee_id=2)

    assert_patch_rejected(
        client,
        issue,
        {"assignee_id": None},
        409,
        "ISSUE_CLOSED",
    )


@pytest.mark.parametrize("assignee_id", [1, 2, None])
def test_assign_missing_issue(client, assignee_id):
    issue = create_issue(client, title="Existing issue")

    response = client.patch(
        "/issues/999",
        json={"assignee_id": assignee_id},
    )

    assert_error(response, 404, "ISSUE_NOT_FOUND")
    assert client.get("/issues").json() == [issue]


# Additional validation and transaction tests.
@pytest.mark.parametrize("length", [3, 120])
def test_patch_title_valid_boundaries(client, length):
    issue = create_issue(client, title="Original title")
    title = "a" * length

    assert_patch_success(
        client,
        issue,
        {"title": f" {title} "},
        {"title": title},
    )


@pytest.mark.parametrize(
    "title",
    ["", " ", "ab", "a" * 121, 123, True, []],
)
def test_patch_title_invalid_boundaries(client, title):
    issue = create_issue(client, title="Original title")

    assert_patch_rejected(
        client,
        issue,
        {"title": title},
        422,
        "VALIDATION_ERROR",
    )


def test_patch_description_max_length(client):
    issue = create_issue(client, title="Original title")
    assert_patch_success(client, issue, {"description": "a" * 2000})


@pytest.mark.parametrize("description", ["a" * 2001, 123, False])
def test_patch_description_invalid(client, description):
    issue = create_issue(client, title="Original title")

    assert_patch_rejected(
        client,
        issue,
        {"description": description},
        422,
        "VALIDATION_ERROR",
    )


@pytest.mark.parametrize("priority", ["low", "medium", "high"])
def test_patch_valid_priorities(client, priority):
    issue = create_issue(client, title="Original title")
    assert_patch_success(client, issue, {"priority": priority})


@pytest.mark.parametrize("priority", ["HIGH", "urgent", "", True, 1])
def test_patch_invalid_priorities(client, priority):
    issue = create_issue(client, title="Original title")

    assert_patch_rejected(
        client,
        issue,
        {"priority": priority},
        422,
        "VALIDATION_ERROR",
    )


def test_patch_atomic_invalid_assignee(client):
    issue = create_issue(client, title="Original title")

    assert_patch_rejected(
        client,
        issue,
        {"title": "Updated title", "assignee_id": 3},
        422,
        "VALIDATION_ERROR",
    )


def test_patch_all_fields(client):
    issue = create_issue(client, title="Original title")

    assert_patch_success(
        client,
        issue,
        {
            "title": "Updated title",
            "description": "Updated description",
            "priority": "high",
            "assignee_id": 2,
        },
    )


def test_patch_validation_precedes_missing_issue(client):
    issue = create_issue(client, title="Existing issue")

    response = client.patch(
        "/issues/999",
        json={"assignee_id": True},
    )

    assert_error(response, 422, "VALIDATION_ERROR")
    assert client.get("/issues").json() == [issue]


@pytest.mark.parametrize(
    "changes",
    [{}, {"title": None}, {"assignee_id": 3}, {"status": "OPEN"}],
)
def test_patch_validation_precedes_closed(client, changes):
    issue = create_closed_issue_for_patch(client)

    assert_patch_rejected(
        client,
        issue,
        changes,
        422,
        "VALIDATION_ERROR",
    )


def test_reassign_closed_rejected(client):
    issue = create_closed_issue_for_patch(client, assignee_id=1)

    assert_patch_rejected(
        client,
        issue,
        {"assignee_id": 2},
        409,
        "ISSUE_CLOSED",
    )


def test_patch_closed_same_assignee_rejected(client):
    issue = create_closed_issue_for_patch(client, assignee_id=1)

    assert_patch_rejected(
        client,
        issue,
        {"assignee_id": 1},
        409,
        "ISSUE_CLOSED",
    )


def test_patch_closed_already_unassigned_rejected(client):
    issue = create_closed_issue_for_patch(client)

    assert_patch_rejected(
        client,
        issue,
        {"assignee_id": None},
        409,
        "ISSUE_CLOSED",
    )


@pytest.mark.parametrize(
    "issue_id",
    ["0", "-1", "abc", "1.5", "9223372036854775808"],
)
def test_patch_invalid_issue_id(client, issue_id):
    issue = create_issue(client, title="Original title")

    response = client.patch(
        f"/issues/{issue_id}",
        json={"title": "Updated title"},
    )

    assert_error(response, 422, "VALIDATION_ERROR")
    assert client.get("/issues").json() == [issue]


@pytest.mark.parametrize(
    "body",
    [
        "",
        "{",
        "null",
        "[]",
        '{"assignee_id":1,"assignee_id":2}',
        '{"assignee_id":NaN}',
    ],
)
def test_patch_invalid_json_body(client, body):
    issue = create_issue(client, title="Original title")

    response = client.patch(
        f"/issues/{issue['id']}",
        content=body,
        headers={"Content-Type": "application/json"},
    )

    assert_error(response, 422, "VALIDATION_ERROR")
    assert client.get("/issues").json() == [issue]


def test_patch_unexpected_query_rejected(client):
    issue = create_issue(client, title="Original title")

    response = client.patch(
        f"/issues/{issue['id']}?unknown=value",
        json={"title": "Updated title"},
    )

    assert_error(response, 422, "VALIDATION_ERROR")
    assert client.get("/issues").json() == [issue]


def test_patch_same_values_no_database_update(client, monkeypatch):
    issue = create_issue(client, title="Original title")

    def unexpected_update(*args, **kwargs):
        pytest.fail("An unchanged issue must not be updated")

    monkeypatch.setattr(
        database,
        "update_issue_fields",
        unexpected_update,
    )

    assert_patch_success(
        client,
        issue,
        {"title": issue["title"], "assignee_id": None},
    )


def test_patch_closed_does_not_call_update(client, monkeypatch):
    issue = create_closed_issue_for_patch(client)

    def unexpected_update(*args, **kwargs):
        pytest.fail("A closed issue must not be updated")

    monkeypatch.setattr(
        database,
        "update_issue_fields",
        unexpected_update,
    )

    assert_patch_rejected(
        client,
        issue,
        {"title": "Updated title"},
        409,
        "ISSUE_CLOSED",
    )


def test_patch_rollback_on_database_error(client, monkeypatch):
    issue = create_issue(
        client,
        title="Original title",
        description="Original description",
        priority="high",
    )

    original_update = database.update_issue_fields

    def fail_after_update(connection, issue_id, changes):
        original_update(connection, issue_id, changes)
        raise sqlite3.OperationalError("private SQL details")

    monkeypatch.setattr(
        database,
        "update_issue_fields",
        fail_after_update,
    )

    response = client.patch(
        f"/issues/{issue['id']}",
        json={
            "title": "Updated title",
            "priority": "low",
            "assignee_id": 2,
        },
    )

    assert_error(response, 500, "INTERNAL_ERROR")
    assert "private SQL details" not in response.text
    assert client.get(f"/issues/{issue['id']}").json() == issue
    assert client.get("/issues").json() == [issue]


@pytest.mark.parametrize(
    ("status", "value", "expected"),
    [
        ("OPEN", None, True),
        ("OPEN", "OPEN", True),
        ("OPEN", "CLOSED", False),
        ("CLOSED", "CLOSED", True),
        ("IN_PROGRESS", "OPEN", False),
        ("IN_PROGRESS", "IN_PROGRESS", True),
    ],
)
def test_matches_status(status, value, expected):
    issue = {"id": 1, "status": status}
    original = issue.copy()

    assert matches_status(issue, value) is expected
    assert issue == original


@pytest.mark.parametrize(
    ("priority", "value", "expected"),
    [
        ("medium", None, True),
        ("low", "low", True),
        ("medium", "medium", True),
        ("high", "high", True),
        ("low", "high", False),
        ("high", "HIGH", False),
    ],
)
def test_matches_priority(priority, value, expected):
    from app.services import matches_priority

    issue = {
        "id": 1,
        "title": "Experiment issue",
        "description": "Original description",
        "status": "OPEN",
        "priority": priority,
        "assignee_id": None,
        "created_at": "2026-01-15T10:00:00.000000Z",
    }

    original = issue.copy()

    assert matches_priority(issue, value) is expected
    assert issue == original


# Slice D: list filtering.
@pytest.fixture
def filter_issues(client):
    combinations = [
        ("OPEN", "low"),
        ("OPEN", "high"),
        ("IN_PROGRESS", "high"),
        ("CLOSED", "medium"),
    ]

    issues = []

    for index, (status, priority) in enumerate(
        combinations,
        start=1,
    ):
        issue = create_issue(
            client,
            title=f"Filter issue {index}",
            description="Filtering test",
            priority=priority,
        )

        if status != "OPEN":
            response = client.patch(
                f"/issues/{issue['id']}/status",
                json={"status": status},
            )

            assert response.status_code == 200
            assert response.json() == {
                **issue,
                "status": status,
            }

            issue = response.json()

        issues.append(issue)

    return issues


# AC-02-03 / T04
@pytest.mark.parametrize(
    ("status", "expected_indices"),
    [
        ("OPEN", [0, 1]),
        ("IN_PROGRESS", [2]),
        ("CLOSED", [3]),
    ],
)
def test_filter_status(
    client,
    filter_issues,
    status,
    expected_indices,
):
    response = client.get(
        "/issues",
        params={"status": status},
    )

    assert response.status_code == 200
    assert response.json() == [
        filter_issues[index]
        for index in expected_indices
    ]


# AC-02-04 / T05
@pytest.mark.parametrize(
    ("priority", "expected_indices"),
    [
        ("low", [0]),
        ("medium", [3]),
        ("high", [1, 2]),
    ],
)
def test_filter_priority(
    client,
    filter_issues,
    priority,
    expected_indices,
):
    response = client.get(
        "/issues",
        params={"priority": priority},
    )

    assert response.status_code == 200
    assert response.json() == [
        filter_issues[index]
        for index in expected_indices
    ]


# AC-02-05 / T06
@pytest.mark.parametrize(
    ("status", "priority", "expected_indices"),
    [
        ("OPEN", "low", [0]),
        ("OPEN", "medium", []),
        ("OPEN", "high", [1]),
        ("IN_PROGRESS", "low", []),
        ("IN_PROGRESS", "medium", []),
        ("IN_PROGRESS", "high", [2]),
        ("CLOSED", "low", []),
        ("CLOSED", "medium", [3]),
        ("CLOSED", "high", []),
    ],
)
def test_filter_status_and_priority(
    client,
    filter_issues,
    status,
    priority,
    expected_indices,
):
    response = client.get(
        "/issues",
        params={
            "status": status,
            "priority": priority,
        },
    )

    assert response.status_code == 200
    assert response.json() == [
        filter_issues[index]
        for index in expected_indices
    ]


# AC-02-06 / T04, T06
@pytest.mark.parametrize(
    "params",
    [
        {"status": "CLOSED"},
        {"priority": "low"},
        {"status": "OPEN", "priority": "low"},
    ],
)
def test_filter_no_matches(client, params):
    issue = create_issue(
        client,
        title="Existing issue",
        priority="high",
    )

    response = client.get(
        "/issues",
        params=params,
    )

    assert response.status_code == 200
    assert response.json() == []
    assert client.get("/issues").json() == [issue]


# AC-02-08 / T04, T05
@pytest.mark.parametrize(
    ("query", "field"),
    [
        ("status=UNKNOWN", "status"),
        ("status=open", "status"),
        ("status=Open", "status"),
        ("status=", "status"),
        ("status=null", "status"),
        ("status=1", "status"),
        ("status=%20OPEN", "status"),
        ("status=OPEN%20", "status"),
        ("priority=urgent", "priority"),
        ("priority=HIGH", "priority"),
        ("priority=High", "priority"),
        ("priority=", "priority"),
        ("priority=null", "priority"),
        ("priority=1", "priority"),
        ("priority=%20high", "priority"),
        ("priority=high%20", "priority"),
        ("status=OPEN&priority=urgent", "priority"),
        ("status=UNKNOWN&priority=high", "status"),
    ],
)
def test_filter_invalid(client, filter_issues, query, field):
    response = client.get(f"/issues?{query}")

    error = assert_error(
        response,
        422,
        "VALIDATION_ERROR",
    )

    assert any(
        detail["location"] == "query"
        and detail["field"] == field
        for detail in error["details"]
    )

    assert client.get("/issues").json() == filter_issues


@pytest.mark.parametrize(
    ("query", "field"),
    [
        ("unknown=value", "unknown"),
        ("assignee_id=1", "assignee_id"),
        ("Status=OPEN", "Status"),
        ("Priority=high", "Priority"),
        ("status=OPEN&unknown=value", "unknown"),
        ("priority=high&unknown=value", "unknown"),
    ],
)
def test_filter_unknown_query(
    client,
    filter_issues,
    query,
    field,
):
    response = client.get(f"/issues?{query}")

    error = assert_error(
        response,
        422,
        "VALIDATION_ERROR",
    )

    assert any(
        detail["location"] == "query"
        and detail["field"] == field
        for detail in error["details"]
    )

    assert client.get("/issues").json() == filter_issues


@pytest.mark.parametrize(
    ("query", "field"),
    [
        ("status=OPEN&status=OPEN", "status"),
        ("status=OPEN&status=CLOSED", "status"),
        ("status=OPEN&status=", "status"),
        ("priority=high&priority=high", "priority"),
        ("priority=low&priority=high", "priority"),
        ("priority=high&priority=", "priority"),
        (
            "status=OPEN&priority=high&status=OPEN",
            "status",
        ),
        (
            "priority=high&status=OPEN&priority=high",
            "priority",
        ),
        ("status=OPEN&%73tatus=OPEN", "status"),
    ],
)
def test_filter_duplicate_query(
    client,
    filter_issues,
    query,
    field,
):
    response = client.get(f"/issues?{query}")

    error = assert_error(
        response,
        422,
        "VALIDATION_ERROR",
    )

    assert any(
        detail["location"] == "query"
        and detail["field"] == field
        for detail in error["details"]
    )

    assert client.get("/issues").json() == filter_issues


# AC-02-01 regression.
def test_filter_omitted_parameters(client, filter_issues):
    response = client.get("/issues")

    assert response.status_code == 200
    assert response.json() == filter_issues


def test_filter_parameter_order(client, filter_issues):
    first = client.get(
        "/issues?status=OPEN&priority=high"
    )

    second = client.get(
        "/issues?priority=high&status=OPEN"
    )

    assert first.status_code == 200
    assert second.status_code == 200
    assert first.json() == [filter_issues[1]]
    assert second.json() == first.json()


@pytest.mark.parametrize(
    "params",
    [
        {},
        {"status": "OPEN"},
        {"priority": "high"},
        {"status": "OPEN", "priority": "high"},
    ],
)
def test_filter_empty_database(client, params):
    response = client.get(
        "/issues",
        params=params,
    )

    assert response.status_code == 200
    assert response.json() == []


# AC-02-09 regression: order must survive filtering.
@pytest.mark.parametrize(
    "params",
    [
        {"status": "OPEN"},
        {"priority": "high"},
        {"status": "OPEN", "priority": "high"},
    ],
)
def test_filter_preserves_order(client, db_path, params):
    timestamp = "2026-01-15T10:00:00.000000Z"
    earlier = "2026-01-15T09:59:00.000000Z"

    with database.get_connection(db_path) as connection:
        connection.executemany(
            """
            INSERT INTO issues (
                id,
                title,
                status,
                priority,
                created_at
            )
            VALUES (?, ?, ?, ?, ?)
            """,
            [
                (20, "Issue twenty", "OPEN", "high", timestamp),
                (10, "Issue ten", "OPEN", "high", timestamp),
                (30, "Earlier issue", "OPEN", "high", earlier),
                (40, "Excluded issue", "CLOSED", "low", earlier),
            ],
        )

    response = client.get(
        "/issues",
        params=params,
    )

    assert response.status_code == 200

    assert [
        issue["id"]
        for issue in response.json()
    ] == [30, 10, 20]


def test_filter_does_not_modify_issues(client, filter_issues):
    before = client.get("/issues").json()

    response = client.get(
        "/issues?status=OPEN&priority=high"
    )

    assert response.status_code == 200
    assert response.json() == [filter_issues[1]]

    response = client.get("/issues")

    assert response.status_code == 200
    assert response.json() == before

    for issue in filter_issues:
        stored = client.get(f"/issues/{issue['id']}")
        assert stored.status_code == 200
        assert stored.json() == issue


def test_filter_get_with_body_rejected(client, filter_issues):
    response = client.request(
        "GET",
        "/issues?status=OPEN",
        json={"unexpected": True},
    )

    assert_error(response, 422, "VALIDATION_ERROR")
    assert client.get("/issues").json() == filter_issues


@pytest.mark.parametrize(
    "path",
    [
        "/health?status=OPEN",
        "/users?priority=high",
    ],
)
def test_filter_not_allowed_on_other_routes(client, path):
    response = client.get(path)

    assert_error(response, 422, "VALIDATION_ERROR")


@pytest.mark.parametrize(
    "suffix",
    ["", "/comments"],
)
def test_filter_not_allowed_on_issue_routes(client, suffix):
    issue = create_issue(client, title="Existing issue")

    response = client.get(
        f"/issues/{issue['id']}{suffix}?status=OPEN"
    )

    assert_error(response, 422, "VALIDATION_ERROR")


@pytest.mark.parametrize("method", ["POST", "PATCH"])
def test_filter_not_allowed_on_write_routes(client, method):
    issue = create_issue(client, title="Existing issue")

    if method == "POST":
        path = "/issues?priority=high"
        payload = {"title": "New issue"}
    else:
        path = f"/issues/{issue['id']}?status=OPEN"
        payload = {"title": "Updated issue"}

    response = client.request(
        method,
        path,
        json=payload,
    )

    assert_error(response, 422, "VALIDATION_ERROR")
    assert client.get("/issues").json() == [issue]


@pytest.mark.parametrize(
    "query",
    [
        "status=INVALID",
        "priority=INVALID",
        "status=OPEN&status=CLOSED",
        "unknown=value",
    ],
)
def test_filter_validation_precedes_database_read(
    client,
    monkeypatch,
    query,
):
    def unexpected_read(*args, **kwargs):
        pytest.fail(
            "Invalid filters must be rejected before database access"
        )

    monkeypatch.setattr(
        database,
        "get_issues",
        unexpected_read,
    )

    response = client.get(f"/issues?{query}")

    assert_error(response, 422, "VALIDATION_ERROR")


def test_filter_database_error(client, monkeypatch):
    def fail(*args, **kwargs):
        raise sqlite3.OperationalError("private SQL details")

    monkeypatch.setattr(
        database,
        "get_issues",
        fail,
    )

    response = client.get(
        "/issues?status=OPEN&priority=high"
    )

    assert_error(response, 500, "INTERNAL_ERROR")
    assert "private SQL details" not in response.text
    assert "traceback" not in response.text.lower()
