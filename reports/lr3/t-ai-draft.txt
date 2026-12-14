import pytest
from fastapi.testclient import TestClient

from app.main import create_app


def _create_issue(client, **fields):
    response = client.post("/issues", json=fields)

    assert response.status_code == 201

    return response.json()


def _get_issue(client, issue_id):
    response = client.get(f"/issues/{issue_id}")

    assert response.status_code == 200

    return response.json()


def _prepare_assigned_issue(client, status):
    issue = _create_issue(
        client,
        title="Original issue",
        description="Original description",
        priority="medium",
    )

    assert issue["status"] == "OPEN"
    assert issue["priority"] == "medium"
    assert issue["assignee_id"] is None

    path = f"/issues/{issue['id']}"

    response = client.patch(
        path,
        json={"assignee_id": 1},
    )

    assert response.status_code == 200

    expected = {**issue, "assignee_id": 1}

    assert response.json() == expected

    if status == "IN_PROGRESS":
        response = client.patch(
            f"{path}/status",
            json={"status": "IN_PROGRESS"},
        )

        assert response.status_code == 200

        expected = {
            **expected,
            "status": "IN_PROGRESS",
        }

        assert response.json() == expected

    stored = _get_issue(client, issue["id"])

    assert stored == expected
    assert stored["status"] == status

    return stored


# AC-05-05, AC-07-03, AC-07-06, BR-17, BR-20.
# M2: rejected PATCH must not partially update the issue.
@pytest.mark.parametrize(
    "status",
    ["OPEN", "IN_PROGRESS"],
)
def test_lr3_invalid_assignee_patch_is_atomic(
    db_path,
    status,
):
    with TestClient(create_app(db_path)) as client:
        before = _prepare_assigned_issue(client, status)
        issue_id = before["id"]
        path = f"/issues/{issue_id}"

        assert before["priority"] == "medium"
        assert before["assignee_id"] == 1

        users = client.get("/users")

        assert users.status_code == 200

        user_ids = {
            user["id"] for user in users.json()
        }

        assert 1 in user_ids
        assert 999 not in user_ids

        response = client.patch(
            path,
            json={
                "priority": "high",
                "assignee_id": 999,
            },
        )

        assert response.status_code == 422
        assert response.json()["error"]["code"] == (
            "VALIDATION_ERROR"
        )

        after = _get_issue(client, issue_id)

        assert after["priority"] == "medium"
        assert after["assignee_id"] == 1
        assert after == before

        details = response.json()["error"]["details"]

        assert any(
            detail["location"] == "body"
            and detail["field"] == "assignee_id"
            for detail in details
        )

    with TestClient(create_app(db_path)) as client:
        stored = _get_issue(client, issue_id)

        assert stored["priority"] == "medium"
        assert stored["assignee_id"] == 1
        assert stored == before


# AC-01-02, AC-02-02, AC-07-01.
# M3: a valid title must be preserved exactly.
@pytest.mark.parametrize(
    "title",
    ["Save button", "O'Brien"],
    ids=["ordinary-title", "apostrophe-title"],
)
def test_lr3_title_roundtrip_and_persistence(
    db_path,
    title,
):
    with TestClient(create_app(db_path)) as client:
        created = _create_issue(
            client,
            title=title,
        )

        issue_id = created["id"]

        assert type(issue_id) is int
        assert issue_id > 0

        stored = _get_issue(client, issue_id)

        assert stored["title"] == title
        assert created["title"] == title
        assert created["description"] == ""
        assert created["priority"] == "medium"
        assert created["status"] == "OPEN"
        assert created["assignee_id"] is None

        assert stored == created

    with TestClient(create_app(db_path)) as client:
        stored = _get_issue(client, issue_id)

        assert stored["title"] == title
        assert stored == created


# AC-03-02, AC-05-04.
# Only description and priority may change.
def test_lr3_patch_description_priority_in_progress(
    client,
):
    before = _prepare_assigned_issue(
        client,
        "IN_PROGRESS",
    )

    changes = {
        "description": "  Updated description  ",
        "priority": "high",
    }

    response = client.patch(
        f"/issues/{before['id']}",
        json=changes,
    )

    assert response.status_code == 200

    expected = {
        **before,
        **changes,
    }

    assert response.json() == expected

    stored = _get_issue(client, before["id"])

    assert stored["description"] == (
        "  Updated description  "
    )
    assert stored["priority"] == "high"
    assert stored["status"] == "IN_PROGRESS"
    assert stored["assignee_id"] == 1
    assert stored == expected


# AC-05-02.
# An IN_PROGRESS issue can be reassigned to Agent B.
def test_lr3_reassign_agent_b_in_progress(client):
    before = _prepare_assigned_issue(
        client,
        "IN_PROGRESS",
    )

    assert before["assignee_id"] == 1

    response = client.patch(
        f"/issues/{before['id']}",
        json={"assignee_id": 2},
    )

    assert response.status_code == 200

    expected = {
        **before,
        "assignee_id": 2,
    }

    assert response.json() == expected

    stored = _get_issue(client, before["id"])

    assert stored["assignee_id"] == 2
    assert stored["status"] == "IN_PROGRESS"
    assert stored == expected