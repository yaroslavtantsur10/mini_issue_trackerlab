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


@contextmanager
def write_transaction(
    db_path: str | Path,
) -> Iterator[sqlite3.Connection]:
    with get_connection(db_path) as connection:
        connection.execute("BEGIN IMMEDIATE")
        yield connection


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


def insert_issue(
    db_path: str | Path,
    title: str,
    description: str,
    priority: str,
    status: str,
    created_at: str,
) -> dict:
    with get_connection(db_path) as connection:
        cursor = connection.execute(
            """
            INSERT INTO issues (
                title,
                description,
                priority,
                status,
                assignee_id,
                created_at
            )
            VALUES (?, ?, ?, ?, NULL, ?)
            """,
            (
                title,
                description,
                priority,
                status,
                created_at,
            ),
        )

        row = connection.execute(
            """
            SELECT id, title, description, status,
                   priority, assignee_id, created_at
            FROM issues
            WHERE id = ?
            """,
            (cursor.lastrowid,),
        ).fetchone()

        if row is None:
            raise sqlite3.DatabaseError(
                "Inserted issue could not be retrieved"
            )

        result = dict(row)

    return result


def get_issues(db_path: str | Path) -> list[dict]:
    with get_connection(db_path) as connection:
        rows = connection.execute(
            """
            SELECT id, title, description, status,
                   priority, assignee_id, created_at
            FROM issues
            ORDER BY created_at ASC, id ASC
            """
        ).fetchall()

        return [dict(row) for row in rows]


def get_issue(
    db_path: str | Path,
    issue_id: int,
) -> dict | None:
    with get_connection(db_path) as connection:
        return read_issue_in_transaction(connection, issue_id)


def read_issue_in_transaction(
    connection: sqlite3.Connection,
    issue_id: int,
) -> dict | None:
    row = connection.execute(
        """
        SELECT id, title, description, status,
               priority, assignee_id, created_at
        FROM issues
        WHERE id = ?
        """,
        (issue_id,),
    ).fetchone()

    return dict(row) if row is not None else None


def update_issue_status(
    connection: sqlite3.Connection,
    issue_id: int,
    status: str,
) -> dict:
    cursor = connection.execute(
        """
        UPDATE issues
        SET status = ?
        WHERE id = ?
        """,
        (status, issue_id),
    )

    if cursor.rowcount != 1:
        raise sqlite3.DatabaseError(
            "Issue status update failed"
        )

    issue = read_issue_in_transaction(
        connection,
        issue_id,
    )

    if issue is None:
        raise sqlite3.DatabaseError(
            "Updated issue could not be retrieved"
        )

    return issue


def update_issue_fields(
    connection: sqlite3.Connection,
    issue_id: int,
    changes: dict,
) -> dict:
    cursor = connection.execute(
        """
        UPDATE issues
        SET title = CASE WHEN ? THEN ? ELSE title END,
            description = CASE WHEN ? THEN ? ELSE description END,
            priority = CASE WHEN ? THEN ? ELSE priority END,
            assignee_id = CASE WHEN ? THEN ? ELSE assignee_id END
        WHERE id = ?
        """,
        (
            "title" in changes,
            changes.get("title"),
            "description" in changes,
            changes.get("description"),
            "priority" in changes,
            changes.get("priority"),
            "assignee_id" in changes,
            changes.get("assignee_id"),
            issue_id,
        ),
    )

    if cursor.rowcount != 1:
        raise sqlite3.DatabaseError("Issue update failed")

    issue = read_issue_in_transaction(connection, issue_id)

    if issue is None:
        raise sqlite3.DatabaseError("Updated issue could not be read")

    return issue


def insert_comment(
    connection: sqlite3.Connection,
    issue_id: int,
    author_id: int,
    text: str,
    created_at: str,
) -> dict:
    cursor = connection.execute(
        """
        INSERT INTO comments (
            issue_id,
            author_id,
            text,
            created_at
        )
        VALUES (?, ?, ?, ?)
        """,
        (
            issue_id,
            author_id,
            text,
            created_at,
        ),
    )

    row = connection.execute(
        """
        SELECT id, issue_id, author_id, text, created_at
        FROM comments
        WHERE id = ?
        """,
        (cursor.lastrowid,),
    ).fetchone()

    if row is None:
        raise sqlite3.DatabaseError(
            "Inserted comment could not be retrieved"
        )

    return dict(row)


def get_comments_for_issue(
    connection: sqlite3.Connection,
    issue_id: int,
) -> list[dict]:
    rows = connection.execute(
        """
        SELECT id, issue_id, author_id, text, created_at
        FROM comments
        WHERE issue_id = ?
        ORDER BY created_at ASC, id ASC
        """,
        (issue_id,),
    ).fetchall()

    return [dict(row) for row in rows]
