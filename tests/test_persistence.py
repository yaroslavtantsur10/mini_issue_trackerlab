from fastapi.testclient import TestClient

from app.main import create_app


# AC-07-01 / T13
def test_issue_persists_after_restart(db_path):
    with TestClient(create_app(db_path)) as client:
        response = client.post(
            "/issues",
            json={
                "title": "Persistent issue",
                "description": "Original description",
                "priority": "high",
            },
        )

        assert response.status_code == 201
        created = response.json()

    with TestClient(create_app(db_path)) as client:
        response = client.get(f"/issues/{created['id']}")

        assert response.status_code == 200
        assert response.json() == created

        response = client.get("/issues")

        assert response.status_code == 200
        assert response.json() == [created]

        response = client.post(
            "/issues",
            json={"title": "Second persistent issue"},
        )

        assert response.status_code == 201
        assert response.json()["id"] > created["id"]


def test_invalid_input_preserves_data(tmp_path):
    from fastapi.testclient import TestClient

    from app.main import create_app

    db_path = tmp_path / "invalid-status-persistence.db"

    with TestClient(create_app(db_path)) as client:
        created = client.post(
            "/issues",
            json={
                "title": "Persistence test issue",
                "description": "Original description",
                "priority": "high",
            },
        )

        assert created.status_code == 201
        issue = created.json()

        list_before = client.get("/issues")
        assert list_before.status_code == 200
        before = list_before.json()

        response = client.patch(
            f"/issues/{issue['id']}/status",
            json={"status": "REOPENED"},
        )

        assert response.status_code == 422
        assert (
            response.json()["error"]["code"]
            == "VALIDATION_ERROR"
        )

        stored = client.get(
            f"/issues/{issue['id']}"
        )

        assert stored.status_code == 200
        assert stored.json() == issue
        assert client.get("/issues").json() == before

    with TestClient(create_app(db_path)) as client:
        stored = client.get(
            f"/issues/{issue['id']}"
        )

        assert stored.status_code == 200
        assert stored.json() == issue
        assert client.get("/issues").json() == before


def test_forbidden_transition_preserves_data(tmp_path):
    from fastapi.testclient import TestClient

    from app.main import create_app

    db_path = tmp_path / "forbidden-transition.db"

    with TestClient(create_app(db_path)) as client:
        created = client.post(
            "/issues",
            json={
                "title": "Closed issue test",
                "description": "Must remain unchanged",
                "priority": "high",
            },
        )

        assert created.status_code == 201
        issue_id = created.json()["id"]

        closed = client.patch(
            f"/issues/{issue_id}/status",
            json={"status": "CLOSED"},
        )

        assert closed.status_code == 200

        before = closed.json()
        assert before["status"] == "CLOSED"

        for target in ("OPEN", "IN_PROGRESS"):
            response = client.patch(
                f"/issues/{issue_id}/status",
                json={"status": target},
            )

            assert response.status_code == 409
            assert (
                response.json()["error"]["code"]
                == "INVALID_STATUS_TRANSITION"
            )
            assert response.json()["error"]["details"] == []

            stored = client.get(
                f"/issues/{issue_id}"
            )

            assert stored.status_code == 200
            assert stored.json() == before

    with TestClient(create_app(db_path)) as client:
        stored = client.get(
            f"/issues/{issue_id}"
        )

        assert stored.status_code == 200
        assert stored.json() == before
        assert stored.json()["status"] == "CLOSED"


def test_missing_issue_preserves_data(tmp_path):
    from fastapi.testclient import TestClient

    from app.main import create_app

    db_path = tmp_path / "missing-status-issue.db"

    with TestClient(create_app(db_path)) as client:
        for title in ("First issue", "Second issue"):
            created = client.post(
                "/issues",
                json={"title": title},
            )

            assert created.status_code == 201

        initial = client.get("/issues")
        assert initial.status_code == 200

        before = initial.json()
        assert len(before) == 2

        missing_id = max(
            issue["id"] for issue in before
        ) + 1000

        response = client.patch(
            f"/issues/{missing_id}/status",
            json={"status": "CLOSED"},
        )

        assert response.status_code == 404
        assert (
            response.json()["error"]["code"]
            == "ISSUE_NOT_FOUND"
        )
        assert response.json()["error"]["details"] == []

        stored = client.get("/issues")

        assert stored.status_code == 200
        assert stored.json() == before

    with TestClient(create_app(db_path)) as client:
        stored = client.get("/issues")

        assert stored.status_code == 200
        assert stored.json() == before


def test_status_change_persists_after_restart(tmp_path):
    from fastapi.testclient import TestClient

    from app.main import create_app

    db_path = tmp_path / "status-persistence.db"

    with TestClient(create_app(db_path)) as client:
        created = client.post(
            "/issues",
            json={
                "title": "Persistent status",
                "description": "Restart verification",
                "priority": "high",
            },
        )

        assert created.status_code == 201
        initial = created.json()
        issue_id = initial["id"]

        progress = client.patch(
            f"/issues/{issue_id}/status",
            json={"status": "IN_PROGRESS"},
        )

        assert progress.status_code == 200
        assert progress.json() == {
            **initial,
            "status": "IN_PROGRESS",
        }

        closed = client.patch(
            f"/issues/{issue_id}/status",
            json={"status": "CLOSED"},
        )

        assert closed.status_code == 200

        expected = {
            **initial,
            "status": "CLOSED",
        }

        assert closed.json() == expected

    with TestClient(create_app(db_path)) as client:
        stored = client.get(
            f"/issues/{issue_id}"
        )

        assert stored.status_code == 200
        assert stored.json() == expected

        issues = client.get("/issues")

        assert issues.status_code == 200
        assert issues.json() == [expected]


def test_patch_persists_after_restart(db_path):
    with TestClient(create_app(db_path)) as client:
        response = client.post(
            "/issues",
            json={
                "title": "Original title",
                "description": "Original description",
                "priority": "low",
            },
        )
        assert response.status_code == 201

        original = response.json()
        path = f"/issues/{original['id']}"

        changes = {
            "title": "Updated title",
            "description": "Updated description",
            "priority": "high",
            "assignee_id": 2,
        }

        response = client.patch(path, json=changes)
        expected = {**original, **changes}

        assert response.status_code == 200
        assert response.json() == expected

    with TestClient(create_app(db_path)) as client:
        response = client.get(path)
        assert response.status_code == 200
        assert response.json() == expected
        assert client.get("/issues").json() == [expected]


def test_unassign_persists_after_restart(db_path):
    with TestClient(create_app(db_path)) as client:
        response = client.post(
            "/issues",
            json={"title": "Assignment persistence"},
        )
        assert response.status_code == 201

        original = response.json()
        path = f"/issues/{original['id']}"

        response = client.patch(path, json={"assignee_id": 1})
        assert response.status_code == 200
        assert response.json() == {**original, "assignee_id": 1}

        response = client.patch(path, json={"assignee_id": None})
        assert response.status_code == 200
        assert response.json() == original

    with TestClient(create_app(db_path)) as client:
        response = client.get(path)
        assert response.status_code == 200
        assert response.json() == original
        assert response.json()["assignee_id"] is None


def test_invalid_patch_atomic_after_restart(db_path):
    with TestClient(create_app(db_path)) as client:
        response = client.post(
            "/issues",
            json={
                "title": "Original title",
                "description": "Original description",
                "priority": "high",
            },
        )
        assert response.status_code == 201

        original = response.json()
        path = f"/issues/{original['id']}"

        response = client.patch(path, json={"assignee_id": 1})
        assert response.status_code == 200

        expected = {**original, "assignee_id": 1}
        assert response.json() == expected

        response = client.patch(
            path,
            json={
                "title": "Updated title",
                "description": "",
                "priority": "invalid",
                "assignee_id": None,
            },
        )

        assert response.status_code == 422
        assert response.json()["error"]["code"] == "VALIDATION_ERROR"
        assert client.get(path).json() == expected

    with TestClient(create_app(db_path)) as client:
        response = client.get(path)
        assert response.status_code == 200
        assert response.json() == expected
        assert client.get("/issues").json() == [expected]
