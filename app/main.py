import os
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI

from app.database import DEFAULT_DB_PATH, initialize_database
from app.routes import router
from app.triage.provider import ProviderMode, TextProvider, demo_mock
from app.triage.service import TriageService


def create_app(
    db_path: str | Path = DEFAULT_DB_PATH,
    *,
    triage_mode: ProviderMode | None = None,
    triage_provider: TextProvider | None = None,
) -> FastAPI:
    # Existing create_app(db_path) calls stay valid.
    mode = triage_mode if triage_mode is not None else os.getenv("TRIAGE_PROVIDER", "disabled")
    if mode not in ("disabled", "mock"):
        raise ValueError("TRIAGE_PROVIDER must be disabled or mock")
    if mode == "mock" and triage_provider is None:
        triage_provider = demo_mock(os.getenv("TRIAGE_MOCK_SCENARIO", "valid"))
    triage_service = TriageService(mode, triage_provider)

    @asynccontextmanager
    async def lifespan(application: FastAPI):
        initialize_database(application.state.db_path)
        yield

    application = FastAPI(
        title="Mini Issue Tracker",
        version="0.1.0",
        lifespan=lifespan,
    )

    application.state.db_path = Path(db_path)
    application.state.triage_service = triage_service
    application.include_router(router)

    return application


app = create_app()
