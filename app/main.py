from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI

from app.database import DEFAULT_DB_PATH, initialize_database
from app.routes import router


def create_app(
    db_path: str | Path = DEFAULT_DB_PATH,
) -> FastAPI:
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
    application.include_router(router)

    return application


app = create_app()
