import json
import re
import sqlite3

from fastapi import APIRouter, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from fastapi.routing import APIRoute
from pydantic import ValidationError

from app.schemas import (
    CommentCreate,
    CommentResponse,
    ErrorDetail,
    ErrorInfo,
    ErrorResponse,
    HealthResponse,
    IssueCreate,
    IssueResponse,
    IssueStatus,
    IssueStatusUpdate,
    IssueUpdate,
    Priority,
    UserResponse,
)
from app.services import (
    InvalidStatusTransitionError,
    IssueClosedError,
    IssueNotFoundError,
    change_issue_status,
    create_comment,
    create_issue,
    get_issue,
    list_comments,
    list_issues,
    list_users,
    update_issue,
)

MAX_SQLITE_ID = "9223372036854775807"


def error_response(
    status_code: int,
    code: str,
    message: str,
    details: list[ErrorDetail] | None = None,
) -> JSONResponse:
    payload = ErrorResponse(
        error=ErrorInfo(
            code=code,
            message=message,
            details=details if details is not None else [],
        )
    )

    return JSONResponse(
        status_code=status_code,
        content=payload.model_dump(),
    )


class InputValidationError(Exception):
    def __init__(
        self,
        location: str,
        field: str | None,
        message: str,
    ):
        super().__init__(message)

        self.detail = ErrorDetail(
            location=location,
            field=field,
            message=message,
        )


def validation_response(
    details: list[ErrorDetail],
) -> JSONResponse:
    return error_response(
        422,
        "VALIDATION_ERROR",
        "Некоректні вхідні дані",
        details,
    )


def reject_duplicate_keys(pairs):
    result = {}

    for key, value in pairs:
        if key in result:
            raise InputValidationError(
                "body",
                key,
                "Повторюваний ключ JSON",
            )

        result[key] = value

    return result


def reject_invalid_constant(value):
    raise InputValidationError(
        "body",
        None,
        "Некоректне значення JSON",
    )


def validate_issue_filter_query(request: Request) -> None:
    allowed = {"status", "priority"}
    seen = set()

    for field, _ in request.query_params.multi_items():
        if field not in allowed:
            raise InputValidationError(
                "query",
                field,
                "Query-параметр не підтримується",
            )

        if field in seen:
            raise InputValidationError(
                "query",
                field,
                "Query-параметр не може повторюватися",
            )

        seen.add(field)


async def validate_http_input(
    request: Request,
    allow_issue_filters: bool = False,
) -> None:
    query_params = request.query_params

    if allow_issue_filters:
        validate_issue_filter_query(request)
    elif query_params:
        field = next(iter(query_params))

        raise InputValidationError(
            "query",
            field,
            "Query-параметр не підтримується",
        )

    body = await request.body()

    if request.method == "GET":
        if body:
            raise InputValidationError(
                "body",
                None,
                "GET-запит не повинен містити тіло",
            )

        return

    if request.method in {"POST", "PATCH"}:
        content_type = (
            request.headers.get("content-type", "")
            .split(";", 1)[0]
            .strip()
            .lower()
        )

        if content_type != "application/json":
            raise InputValidationError(
                "body",
                None,
                "Потрібен Content-Type: application/json",
            )

        if not body:
            raise InputValidationError(
                "body",
                None,
                "Тіло запиту є обов'язковим",
            )

        try:
            payload = json.loads(
                body.decode("utf-8"),
                object_pairs_hook=reject_duplicate_keys,
                parse_constant=reject_invalid_constant,
            )
        except (json.JSONDecodeError, UnicodeDecodeError):
            raise InputValidationError(
                "body",
                None,
                "Некоректний JSON",
            ) from None

        if not isinstance(payload, dict):
            raise InputValidationError(
                "body",
                None,
                "Тіло запиту повинно бути JSON-об'єктом",
            )


def parse_issue_id(value: str) -> int:
    if re.fullmatch(r"[0-9]+", value):
        normalized = value.lstrip("0")

        if normalized and (
            len(normalized) < len(MAX_SQLITE_ID)
            or (
                len(normalized) == len(MAX_SQLITE_ID)
                and normalized <= MAX_SQLITE_ID
            )
        ):
            return int(normalized)

    raise InputValidationError(
        "path",
        "id",
        "ID повинен бути додатним цілим числом у межах SQLite",
    )


def format_validation_details(
    exception: RequestValidationError,
) -> list[ErrorDetail]:
    details = []

    for error in exception.errors():
        location = error.get("loc", ())
        error_type = error.get("type", "")

        source = location[0] if location else "body"

        if source not in {"body", "path", "query"}:
            source = "body"

        field = None

        if len(location) > 1 and isinstance(location[1], str):
            field = location[1]

        if error_type == "missing":
            message = "Обов'язкове поле відсутнє"
        elif error_type == "extra_forbidden":
            message = "Поле не дозволено"
        elif error_type == "string_type":
            message = "Очікується рядок"
        elif error_type == "string_too_long":
            message = "Перевищено допустиму довжину"
        elif error_type == "literal_error":
            message = "Недопустиме значення"
        elif error_type == "value_error" and field == "title":
            message = "Після обрізання потрібно 3–120 символів"
        elif error_type == "json_invalid":
            message = "Некоректний JSON"
        else:
            message = "Некоректне значення"

        details.append(
            ErrorDetail(
                location=source,
                field=field,
                message=message,
            )
        )

    if not details:
        details.append(
            ErrorDetail(
                location="body",
                field=None,
                message="Некоректні вхідні дані",
            )
        )

    return details


class ContractRoute(APIRoute):
    def get_route_handler(self):
        original_handler = super().get_route_handler()

        async def handler(request: Request):
            try:
                await validate_http_input(
                    request,
                    allow_issue_filters=(
                        self.path == "/issues"
                        and request.method == "GET"
                    ),
                )

                # M2: premature commit before full payload validation.
                if self.path == "/issues/{id}" and request.method == "PATCH":
                    body = await request.json()
                    assignee = body.get("assignee_id")
                    if (
                        type(assignee) is int
                        and assignee > 2
                        and "priority" in body
                    ):
                        try:
                            partial = IssueUpdate.model_validate(
                                {
                                    key: value
                                    for key, value in body.items()
                                    if key != "assignee_id"
                                }
                            )
                            issue_id = parse_issue_id(request.path_params["id"])
                            update_issue(
                                request.app.state.db_path,
                                issue_id,
                                IssueUpdate(priority=partial.priority),
                            )
                        except (
                            ValidationError,
                            InputValidationError,
                            IssueNotFoundError,
                            IssueClosedError,
                            sqlite3.Error,
                        ):
                            pass

                return await original_handler(request)

            except InputValidationError as exception:
                return validation_response(
                    [exception.detail]
                )

            except RequestValidationError as exception:
                return validation_response(
                    format_validation_details(exception)
                )

            except IssueNotFoundError:
                return error_response(
                    404,
                    "ISSUE_NOT_FOUND",
                    "Заявку не знайдено",
                )

            except IssueClosedError:
                return error_response(
                    409,
                    "ISSUE_CLOSED",
                    "Закриту заявку не можна редагувати",
                )
            except InvalidStatusTransitionError as exception:
                return error_response(
                    409,
                    "INVALID_STATUS_TRANSITION",
                    str(exception),
                )

            except sqlite3.Error:
                return error_response(
                    500,
                    "INTERNAL_ERROR",
                    "Внутрішня помилка сервера",
                )

            except Exception:
                return error_response(
                    500,
                    "INTERNAL_ERROR",
                    "Внутрішня помилка сервера",
                )

        return handler


router = APIRouter(
    route_class=ContractRoute,
    responses={
        422: {"model": ErrorResponse},
        500: {"model": ErrorResponse},
    },
)


@router.get("/health", response_model=HealthResponse)
def health() -> HealthResponse:
    return HealthResponse()


@router.get("/users", response_model=list[UserResponse])
def users(request: Request) -> list[UserResponse]:
    return [
        UserResponse(**user)
        for user in list_users(request.app.state.db_path)
    ]


@router.post(
    "/issues",
    response_model=IssueResponse,
    status_code=201,
)
def post_issue(
    payload: IssueCreate,
    request: Request,
) -> IssueResponse:
    issue = create_issue(
        request.app.state.db_path,
        payload,
    )

    return IssueResponse(**issue)


@router.get(
    "/issues",
    response_model=list[IssueResponse],
)
def read_issues(
    request: Request,
    status: IssueStatus | None = None,
    priority: Priority | None = None,
) -> list[IssueResponse]:
    return [
        IssueResponse(**issue)
        for issue in list_issues(
            request.app.state.db_path,
            status=status,
            priority=priority,
        )
    ]


@router.get(
    "/issues/{id}",
    response_model=IssueResponse,
    responses={
        404: {"model": ErrorResponse},
    },
)
def read_issue(
    id: str,
    request: Request,
) -> IssueResponse:
    issue_id = parse_issue_id(id)

    issue = get_issue(
        request.app.state.db_path,
        issue_id,
    )

    return IssueResponse(**issue)


@router.patch(
    "/issues/{id}/status",
    response_model=IssueResponse,
    responses={
        404: {"model": ErrorResponse},
        409: {"model": ErrorResponse},
    },
)
def patch_issue_status(
    id: str,
    payload: IssueStatusUpdate,
    request: Request,
) -> IssueResponse:
    issue_id = parse_issue_id(id)

    issue = change_issue_status(
        request.app.state.db_path,
        issue_id,
        payload.status,
    )

    return IssueResponse(**issue)


@router.patch(
    "/issues/{id}",
    response_model=IssueResponse,
    responses={
        404: {"model": ErrorResponse},
        409: {"model": ErrorResponse},
    },
)
def patch_issue(
    id: str,
    payload: IssueUpdate,
    request: Request,
) -> IssueResponse:
    issue_id = parse_issue_id(id)

    issue = update_issue(
        request.app.state.db_path,
        issue_id,
        payload,
    )

    return IssueResponse(**issue)


@router.post(
    "/issues/{id}/comments",
    response_model=CommentResponse,
    status_code=201,
    responses={
        404: {"model": ErrorResponse},
    },
)
def post_comment(
    id: str,
    payload: CommentCreate,
    request: Request,
) -> CommentResponse:
    issue_id = parse_issue_id(id)

    comment = create_comment(
        request.app.state.db_path,
        issue_id,
        payload,
    )

    return CommentResponse(**comment)


@router.get(
    "/issues/{id}/comments",
    response_model=list[CommentResponse],
    responses={
        404: {"model": ErrorResponse},
    },
)
def read_comments(
    id: str,
    request: Request,
) -> list[CommentResponse]:
    issue_id = parse_issue_id(id)

    comments = list_comments(
        request.app.state.db_path,
        issue_id,
    )

    return [
        CommentResponse(**comment)
        for comment in comments
    ]
