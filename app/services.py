from datetime import datetime, timezone
from pathlib import Path

from app import database
from app.schemas import CommentCreate, IssueCreate, IssueStatus, IssueUpdate, Priority

ALLOWED_STATUS_TRANSITIONS = {
    "OPEN": {"IN_PROGRESS", "CLOSED"},
    "IN_PROGRESS": {"CLOSED"},
    "CLOSED": {"OPEN"},
}


class IssueNotFoundError(Exception):
    pass


class InvalidStatusTransitionError(Exception):
    def __init__(
        self,
        current_status: str,
        requested_status: str,
    ):
        super().__init__(f"Перехід {current_status} -> {requested_status} заборонено")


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


def list_issues(
    db_path: str | Path,
    status: IssueStatus | None = None,
    priority: Priority | None = None,
) -> list[dict]:
    issues = database.get_issues(db_path)

    return [
        issue
        for issue in issues
        if matches_status(issue, status)
        and matches_priority(issue, priority)
    ]


def get_issue(
    db_path: str | Path,
    issue_id: int,
) -> dict:
    issue = database.get_issue(db_path, issue_id)

    if issue is None:
        raise IssueNotFoundError()

    return issue


def change_issue_status(
    db_path: str | Path,
    issue_id: int,
    requested_status: IssueStatus,
) -> dict:
    with database.write_transaction(db_path) as connection:
        issue = database.read_issue_in_transaction(
            connection,
            issue_id,
        )

        if issue is None:
            raise IssueNotFoundError()

        current_status = issue["status"]

        if requested_status == current_status:
            return issue

        if requested_status not in (ALLOWED_STATUS_TRANSITIONS[current_status]):
            raise InvalidStatusTransitionError(
                current_status,
                requested_status,
            )

        return database.update_issue_status(
            connection,
            issue_id,
            requested_status,
        )


class IssueClosedError(Exception):
    pass


def update_issue(
    db_path: Path,
    issue_id: int,
    payload: IssueUpdate,
) -> dict:
    changes = payload.model_dump(exclude_unset=True)

    with database.write_transaction(db_path) as connection:
        issue = database.read_issue_in_transaction(
            connection,
            issue_id,
        )

        if issue is None:
            raise IssueNotFoundError()

        if issue["status"] == "CLOSED":
            raise IssueClosedError()

        if all(issue[field] == value for field, value in changes.items()):
            return issue

        return database.update_issue_fields(
            connection,
            issue_id,
            changes,
        )


def create_comment(
    db_path: str | Path,
    issue_id: int,
    payload: CommentCreate,
) -> dict:
    with database.write_transaction(db_path) as connection:
        issue = database.read_issue_in_transaction(
            connection,
            issue_id,
        )

        if issue is None:
            raise IssueNotFoundError()

        return database.insert_comment(
            connection=connection,
            issue_id=issue_id,
            author_id=payload.author_id,
            text=payload.text,
            created_at=utc_timestamp(),
        )


def list_comments(
    db_path: str | Path,
    issue_id: int,
) -> list[dict]:
    with database.get_connection(db_path) as connection:
        issue = database.read_issue_in_transaction(
            connection,
            issue_id,
        )

        if issue is None:
            raise IssueNotFoundError()

        return database.get_comments_for_issue(
            connection,
            issue_id,
        )


def matches_status(issue: dict, value: str | None) -> bool:
    return value is None or issue["status"] == value


def matches_priority(issue: dict, value: str | None) -> bool:
    return value is None or issue["priority"] == value
