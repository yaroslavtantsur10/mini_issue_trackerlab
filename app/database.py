import sqlite3
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

DEFAULT_DB_PATH = (
    Path(__file__).resolve().parents[1] / "data" / "tracker.db"
)


@contextmanager
def get_connection(db_path: str | Path) -> Iterator[sqlite3.Connection]:
    connection = sqlite3.connect(str(db_path))

    try:
        connection.row_factory = sqlite3.Row
        connection.execute("PRAGMA foreign_keys = ON")
        yield connection
        connection.commit()
    except Exception:
        connection.rollback()
        raise
    finally:
        connection.close()


def initialize_database(db_path: str | Path) -> None:
    db_path = Path(db_path)
    db_path.parent.mkdir(parents=True, exist_ok=True)

    with get_connection(db_path) as connection:
        connection.executescript(
            """
            CREATE TABLE IF NOT EXISTS users (
                id INTEGER PRIMARY KEY,
                name TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS issues (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL
                    CHECK (length(title) BETWEEN 3 AND 120),
                description TEXT NOT NULL DEFAULT ''
                    CHECK (length(description) <= 2000),
                priority TEXT NOT NULL DEFAULT 'medium'
                    CHECK (priority IN ('low', 'medium', 'high')),
                status TEXT NOT NULL DEFAULT 'OPEN'
                    CHECK (status IN ('OPEN', 'IN_PROGRESS', 'CLOSED')),
                assignee_id INTEGER,
                created_at TEXT NOT NULL,
                FOREIGN KEY (assignee_id) REFERENCES users(id)
            );

            CREATE TABLE IF NOT EXISTS comments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                issue_id INTEGER NOT NULL,
                author_id INTEGER NOT NULL,
                text TEXT NOT NULL
                    CHECK (length(text) BETWEEN 1 AND 1000),
                created_at TEXT NOT NULL,
                FOREIGN KEY (issue_id) REFERENCES issues(id),
                FOREIGN KEY (author_id) REFERENCES users(id)
            );
            """
        )

        connection.executemany(
            """
            INSERT OR IGNORE INTO users (id, name)
            VALUES (?, ?)
            """,
            [
                (1, "Agent A"),
                (2, "Agent B"),
            ],
        )


def get_users(db_path: str | Path) -> list[dict]:
    with get_connection(db_path) as connection:
        rows = connection.execute(
            "SELECT id, name FROM users ORDER BY id"
        ).fetchall()

        return [dict(row) for row in rows]
