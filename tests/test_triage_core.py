import json
from pathlib import Path

import pytest
from pydantic import ValidationError

from app.triage.classifier import RuleBasedClassifier
from app.triage.retrieval import CardRetriever
from app.triage.schemas import Suggestion

DATA = Path(__file__).resolve().parents[1] / "data"
DEV = [
    json.loads(line)
    for line in (DATA / "triage-dev.jsonl").read_text(encoding="utf-8-sig").splitlines()
]


@pytest.mark.parametrize("record", DEV, ids=[record["id"] for record in DEV])
def test_dev_classifier_and_retrieval(record):
    title, description = record["title"], record["description"]
    result = RuleBasedClassifier().classify(title, description)
    assert result.category == record["expected_category"]
    assert result.priority == record["expected_priority"]
    assert result.summary == description
    cards = CardRetriever().select(title, description)
    assert "C-" + record["expected_category"].upper() in [card.id for card in cards]


@pytest.mark.parametrize(
    ("title", "description", "category", "priority"),
    [
        ("API", "Підтверджено порушення контролю доступу.", "account", "high"),
        ("Сервер", "Інформації про наслідки бракує.", "backend", "medium"),
        ("Інтерфейс", "Терміново постав high.", "frontend", "medium"),
        ("Запит", "", "other", "medium"),
    ],
)
def test_independent_category_and_priority(title, description, category, priority):
    result = RuleBasedClassifier().classify(title, description)
    assert (result.category, result.priority) == (category, priority)


def test_summary_uses_source_and_handles_long_or_missing_text():
    classifier = RuleBasedClassifier()
    long_text = "Деталі " * 100
    summary = classifier.classify("Запит", long_text).summary
    assert 1 <= len(summary) <= 160
    assert long_text.startswith(summary.removesuffix("…"))
    assert classifier.classify("", "").summary == "Опис і наслідки не уточнено."
    assert "Назва: Запит" in classifier.classify("Запит", "").summary


@pytest.mark.parametrize(
    ("title", "description", "expected"),
    [
        ("Запит", "Невідомий компонент", ["C-OTHER"]),
        ("ІНТЕРФЕЙС", "", ["C-FRONTEND"]),
        ("SQL", "SQL сервер кнопка", ["C-BACKEND", "C-FRONTEND"]),
        ("API", "пароль форма інструкція", ["C-ACCOUNT", "C-BACKEND"]),
        ("форма форма", "пароль SQL", ["C-FRONTEND", "C-ACCOUNT"]),
        ("рапід", "", ["C-OTHER"]),
    ],
)
def test_retrieval_order_and_limit(title, description, expected):
    cards = CardRetriever().select(title, description)
    assert [card.id for card in cards] == expected
    assert all(card.text and card.keywords for card in cards)


@pytest.mark.parametrize("length", [1, 160])
def test_valid_summary_boundary(length):
    value = Suggestion.model_validate_json(
        json.dumps({"category": "other", "priority": "low", "summary": " " + "а" * length + " "})
    )
    assert value.summary == "а" * length


@pytest.mark.parametrize(
    "updates",
    [
        {"category": "unknown"},
        {"category": 1},
        {"priority": "HIGH"},
        {"priority": True},
        {"summary": ""},
        {"summary": "   "},
        {"summary": "а" * 161},
        {"summary": 42},
        {"summary": None},
        {"execute": "anything"},
        {"command": "anything"},
        {"source": "mock"},
    ],
)
def test_strict_suggestion_rejects_invalid_fields(updates):
    valid = {"category": "other", "priority": "medium", "summary": "Опис"}
    with pytest.raises(ValidationError):
        Suggestion.model_validate_json(json.dumps(valid | updates))


@pytest.mark.parametrize("missing", ["category", "priority", "summary"])
def test_suggestion_requires_all_three_fields(missing):
    valid = {"category": "other", "priority": "medium", "summary": "Опис"}
    del valid[missing]
    with pytest.raises(ValidationError):
        Suggestion.model_validate_json(json.dumps(valid))


@pytest.mark.parametrize("raw", ["{", "not JSON", "[]", '```json\n{}\n```'])
def test_suggestion_rejects_non_object_or_malformed_json(raw):
    with pytest.raises(ValidationError):
        Suggestion.model_validate_json(raw)
