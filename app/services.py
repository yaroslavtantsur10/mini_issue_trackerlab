from datetime import datetime, timezone
from pathlib import Path

from app import database
from app.schemas import IssueCreate


class IssueNotFoundError(Exception):
    pass


def list_users(db_path: str | Path) -> list[dict]:
    return database.get_users(db_path)


def utc_timestamp() -> str:
    return (
        datetime.now(timezone.utc)
        .isoformat(timespec="microseconds")
        .replace("+00:00", "Z")
    )


def create_issue(
    db_path: str | Path,
    payload: IssueCreate,
) -> dict:
    return database.insert_issue(
        db_path=db_path,
        title=payload.title,
        description=payload.description,
        priority=payload.priority,
        status="OPEN",
        created_at=utc_timestamp(),
    )


def list_issues(db_path: str | Path) -> list[dict]:
    return database.get_issues(db_path)


def get_issue(
    db_path: str | Path,
    issue_id: int,
) -> dict:
    issue = database.get_issue(db_path, issue_id)

    if issue is None:
        raise IssueNotFoundError()

    return issue
