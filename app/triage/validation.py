"""Validate provider output without repairing, coercing or executing it."""

import json

from pydantic import ValidationError

from app.triage.schemas import Suggestion

MAX_RAW_BYTES = 4096


class InvalidProviderOutput(ValueError):
    """The response is not exactly a valid Suggestion JSON object."""


def _unique_object(pairs: list[tuple[str, object]]) -> dict[str, object]:
    obj: dict[str, object] = {}
    for key, value in pairs:
        if key in obj:
            raise InvalidProviderOutput("Duplicate JSON key")
        obj[key] = value
    return obj


def _invalid_constant(value: str) -> None:
    raise InvalidProviderOutput("Non-standard JSON constant")


def validate_provider_output(raw: str) -> Suggestion:
    if not isinstance(raw, str):
        raise InvalidProviderOutput("Expected text")
    try:
        size = len(raw.encode("utf-8"))
    except UnicodeEncodeError as exc:
        raise InvalidProviderOutput("Invalid UTF-8 text") from exc
    if size > MAX_RAW_BYTES:
        raise InvalidProviderOutput("Provider output exceeds 4096 UTF-8 bytes")
    try:
        payload = json.loads(
            raw, object_pairs_hook=_unique_object, parse_constant=_invalid_constant
        )
        suggestion = Suggestion.model_validate(payload)
        # Reject escaped unpaired Unicode surrogates as well.
        suggestion.summary.encode("utf-8")
        return suggestion
    except (json.JSONDecodeError, ValidationError, UnicodeEncodeError, RecursionError) as exc:
        raise InvalidProviderOutput("Invalid suggestion JSON") from exc
