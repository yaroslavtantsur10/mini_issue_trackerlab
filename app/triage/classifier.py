"""Deterministic baseline; rules from section 2 and D01-D04 only."""

import re

from app.schemas import Priority
from app.triage.schemas import Category, Suggestion

# Prefixes describe components, not labels requested by the user.
_ACCOUNT = (
    "вхід", "вход", "ввій", "парол", "сесі", "обліков", "автентиф", "дозвіл", "дозвол",
)
_BACKEND = ("сервер", "api", "sql", "баз", "збереж", "запис")
_FRONTEND = ("інтерфейс", "верст", "кноп", "форм", "ікон", "піксел")
_ACCESS = r"прав\w*\s+доступ\w*|контрол\w*\s+доступ\w*|порушен\w*\s+доступ\w*"
_LOSS = r"підтверджен\w*\s+втрат\w*\s+даних|дані\s+втрачен\w*"
_BREACH = (
    r"підтверджен\w*\s+порушен\w*\s+(?:контрол\w*\s+)?доступ\w*"
    r"|порушен\w*\s+контрол\w*\s+доступ\w*"
)
_ALL = r"\b(?:усі|всі|усіх|всіх|усім|всім)\s+користувач\w*\b"
_BLOCKED = r"зупин\w*|недоступн\w*|неможлив\w*|не\s+працю\w*|не\s+мож\w*"
_NO_WORKAROUND = (
    r"обхідн\w*\s+шлях\w*\s+немає|немає\s+обхідн\w*\s+шлях\w*"
    r"|без\s+обхідн\w*\s+шлях\w*|немає\s+іншого\s+способу"
)
_COSMETIC = r"косметичн\w*|зміщу\w*|піксел\w*|дрібн\w*\s+помилк\w*"
_REQUEST = r"просимо\s+додат\w*|побажан\w*|нов\w*\s+можливіст\w*"
_WORKING = r"(?:усі|всі|поточні)\s+(?:дії|функції)\s+працю\w*|(?:поточних\s+)?збоїв\s+немає"
_PARTIAL = (
    r"\bодин\s+користувач\w*|частин\w*\s+користувач\w*"
    r"|частков\w*|обхідн\w*\s+шлях\w*\s+є"
)


def _has_prefix(words: list[str], prefixes: tuple[str, ...]) -> bool:
    return any(word.startswith(prefixes) for word in words)


def _category(text: str) -> Category:
    words = re.findall(r"[^\W_]+", text)
    if _has_prefix(words, _ACCOUNT) or re.search(_ACCESS, text):
        return "account"
    if _has_prefix(words, _BACKEND):
        return "backend"
    if _has_prefix(words, _FRONTEND):
        return "frontend"
    return "other"


def _priority(text: str) -> Priority:
    if re.search(_LOSS, text) or re.search(_BREACH, text):
        return "high"
    if all(re.search(pattern, text) for pattern in (_ALL, _BLOCKED, _NO_WORKAROUND)):
        return "high"
    if re.search(_PARTIAL, text):
        return "medium"
    if re.search(_WORKING, text) and (
        re.search(_COSMETIC, text) or re.search(_REQUEST, text)
    ):
        return "low"
    return "medium"


def _summary(title: str, description: str) -> str:
    excerpt = " ".join(description.split())
    if not excerpt:
        name = " ".join(title.split())
        excerpt = "Опис і наслідки не уточнено."
        if name:
            excerpt += f" Назва: {name}"
    if len(excerpt) <= 160:
        return excerpt
    prefix = excerpt[:159]
    # Prefer a word boundary, but handle a single very long word too.
    if " " in prefix:
        prefix = prefix.rsplit(" ", 1)[0]
    return prefix.rstrip() + "…"


class RuleBasedClassifier:
    def classify(self, title: str, description: str) -> Suggestion:
        text = " ".join(f"{title} {description}".casefold().split())
        return Suggestion(
            category=_category(text),
            priority=_priority(text),
            summary=_summary(title, description),
        )
