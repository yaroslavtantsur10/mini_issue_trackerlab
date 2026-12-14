import re
import sqlite3
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier

import pytest

from app import database

COMMENT_FIELDS = {
    "id",
    "issue_id",
    "author_id",
    "text",
    "created_at",
}


def assert_comment_error(response, status_code, code):
    assert response.status_code == status_code

    payload = response.json()
    assert set(payload) == {"error"}

    error = payload["error"]

    assert set(error) == {"code", "message", "details"}
    assert error["code"] == code
    assert isinstance(error["message"], str)
    assert isinstance(error["details"], list)

    if status_code == 422:
        assert error["details"]

        for detail in error["details"]:
            assert set(detail) == {
                "location",
                "field",
                "message",
            }
            assert detail["location"] in {
                "body",
                "path",
                "query",
            }
            assert (
                detail["field"] is None
                or isinstance(detail["field"], str)
            )
            assert isinstance(detail["message"], str)
            assert detail["message"]
    else:
        assert error["details"] == []

    return error


def create_issue_for_comment(client, status="OPEN"):
    response = client.post(
        "/issues",
        json={
            "title": "Comment test issue",
            "description": "Original description",
            "priority": "high",
        },
    )

    assert response.status_code == 201
    issue = response.json()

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

    return issue


def comments_path(issue):
    return f"/issues/{issue['id']}/comments"


def add_comment(client, issue, author_id=1, text="Example comment"):
    response = client.post(
        comments_path(issue),
        json={
            "author_id": author_id,
            "text": text,
        },
    )

    assert response.status_code == 201

    comment = response.json()

    assert set(comment) == COMMENT_FIELDS
    assert type(comment["id"]) is int
    assert comment["id"] > 0
    assert type(comment["issue_id"]) is int
    assert comment["issue_id"] == issue["id"]
    assert type(comment["author_id"]) is int
    assert comment["author_id"] == author_id
    assert comment["text"] == text

    assert re.fullmatch(
        r"[0-9]{4}-[0-9]{2}-[0-9]{2}T"
        r"[0-9]{2}:[0-9]{2}:[0-9]{2}"
        r"\.[0-9]{6}Z",
        comment["created_at"],
    )

    return comment


def get_comments(client, issue):
    response = client.get(comments_path(issue))

    assert response.status_code == 200
    assert isinstance(response.json(), list)

    return response.json()


def assert_issue_unchanged(client, issue):
    response = client.get(f"/issues/{issue['id']}")

    assert response.status_code == 200
    assert response.json() == issue


def assert_comment_rejected(client, issue, payload):
    before = get_comments(client, issue)

    response = client.post(
        comments_path(issue),
        json=payload,
    )

    assert_comment_error(response, 422, "VALIDATION_ERROR")
    assert get_comments(client, issue) == before
    assert_issue_unchanged(client, issue)


def ordered_comments(comments):
    return sorted(
        comments,
        key=lambda comment: (
            comment["created_at"],
            comment["id"],
        ),
    )


# AC-06-01 / T11
@pytest.mark.parametrize("status", ["OPEN", "IN_PROGRESS"])
def test_add_comment_active(client, status):
    issue = create_issue_for_comment(client, status)

    comment = add_comment(
        client,
        issue,
        author_id=1,
        text="Comment on active issue",
    )

    assert get_comments(client, issue) == [comment]
    assert_issue_unchanged(client, issue)


# AC-06-02 / T11
def test_add_comment_closed(client):
    issue = create_issue_for_comment(client, "CLOSED")

    comment = add_comment(
        client,
        issue,
        author_id=2,
        text="Comment after closing",
    )

    assert get_comments(client, issue) == [comment]
    assert_issue_unchanged(client, issue)
    assert issue["status"] == "CLOSED"


# AC-06-03 / T11
def test_list_comments_issue_order(client):
    first_issue = create_issue_for_comment(client)
    second_issue = create_issue_for_comment(client)

    first = add_comment(
        client,
        first_issue,
        author_id=1,
        text="First comment",
    )

    foreign = add_comment(
        client,
        second_issue,
        author_id=2,
        text="Other issue comment",
    )

    second = add_comment(
        client,
        first_issue,
        author_id=2,
        text="Second comment",
    )

    assert first["id"] < foreign["id"] < second["id"]

    assert get_comments(client, first_issue) == ordered_comments(
        [first, second]
    )
    assert get_comments(client, second_issue) == [foreign]


# AC-06-04 / T11
@pytest.mark.parametrize(
    "status",
    ["OPEN", "IN_PROGRESS", "CLOSED"],
)
def test_list_comments_empty(client, status):
    issue = create_issue_for_comment(client, status)

    assert get_comments(client, issue) == []


# AC-06-05 / T12
@pytest.mark.parametrize("length", [1, 1000])
def test_comment_valid_boundaries(client, length):
    issue = create_issue_for_comment(client)

    comment = add_comment(
        client,
        issue,
        text="a" * length,
    )

    assert len(comment["text"]) == length
    assert get_comments(client, issue) == [comment]


# AC-06-06 / T12
@pytest.mark.parametrize(
    "text",
    ["", " ", "   ", "\t\n", "\u00a0", None],
)
def test_comment_blank_null_rejected(client, text):
    issue = create_issue_for_comment(client)

    add_comment(
        client,
        issue,
        text="Existing comment",
    )

    assert_comment_rejected(
        client,
        issue,
        {"author_id": 1, "text": text},
    )


# AC-06-07 / T12
@pytest.mark.parametrize(
    "text",
    [
        "a" * 1001,
        " " + "a" * 1000,
        "\U0001f600" * 1001,
    ],
)
def test_comment_too_long(client, text):
    issue = create_issue_for_comment(client)

    assert_comment_rejected(
        client,
        issue,
        {"author_id": 1, "text": text},
    )


# AC-06-08 / T12
@pytest.mark.parametrize(
    "payload",
    [
        {"text": "Valid comment"},
        {"author_id": None, "text": "Valid comment"},
        {"author_id": 0, "text": "Valid comment"},
        {"author_id": -1, "text": "Valid comment"},
        {"author_id": 3, "text": "Valid comment"},
        {"author_id": 999, "text": "Valid comment"},
        {"author_id": "1", "text": "Valid comment"},
        {"author_id": "2", "text": "Valid comment"},
        {"author_id": 1.0, "text": "Valid comment"},
        {"author_id": 2.0, "text": "Valid comment"},
        {"author_id": 1.5, "text": "Valid comment"},
        {"author_id": True, "text": "Valid comment"},
        {"author_id": False, "text": "Valid comment"},
        {"author_id": [], "text": "Valid comment"},
        {"author_id": {}, "text": "Valid comment"},
    ],
)
def test_comment_invalid_author(client, payload):
    issue = create_issue_for_comment(client)

    assert_comment_rejected(
        client,
        issue,
        payload,
    )


# AC-06-09 / T11, T12
def test_comments_missing_issue(client):
    issue = create_issue_for_comment(client)
    existing = add_comment(client, issue)

    missing_path = "/issues/999/comments"

    response = client.post(
        missing_path,
        json={
            "author_id": 1,
            "text": "Comment on missing issue",
        },
    )

    assert_comment_error(response, 404, "ISSUE_NOT_FOUND")

    response = client.get(missing_path)

    assert_comment_error(response, 404, "ISSUE_NOT_FOUND")

    assert get_comments(client, issue) == [existing]
    assert_issue_unchanged(client, issue)


# AC-06-10 / T11
def test_comments_id_tiebreak(client, db_path):
    issue = create_issue_for_comment(client)

    timestamp = "2026-01-15T10:05:00.000000Z"
    earlier = "2026-01-15T10:04:00.000000Z"

    with database.get_connection(db_path) as connection:
        connection.executemany(
            """
            INSERT INTO comments (
                id,
                issue_id,
                author_id,
                text,
                created_at
            )
            VALUES (?, ?, ?, ?, ?)
            """,
            [
                (
                    20,
                    issue["id"],
                    1,
                    "Comment twenty",
                    timestamp,
                ),
                (
                    10,
                    issue["id"],
                    2,
                    "Comment ten",
                    timestamp,
                ),
                (
                    30,
                    issue["id"],
                    1,
                    "Earlier comment",
                    earlier,
                ),
            ],
        )

    comments = get_comments(client, issue)

    assert [comment["id"] for comment in comments] == [
        30,
        10,
        20,
    ]


# Additional validation tests.
@pytest.mark.parametrize(
    "text",
    [
        "  Original comment  ",
        "\tOriginal comment\n",
        "  a",
        "a  ",
    ],
)
def test_comment_preserves_original_text(client, text):
    issue = create_issue_for_comment(client)

    comment = add_comment(
        client,
        issue,
        text=text,
    )

    assert comment["text"] == text
    assert get_comments(client, issue) == [comment]


@pytest.mark.parametrize(
    "text",
    [
        "\u044f" * 1000,
        "\U0001f600" * 1000,
        " " + "x" * 998 + " ",
    ],
)
def test_comment_unicode_length(client, text):
    issue = create_issue_for_comment(client)

    assert len(text) == 1000

    comment = add_comment(
        client,
        issue,
        text=text,
    )

    assert comment["text"] == text
    assert get_comments(client, issue) == [comment]


@pytest.mark.parametrize(
    "text",
    [123, True, False, [], {}],
)
def test_comment_invalid_text_type(client, text):
    issue = create_issue_for_comment(client)

    assert_comment_rejected(
        client,
        issue,
        {"author_id": 1, "text": text},
    )


@pytest.mark.parametrize(
    "payload",
    [{}, {"author_id": 1}],
)
def test_comment_missing_text(client, payload):
    issue = create_issue_for_comment(client)

    assert_comment_rejected(client, issue, payload)


@pytest.mark.parametrize(
    ("field", "value"),
    [
        ("id", 100),
        ("issue_id", 1),
        ("created_at", "2026-01-15T10:05:00.000000Z"),
        ("status", "OPEN"),
        ("unknown", "value"),
    ],
)
def test_comment_forbidden_fields(client, field, value):
    issue = create_issue_for_comment(client)

    assert_comment_rejected(
        client,
        issue,
        {
            "author_id": 1,
            "text": "Valid comment",
            field: value,
        },
    )


@pytest.mark.parametrize(
    "payload",
    [
        {},
        {"author_id": 3, "text": "Valid comment"},
        {"author_id": True, "text": "Valid comment"},
        {"author_id": 1, "text": ""},
        {"author_id": 1, "text": None},
    ],
)
def test_comment_validation_precedes_missing_issue(client, payload):
    issue = create_issue_for_comment(client)
    existing = add_comment(client, issue)

    response = client.post(
        "/issues/999/comments",
        json=payload,
    )

    assert_comment_error(response, 422, "VALIDATION_ERROR")
    assert get_comments(client, issue) == [existing]


def test_invalid_comment_closed_returns_422(client):
    issue = create_issue_for_comment(client, "CLOSED")

    assert_comment_rejected(
        client,
        issue,
        {"author_id": 3, "text": "Valid comment"},
    )


# HTTP contract tests.
@pytest.mark.parametrize("method", ["GET", "POST"])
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
def test_comments_invalid_issue_id(client, method, issue_id):
    issue = create_issue_for_comment(client)
    existing = add_comment(client, issue)

    options = {}

    if method == "POST":
        options["json"] = {
            "author_id": 1,
            "text": "Valid comment",
        }

    response = client.request(
        method,
        f"/issues/{issue_id}/comments",
        **options,
    )

    assert_comment_error(response, 422, "VALIDATION_ERROR")
    assert get_comments(client, issue) == [existing]


def test_comments_issue_id_leading_zeros(client):
    issue = create_issue_for_comment(client)

    path = f"/issues/00{issue['id']}/comments"

    response = client.post(
        path,
        json={"author_id": 1, "text": "Leading zeros"},
    )

    assert response.status_code == 201
    comment = response.json()
    assert comment["issue_id"] == issue["id"]

    response = client.get(path)
    assert response.status_code == 200
    assert response.json() == [comment]

    assert get_comments(client, issue) == [comment]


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
        '{"author_id":1,"author_id":2,"text":"Duplicate"}',
        '{"author_id":1,"text":"First","text":"Second"}',
        '{"author_id":NaN,"text":"Comment"}',
    ],
)
def test_comment_invalid_json_body(client, body):
    issue = create_issue_for_comment(client)

    response = client.post(
        comments_path(issue),
        content=body,
        headers={"Content-Type": "application/json"},
    )

    assert_comment_error(response, 422, "VALIDATION_ERROR")
    assert get_comments(client, issue) == []


@pytest.mark.parametrize(
    "content_type",
    [None, "text/plain", "application/xml"],
)
def test_comment_invalid_content_type(client, content_type):
    issue = create_issue_for_comment(client)

    headers = {}

    if content_type is not None:
        headers["Content-Type"] = content_type

    response = client.post(
        comments_path(issue),
        content='{"author_id":1,"text":"Valid comment"}',
        headers=headers,
    )

    assert_comment_error(response, 422, "VALIDATION_ERROR")
    assert get_comments(client, issue) == []


@pytest.mark.parametrize("method", ["GET", "POST"])
@pytest.mark.parametrize(
    "query",
    [
        "?unknown=value",
        "?author_id=1",
        "?author_id=1&author_id=1",
    ],
)
def test_comments_query_parameters_rejected(client, method, query):
    issue = create_issue_for_comment(client)

    options = {}

    if method == "POST":
        options["json"] = {
            "author_id": 1,
            "text": "Valid comment",
        }

    response = client.request(
        method,
        comments_path(issue) + query,
        **options,
    )

    assert_comment_error(response, 422, "VALIDATION_ERROR")
    assert get_comments(client, issue) == []


def test_get_comments_with_body_rejected(client):
    issue = create_issue_for_comment(client)

    response = client.request(
        "GET",
        comments_path(issue),
        json={"unexpected": True},
    )

    assert_comment_error(response, 422, "VALIDATION_ERROR")
    assert get_comments(client, issue) == []


# Atomicity and error handling.
def test_comment_rollback_on_database_error(
    client,
    monkeypatch,
):
    issue = create_issue_for_comment(client)
    existing = add_comment(client, issue)

    original_insert = database.insert_comment

    def fail_after_insert(*args, **kwargs):
        original_insert(*args, **kwargs)
        raise sqlite3.OperationalError("private SQL details")

    monkeypatch.setattr(
        database,
        "insert_comment",
        fail_after_insert,
    )

    response = client.post(
        comments_path(issue),
        json={
            "author_id": 2,
            "text": "This comment must be rolled back",
        },
    )

    assert_comment_error(response, 500, "INTERNAL_ERROR")
    assert "private SQL details" not in response.text
    assert "traceback" not in response.text.lower()

    assert get_comments(client, issue) == [existing]
    assert_issue_unchanged(client, issue)


def test_list_comments_database_error(client, monkeypatch):
    issue = create_issue_for_comment(client)

    def fail(*args, **kwargs):
        raise sqlite3.OperationalError("private SQL details")

    monkeypatch.setattr(
        database,
        "get_comments_for_issue",
        fail,
    )

    response = client.get(comments_path(issue))

    assert_comment_error(response, 500, "INTERNAL_ERROR")
    assert "private SQL details" not in response.text
    assert "traceback" not in response.text.lower()

    assert_issue_unchanged(client, issue)


# Concurrency tests required by tracker-slice v1.
def test_concurrent_comments_creation(client):
    issue = create_issue_for_comment(client)
    barrier = Barrier(2)

    def create_concurrent_comment(author_id, text):
        barrier.wait(timeout=10)

        return client.post(
            comments_path(issue),
            json={
                "author_id": author_id,
                "text": text,
            },
        )

    with ThreadPoolExecutor(max_workers=2) as executor:
        first_future = executor.submit(
            create_concurrent_comment,
            1,
            "First concurrent comment",
        )
        second_future = executor.submit(
            create_concurrent_comment,
            2,
            "Second concurrent comment",
        )

        first_response = first_future.result(timeout=20)
        second_response = second_future.result(timeout=20)

    assert first_response.status_code == 201
    assert second_response.status_code == 201

    first = first_response.json()
    second = second_response.json()

    assert first["id"] != second["id"]

    assert first["issue_id"] == issue["id"]
    assert second["issue_id"] == issue["id"]

    assert first["author_id"] == 1
    assert second["author_id"] == 2

    assert first["text"] == "First concurrent comment"
    assert second["text"] == "Second concurrent comment"

    assert get_comments(client, issue) == ordered_comments(
        [first, second]
    )
    assert_issue_unchanged(client, issue)


def test_concurrent_comment_and_close(client):
    issue = create_issue_for_comment(client)
    barrier = Barrier(2)

    def create_comment():
        barrier.wait(timeout=10)

        return client.post(
            comments_path(issue),
            json={
                "author_id": 2,
                "text": "Concurrent closing comment",
            },
        )

    def close_issue():
        barrier.wait(timeout=10)

        return client.patch(
            f"/issues/{issue['id']}/status",
            json={"status": "CLOSED"},
        )

    with ThreadPoolExecutor(max_workers=2) as executor:
        comment_future = executor.submit(create_comment)
        close_future = executor.submit(close_issue)

        comment_response = comment_future.result(timeout=20)
        close_response = close_future.result(timeout=20)

    assert comment_response.status_code == 201
    assert close_response.status_code == 200

    comment = comment_response.json()

    assert comment["issue_id"] == issue["id"]
    assert comment["author_id"] == 2
    assert comment["text"] == "Concurrent closing comment"

    expected_issue = {**issue, "status": "CLOSED"}

    assert close_response.json() == expected_issue
    assert_issue_unchanged(client, expected_issue)
    assert get_comments(client, issue) == [comment]
