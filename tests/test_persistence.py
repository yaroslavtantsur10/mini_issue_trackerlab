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
