import sqlite3

import pytest
from fastapi.testclient import TestClient

from app.database import get_connection, initialize_database
from app.main import create_app


def test_health(client):
    response = client.get("/health")

    assert response.status_code == 200
    assert response.json() == {"status": "ok"}


def test_users(client):
    response = client.get("/users")

    assert response.status_code == 200
    assert response.json() == [
        {"id": 1, "name": "Agent A"},
        {"id": 2, "name": "Agent B"},
    ]


def test_database_tables_created(db_path):
    initialize_database(db_path)

    with get_connection(db_path) as connection:
        rows = connection.execute(
            "SELECT name FROM sqlite_master WHERE type = 'table'"
        ).fetchall()

    tables = {row["name"] for row in rows}

    assert {"users", "issues", "comments"}.issubset(tables)


def test_database_initialization_is_idempotent(db_path):
    initialize_database(db_path)
    initialize_database(db_path)

    with get_connection(db_path) as connection:
        count = connection.execute(
            "SELECT COUNT(*) FROM users"
        ).fetchone()[0]

    assert count == 2


def test_foreign_keys_enabled(db_path):
    initialize_database(db_path)

    with get_connection(db_path) as connection:
        enabled = connection.execute(
            "PRAGMA foreign_keys"
        ).fetchone()[0]

    assert enabled == 1


def test_invalid_foreign_key_is_rejected(db_path):
    initialize_database(db_path)

    with pytest.raises(sqlite3.IntegrityError):
        with get_connection(db_path) as connection:
            connection.execute(
                """
                INSERT INTO issues (title, assignee_id, created_at)
                VALUES (?, ?, ?)
                """,
                (
                    "Test issue",
                    999,
                    "2026-01-01T10:00:00.000000Z",
                ),
            )


def test_restart_does_not_duplicate_users(db_path):
    with TestClient(create_app(db_path)) as client:
        first_response = client.get("/users")

    with TestClient(create_app(db_path)) as client:
        second_response = client.get("/users")

    assert first_response.status_code == 200
    assert second_response.status_code == 200
    assert first_response.json() == second_response.json()
    assert len(second_response.json()) == 2


def test_restart_preserves_existing_data(db_path):
    with TestClient(create_app(db_path)):
        with get_connection(db_path) as connection:
            connection.execute(
                """
                INSERT INTO issues (title, created_at)
                VALUES (?, ?)
                """,
                (
                    "Persistent issue",
                    "2026-01-01T10:00:00.000000Z",
                ),
            )

    with TestClient(create_app(db_path)):
        with get_connection(db_path) as connection:
            issue = connection.execute(
                "SELECT title FROM issues"
            ).fetchone()

    assert issue["title"] == "Persistent issue"
