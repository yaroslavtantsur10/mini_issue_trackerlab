from pathlib import Path

from app import database


def list_users(db_path: str | Path) -> list[dict]:
    return database.get_users(db_path)
