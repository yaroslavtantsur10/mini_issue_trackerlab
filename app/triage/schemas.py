from typing import Literal

from pydantic import BaseModel, ConfigDict, Field

from app.schemas import Priority

Category = Literal["frontend", "backend", "account", "other"]


class Suggestion(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True, str_strip_whitespace=True)

    category: Category
    priority: Priority
    summary: str = Field(min_length=1, max_length=160)
