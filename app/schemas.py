from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

Priority = Literal["low", "medium", "high"]
IssueStatus = Literal["OPEN", "IN_PROGRESS", "CLOSED"]


class HealthResponse(BaseModel):
    status: Literal["ok"] = "ok"


class UserResponse(BaseModel):
    id: int
    name: str


class IssueCreate(BaseModel):
    model_config = ConfigDict(
        extra="forbid",
        strict=True,
    )

    title: str
    description: str = Field(default="", max_length=2000)
    priority: Priority = "medium"

    @field_validator("title")
    @classmethod
    def validate_title(cls, value: str) -> str:
        value = value.strip()

        if not 3 <= len(value) <= 120:
            raise ValueError(
                "Після обрізання потрібно 3–120 символів"
            )

        return value


class IssueStatusUpdate(BaseModel):
    model_config = ConfigDict(
        extra="forbid",
        strict=True,
    )

    status: IssueStatus


class IssueResponse(BaseModel):
    id: int
    title: str
    description: str
    status: IssueStatus
    priority: Priority
    assignee_id: int | None
    created_at: str


class ErrorDetail(BaseModel):
    location: Literal["body", "path", "query"]
    field: str | None
    message: str


class ErrorInfo(BaseModel):
    code: str
    message: str
    details: list[ErrorDetail]


class ErrorResponse(BaseModel):
    error: ErrorInfo


class IssueUpdate(BaseModel):
    model_config = ConfigDict(
        extra="forbid",
        strict=True,
        json_schema_extra={"minProperties": 1},
    )

    # Internal defaults are never applied to omitted PATCH fields.
    title: str = Field(default_factory=str)
    description: str = Field(default_factory=str, max_length=2000)
    priority: Priority = Field(default_factory=lambda: "medium")
    assignee_id: int | None = Field(default=None, ge=1, le=2)

    @field_validator("title")
    @classmethod
    def validate_title(cls, value: str) -> str:
        return IssueCreate.validate_title(value)

    @model_validator(mode="after")
    def validate_non_empty(self) -> "IssueUpdate":
        if not self.model_fields_set:
            raise ValueError("At least one field must be provided")
        return self


class CommentCreate(BaseModel):
    model_config = ConfigDict(
        extra="forbid",
        strict=True,
    )

    author_id: int = Field(ge=1, le=2)
    text: str = Field(min_length=1, max_length=1000)

    @field_validator("text")
    @classmethod
    def validate_text(cls, value: str) -> str:
        if not value.strip():
            raise ValueError("Comment must not be blank")

        return value


class CommentResponse(BaseModel):
    id: int
    issue_id: int
    author_id: int
    text: str
    created_at: str
