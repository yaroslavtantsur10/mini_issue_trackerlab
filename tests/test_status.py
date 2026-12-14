import sqlite3
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier

import pytest
from fastapi.testclient import TestClient

from app import database
from app.main import create_app


@pytest.fixture
def status_client(tmp_path):
    db_path = tmp_path / "status-test.db"

    with TestClient(create_app(db_path)) as client:
        yield client


def create_issue_for_status(client, status="OPEN"):
    response = client.post(
        "/issues",
        json={
            "title": "Status test issue",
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
        issue = response.json()
        assert issue["status"] == status

    return issue


def assert_status_error(response, status_code, error_code):
    assert response.status_code == status_code

    payload = response.json()

    assert set(payload) == {"error"}

    error = payload["error"]

    assert set(error) == {"code", "message", "details"}
    assert error["code"] == error_code
    assert isinstance(error["message"], str)
    assert error["message"]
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


def assert_successful_transition(client, before, target):
    response = client.patch(
        f"/issues/{before['id']}/status",
        json={"status": target},
    )

    assert response.status_code == 200

    expected = {
        **before,
        "status": target,
    }

    assert response.json() == expected

    stored = client.get(
        f"/issues/{before['id']}"
    )

    assert stored.status_code == 200
    assert stored.json() == expected


def assert_rejected_transition(client, before, target):
    response = client.patch(
        f"/issues/{before['id']}/status",
        json={"status": target},
    )

    assert_status_error(
        response,
        409,
        "INVALID_STATUS_TRANSITION",
    )

    stored = client.get(
        f"/issues/{before['id']}"
    )

    assert stored.status_code == 200
    assert stored.json() == before


# AC-04-01 / T09
def test_status_open_to_in_progress(status_client):
    issue = create_issue_for_status(
        status_client,
        "OPEN",
    )

    assert_successful_transition(
        status_client,
        issue,
        "IN_PROGRESS",
    )


# AC-04-02 / T09
def test_status_in_progress_to_closed(status_client):
    issue = create_issue_for_status(
        status_client,
        "IN_PROGRESS",
    )

    assert_successful_transition(
        status_client,
        issue,
        "CLOSED",
    )


# AC-04-03
def test_status_open_to_closed(status_client):
    issue = create_issue_for_status(
        status_client,
        "OPEN",
    )

    assert_successful_transition(
        status_client,
        issue,
        "CLOSED",
    )


# AC-04-04 / T09
@pytest.mark.parametrize(
    "status",
    ["OPEN", "IN_PROGRESS", "CLOSED"],
)
def test_status_same_no_change(status_client, status):
    issue = create_issue_for_status(
        status_client,
        status,
    )

    db_path = status_client.app.state.db_path

    with database.get_connection(db_path) as connection:
        connection.execute(
            """
            CREATE TRIGGER reject_issue_update
            BEFORE UPDATE ON issues
            BEGIN
                SELECT RAISE(
                    ABORT,
                    'Unexpected issue update'
                );
            END;
            """
        )

    assert_successful_transition(
        status_client,
        issue,
        status,
    )


# AC-04-05
def test_status_in_progress_to_open_rejected(
    status_client,
):
    issue = create_issue_for_status(
        status_client,
        "IN_PROGRESS",
    )

    assert_rejected_transition(
        status_client,
        issue,
        "OPEN",
    )


# AC-04-06 / T10
@pytest.mark.parametrize(
    "target",
    ["OPEN", "IN_PROGRESS"],
)
def test_status_closed_reverse_rejected(
    status_client,
    target,
):
    issue = create_issue_for_status(
        status_client,
        "CLOSED",
    )

    assert_rejected_transition(
        status_client,
        issue,
        target,
    )


# AC-04-07
@pytest.mark.parametrize(
    "payload",
    [
        {"status": "REOPENED"},
        {"status": "open"},
        {"status": ""},
        {"status": " OPEN "},
        {"status": None},
        {"status": 1},
        {"status": True},
        {"status": []},
        {"status": {}},
        {},
        {"status": "OPEN", "priority": "high"},
        {"status": "CLOSED", "id": 99},
    ],
)
def test_status_invalid(status_client, payload):
    issue = create_issue_for_status(
        status_client,
    )

    response = status_client.patch(
        f"/issues/{issue['id']}/status",
        json=payload,
    )

    assert_status_error(
        response,
        422,
        "VALIDATION_ERROR",
    )

    stored = status_client.get(
        f"/issues/{issue['id']}"
    )

    assert stored.status_code == 200
    assert stored.json() == issue


# AC-04-08
def test_status_missing_issue(status_client):
    issue = create_issue_for_status(
        status_client,
    )

    before = status_client.get("/issues").json()
    missing_id = issue["id"] + 1000

    response = status_client.patch(
        f"/issues/{missing_id}/status",
        json={"status": "CLOSED"},
    )

    assert_status_error(
        response,
        404,
        "ISSUE_NOT_FOUND",
    )

    assert status_client.get("/issues").json() == before


@pytest.mark.parametrize(
    "invalid_id",
    [
        "0",
        "-1",
        "abc",
        "1.0",
        "9223372036854775808",
    ],
)
def test_status_invalid_path_id(
    status_client,
    invalid_id,
):
    issue = create_issue_for_status(
        status_client,
    )

    before = status_client.get("/issues").json()

    response = status_client.patch(
        f"/issues/{invalid_id}/status",
        json={"status": "CLOSED"},
    )

    assert_status_error(
        response,
        422,
        "VALIDATION_ERROR",
    )

    assert status_client.get("/issues").json() == before
    assert status_client.get(
        f"/issues/{issue['id']}"
    ).json() == issue


def test_status_validation_before_not_found(status_client):
    issue = create_issue_for_status(
        status_client,
    )

    missing_id = issue["id"] + 1000

    response = status_client.patch(
        f"/issues/{missing_id}/status",
        json={"status": "REOPENED"},
    )

    assert_status_error(
        response,
        422,
        "VALIDATION_ERROR",
    )


def test_status_validation_before_transition(status_client):
    issue = create_issue_for_status(
        status_client,
        "CLOSED",
    )

    response = status_client.patch(
        f"/issues/{issue['id']}/status",
        json={
            "status": "OPEN",
            "unknown": True,
        },
    )

    assert_status_error(
        response,
        422,
        "VALIDATION_ERROR",
    )

    assert status_client.get(
        f"/issues/{issue['id']}"
    ).json() == issue


@pytest.mark.parametrize(
    "content",
    [
        "",
        "{",
        "null",
        "[]",
        '"OPEN"',
        '{"status":"OPEN","status":"CLOSED"}',
        '{"status":NaN}',
    ],
)
def test_status_invalid_json(status_client, content):
    issue = create_issue_for_status(
        status_client,
    )

    response = status_client.patch(
        f"/issues/{issue['id']}/status",
        content=content,
        headers={
            "Content-Type": "application/json",
        },
    )

    assert_status_error(
        response,
        422,
        "VALIDATION_ERROR",
    )

    assert status_client.get(
        f"/issues/{issue['id']}"
    ).json() == issue


def test_status_invalid_content_type(status_client):
    issue = create_issue_for_status(
        status_client,
    )

    response = status_client.patch(
        f"/issues/{issue['id']}/status",
        content='{"status":"CLOSED"}',
        headers={"Content-Type": "text/plain"},
    )

    assert_status_error(
        response,
        422,
        "VALIDATION_ERROR",
    )

    assert status_client.get(
        f"/issues/{issue['id']}"
    ).json() == issue


@pytest.mark.parametrize(
    "query",
    ["unknown=1", "status=OPEN&status=OPEN"],
)
def test_status_query_parameters_rejected(
    status_client,
    query,
):
    issue = create_issue_for_status(
        status_client,
    )

    response = status_client.patch(
        f"/issues/{issue['id']}/status?{query}",
        json={"status": "CLOSED"},
    )

    assert_status_error(
        response,
        422,
        "VALIDATION_ERROR",
    )

    assert status_client.get(
        f"/issues/{issue['id']}"
    ).json() == issue


def test_status_update_failure_rolls_back(
    status_client,
    monkeypatch,
):
    issue = create_issue_for_status(
        status_client,
    )

    original_update = database.update_issue_status

    def failing_update(connection, issue_id, status):
        original_update(
            connection,
            issue_id,
            status,
        )

        raise sqlite3.OperationalError(
            "Simulated failure after UPDATE"
        )

    monkeypatch.setattr(
        database,
        "update_issue_status",
        failing_update,
    )

    response = status_client.patch(
        f"/issues/{issue['id']}/status",
        json={"status": "CLOSED"},
    )

    assert_status_error(
        response,
        500,
        "INTERNAL_ERROR",
    )

    assert "Simulated failure" not in response.text

    stored = status_client.get(
        f"/issues/{issue['id']}"
    )

    assert stored.status_code == 200
    assert stored.json() == issue


def test_concurrent_status_changes_are_atomic(status_client):
    issue = create_issue_for_status(
        status_client,
        "OPEN",
    )

    barrier = Barrier(2, timeout=10)
    status_url = f"/issues/{issue['id']}/status"

    def send_status(target):
        barrier.wait()

        return status_client.patch(
            status_url,
            json={"status": target},
        )

    with ThreadPoolExecutor(max_workers=2) as executor:
        progress_future = executor.submit(
            send_status,
            "IN_PROGRESS",
        )

        closed_future = executor.submit(
            send_status,
            "CLOSED",
        )

        progress_response = progress_future.result(timeout=20)
        closed_response = closed_future.result(timeout=20)

    expected_closed = {
        **issue,
        "status": "CLOSED",
    }

    assert closed_response.status_code == 200
    assert closed_response.json() == expected_closed

    assert progress_response.status_code in {200, 409}

    if progress_response.status_code == 200:
        expected_progress = {
            **issue,
            "status": "IN_PROGRESS",
        }

        assert progress_response.json() == expected_progress
    else:
        assert_status_error(
            progress_response,
            409,
            "INVALID_STATUS_TRANSITION",
        )

    stored = status_client.get(
        f"/issues/{issue['id']}"
    )

    assert stored.status_code == 200
    assert stored.json() == expected_closed


def test_concurrent_patch_and_close(status_client):
    original = create_issue_for_status(status_client, "OPEN")
    path = f"/issues/{original['id']}"

    changes = {
        "title": "Concurrent update",
        "description": "Updated description",
        "priority": "low",
        "assignee_id": 2,
    }

    barrier = Barrier(2)

    def edit_issue():
        barrier.wait(timeout=10)
        return status_client.patch(path, json=changes)

    def close_issue():
        barrier.wait(timeout=10)
        return status_client.patch(
            f"{path}/status",
            json={"status": "CLOSED"},
        )

    with ThreadPoolExecutor(max_workers=2) as executor:
        edit_future = executor.submit(edit_issue)
        close_future = executor.submit(close_issue)

        edit_response = edit_future.result(timeout=20)
        close_response = close_future.result(timeout=20)

    assert close_response.status_code == 200

    if edit_response.status_code == 200:
        edited = {**original, **changes}
        assert edit_response.json() == edited
        expected = {**edited, "status": "CLOSED"}
    else:
        assert_status_error(edit_response, 409, "ISSUE_CLOSED")
        expected = {**original, "status": "CLOSED"}

    assert close_response.json() == expected

    stored = status_client.get(path)
    assert stored.status_code == 200
    assert stored.json() == expected


def test_concurrent_disjoint_patches(status_client):
    original = create_issue_for_status(status_client, "OPEN")
    path = f"/issues/{original['id']}"

    first_changes = {"title": "Concurrent title"}
    second_changes = {"assignee_id": 2}

    barrier = Barrier(2)

    def patch_fields(changes):
        barrier.wait(timeout=10)
        return status_client.patch(path, json=changes)

    with ThreadPoolExecutor(max_workers=2) as executor:
        first_future = executor.submit(patch_fields, first_changes)
        second_future = executor.submit(patch_fields, second_changes)

        first_response = first_future.result(timeout=20)
        second_response = second_future.result(timeout=20)

    assert first_response.status_code == 200
    assert second_response.status_code == 200

    expected = {**original, **first_changes, **second_changes}

    first_only = {**original, **first_changes}
    second_only = {**original, **second_changes}

    assert (
        (first_response.json() == first_only
         and second_response.json() == expected)
        or
        (first_response.json() == expected
         and second_response.json() == second_only)
    )

    stored = status_client.get(path)
    assert stored.status_code == 200
    assert stored.json() == expected
