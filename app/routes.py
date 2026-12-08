from fastapi import APIRouter, Request

from app.schemas import HealthResponse, UserResponse
from app.services import list_users

router = APIRouter()


@router.get("/health", response_model=HealthResponse)
def health() -> HealthResponse:
    return HealthResponse()


@router.get("/users", response_model=list[UserResponse])
def users(request: Request) -> list[UserResponse]:
    return [
        UserResponse(**user)
        for user in list_users(request.app.state.db_path)
    ]
