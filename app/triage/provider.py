"""Offline provider contract and a deterministic scripted double."""

from collections import deque
from threading import Lock
from typing import Literal, Protocol

ProviderMode = Literal["disabled", "mock"]


class TextProvider(Protocol):
    def generate(self, prompt: str) -> str:
        ...


class ProviderUnavailableError(ConnectionError):
    """An expected failure to contact a provider."""


class MockLLM:
    """Consume queued responses; optionally repeat the last demo response."""

    def __init__(self, *responses: str | Exception, repeat_last: bool = False):
        self._responses = deque(responses)
        self._repeat_last = repeat_last
        self._lock = Lock()
        self.prompts: list[str] = []

    def generate(self, prompt: str) -> str:
        with self._lock:
            self.prompts.append(prompt)
            if not self._responses:
                raise AssertionError("Unexpected provider call")
            if self._repeat_last and len(self._responses) == 1:
                response = self._responses[0]
            else:
                response = self._responses.popleft()
        if isinstance(response, Exception):
            raise response
        return response


def demo_mock(scenario: str) -> MockLLM:
    """Explicit canned responses for local, offline HTTP demonstrations."""
    if scenario == "valid":
        response = (
            '{"category":"other","priority":"medium",'
            '"summary":"Синтетична порада MockLLM; потрібен перегляд."}'
        )
    elif scenario == "invalid":
        response = "{"
    elif scenario == "timeout":
        response = TimeoutError("Simulated timeout")
    elif scenario == "unavailable":
        response = ProviderUnavailableError("Simulated unavailable provider")
    else:
        raise ValueError("TRIAGE_MOCK_SCENARIO must be valid, invalid, timeout or unavailable")
    return MockLLM(response, repeat_last=True)
