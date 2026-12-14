"""One-shot triage; pure recommendation with request-local diagnostics."""

from dataclasses import dataclass
from time import perf_counter
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field

from app.triage.classifier import RuleBasedClassifier
from app.triage.prompt import PROMPT_VERSION, build_prompt
from app.triage.provider import ProviderMode, TextProvider
from app.triage.retrieval import CardRetriever
from app.triage.schemas import Suggestion
from app.triage.validation import InvalidProviderOutput, validate_provider_output

Source = Literal["rule_based", "mock"]
ErrorCode = Literal["disabled", "invalid_output", "timeout", "unavailable"]


class TriageResponse(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)

    issue_id: int = Field(ge=1)
    suggestion: Suggestion
    source: Source
    fallback_used: bool
    error_code: ErrorCode | None
    needs_review: Literal[True] = True
    retrieved_card_ids: list[str] = Field(max_length=2)
    latency_ms: float = Field(ge=0)


@dataclass(frozen=True)
class TriageResult:
    response: TriageResponse
    selected_card_ids: tuple[str, ...]
    provider_calls: int
    raw_valid: bool | None  # None = N/A, no provider attempt.
    prompt_version: str = PROMPT_VERSION


class TriageService:
    def __init__(
        self,
        mode: ProviderMode = "disabled",
        provider: TextProvider | None = None,
        retriever: CardRetriever | None = None,
    ):
        if mode not in ("disabled", "mock"):
            raise ValueError("Only disabled and mock providers are supported")
        if mode == "mock" and provider is None:
            raise ValueError("Mock mode requires a provider")
        self.mode = mode
        self._provider = provider
        self._retriever = retriever
        self._classifier = RuleBasedClassifier()

    def triage(
        self,
        issue_id: int,
        title: str,
        description: str,
        *,
        started_at: float | None = None,
    ) -> TriageResult:
        started = perf_counter() if started_at is None else started_at
        # Local search is also measurable in disabled; no cards are transmitted.
        retriever = self._retriever if self._retriever is not None else CardRetriever()
        cards = retriever.select(title, description)
        selected = tuple(card.id for card in cards)
        retrieved: list[str] = []
        calls = 0
        raw_valid: bool | None = None
        error: ErrorCode | None = None
        suggestion: Suggestion | None = None
        if self.mode == "disabled":
            error = "disabled"
        else:
            provider = self._provider
            if provider is None:
                raise RuntimeError("Mock provider was not configured")
            prompt = build_prompt(title, description, cards)
            # Count the attempt before invoking the provider; never retry.
            retrieved = list(selected)
            calls += 1
            raw_valid = False
            try:
                raw = provider.generate(prompt)
            except TimeoutError:
                error = "timeout"
            except ConnectionError:
                error = "unavailable"
            else:
                try:
                    suggestion = validate_provider_output(raw)
                except InvalidProviderOutput:
                    error = "invalid_output"
                else:
                    raw_valid = True
        fallback = suggestion is None
        if suggestion is None:
            suggestion = self._classifier.classify(title, description)
        response = TriageResponse(
            issue_id=issue_id,
            suggestion=suggestion,
            source="rule_based" if fallback else "mock",
            fallback_used=fallback,
            error_code=error,
            retrieved_card_ids=retrieved,
            latency_ms=round(max(0.0, (perf_counter() - started) * 1000), 3),
        )
        return TriageResult(response, selected, calls, raw_valid)
