import re
import sqlite3

import pytest

from app import database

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
