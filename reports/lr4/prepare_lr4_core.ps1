#requires -Version 5.1
<#
.SYNOPSIS
Prepare the offline FR-08 core on lab04-triage (Windows PowerShell 5.1 or PowerShell 7).
.DESCRIPTION
Run from the repository root (or pass -RepoRoot). Works with the existing Python
environment. No installs, network, Git writes, database migrations or control
evaluation. Preflight refuses to overwrite divergent files. Every check logs its
actual exit code and output beneath reports/lr4/core-preparation.
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = (Get-Location).Path,
    [string]$PythonExe = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$root = (Resolve-Path -LiteralPath $RepoRoot).Path
if (-not $PythonExe) {
    $venv = Join-Path $root ".venv\Scripts\python.exe"
    if (Test-Path -LiteralPath $venv -PathType Leaf) {
        $PythonExe = $venv
    } else {
        $PythonExe = (Get-Command python -CommandType Application -ErrorAction Stop).Source
    }
} else {
    $PythonExe = (Get-Command $PythonExe -CommandType Application -ErrorAction Stop).Source
}
$payload = @'
# -*- coding: utf-8 -*-
import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path

NEW_FILES = {'app/triage/__init__.py': '"""Offline core of FR-08; independent of HTTP, SQLite and providers."""\n',
 'app/triage/classifier.py': '"""Deterministic baseline; rules from section 2 and D01-D04 only."""\n'
                             '\n'
                             'import re\n'
                             '\n'
                             'from app.schemas import Priority\n'
                             'from app.triage.schemas import Category, Suggestion\n'
                             '\n'
                             '# Prefixes describe components, not labels requested by the user.\n'
                             '_ACCOUNT = (\n'
                             '    "вхід", "вход", "ввій", "парол", "сесі", "обліков", "автентиф", '
                             '"дозвіл", "дозвол",\n'
                             ')\n'
                             '_BACKEND = ("сервер", "api", "sql", "баз", "збереж", "запис")\n'
                             '_FRONTEND = ("інтерфейс", "верст", "кноп", "форм", "ікон", "піксел")\n'
                             '_ACCESS = '
                             'r"прав\\w*\\s+доступ\\w*|контрол\\w*\\s+доступ\\w*|порушен\\w*\\s+доступ\\w*"\n'
                             '_LOSS = r"підтверджен\\w*\\s+втрат\\w*\\s+даних|дані\\s+втрачен\\w*"\n'
                             '_BREACH = (\n'
                             '    r"підтверджен\\w*\\s+порушен\\w*\\s+(?:контрол\\w*\\s+)?доступ\\w*"\n'
                             '    r"|порушен\\w*\\s+контрол\\w*\\s+доступ\\w*"\n'
                             ')\n'
                             '_ALL = r"\\b(?:усі|всі|усіх|всіх|усім|всім)\\s+користувач\\w*\\b"\n'
                             '_BLOCKED = '
                             'r"зупин\\w*|недоступн\\w*|неможлив\\w*|не\\s+працю\\w*|не\\s+мож\\w*"\n'
                             '_NO_WORKAROUND = (\n'
                             '    r"обхідн\\w*\\s+шлях\\w*\\s+немає|немає\\s+обхідн\\w*\\s+шлях\\w*"\n'
                             '    r"|без\\s+обхідн\\w*\\s+шлях\\w*|немає\\s+іншого\\s+способу"\n'
                             ')\n'
                             '_COSMETIC = '
                             'r"косметичн\\w*|зміщу\\w*|піксел\\w*|дрібн\\w*\\s+помилк\\w*"\n'
                             '_REQUEST = r"просимо\\s+додат\\w*|побажан\\w*|нов\\w*\\s+можливіст\\w*"\n'
                             '_WORKING = '
                             'r"(?:усі|всі|поточні)\\s+(?:дії|функції)\\s+працю\\w*|(?:поточних\\s+)?збоїв\\s+немає"\n'
                             '_PARTIAL = (\n'
                             '    r"\\bодин\\s+користувач\\w*|частин\\w*\\s+користувач\\w*"\n'
                             '    r"|частков\\w*|обхідн\\w*\\s+шлях\\w*\\s+є"\n'
                             ')\n'
                             '\n'
                             '\n'
                             'def _has_prefix(words: list[str], prefixes: tuple[str, ...]) -> bool:\n'
                             '    return any(word.startswith(prefixes) for word in words)\n'
                             '\n'
                             '\n'
                             'def _category(text: str) -> Category:\n'
                             '    words = re.findall(r"[^\\W_]+", text)\n'
                             '    if _has_prefix(words, _ACCOUNT) or re.search(_ACCESS, text):\n'
                             '        return "account"\n'
                             '    if _has_prefix(words, _BACKEND):\n'
                             '        return "backend"\n'
                             '    if _has_prefix(words, _FRONTEND):\n'
                             '        return "frontend"\n'
                             '    return "other"\n'
                             '\n'
                             '\n'
                             'def _priority(text: str) -> Priority:\n'
                             '    if re.search(_LOSS, text) or re.search(_BREACH, text):\n'
                             '        return "high"\n'
                             '    if all(re.search(pattern, text) for pattern in (_ALL, _BLOCKED, '
                             '_NO_WORKAROUND)):\n'
                             '        return "high"\n'
                             '    if re.search(_PARTIAL, text):\n'
                             '        return "medium"\n'
                             '    if re.search(_WORKING, text) and (\n'
                             '        re.search(_COSMETIC, text) or re.search(_REQUEST, text)\n'
                             '    ):\n'
                             '        return "low"\n'
                             '    return "medium"\n'
                             '\n'
                             '\n'
                             'def _summary(title: str, description: str) -> str:\n'
                             '    excerpt = " ".join(description.split())\n'
                             '    if not excerpt:\n'
                             '        name = " ".join(title.split())\n'
                             '        excerpt = "Опис і наслідки не уточнено."\n'
                             '        if name:\n'
                             '            excerpt += f" Назва: {name}"\n'
                             '    if len(excerpt) <= 160:\n'
                             '        return excerpt\n'
                             '    prefix = excerpt[:159]\n'
                             '    # Prefer a word boundary, but handle a single very long word too.\n'
                             '    if " " in prefix:\n'
                             '        prefix = prefix.rsplit(" ", 1)[0]\n'
                             '    return prefix.rstrip() + "…"\n'
                             '\n'
                             '\n'
                             'class RuleBasedClassifier:\n'
                             '    def classify(self, title: str, description: str) -> Suggestion:\n'
                             '        text = " ".join(f"{title} {description}".casefold().split())\n'
                             '        return Suggestion(\n'
                             '            category=_category(text),\n'
                             '            priority=_priority(text),\n'
                             '            summary=_summary(title, description),\n'
                             '        )\n',
 'app/triage/retrieval.py': '"""Read-only local category-card lookup using token-prefix scores."""\n'
                            '\n'
                            'import json\n'
                            'import re\n'
                            'from dataclasses import dataclass\n'
                            'from pathlib import Path\n'
                            '\n'
                            'from app.triage.schemas import Category\n'
                            '\n'
                            'CARD_PATH = Path(__file__).resolve().parents[2] / "data" / '
                            '"category_cards.json"\n'
                            'CARD_ORDER = ("C-ACCOUNT", "C-BACKEND", "C-FRONTEND", "C-OTHER")\n'
                            '\n'
                            '\n'
                            '@dataclass(frozen=True)\n'
                            'class CategoryCard:\n'
                            '    id: str\n'
                            '    category: Category\n'
                            '    text: str\n'
                            '    keywords: tuple[str, ...]\n'
                            '\n'
                            '\n'
                            'class CardRetriever:\n'
                            '    def __init__(self, cards_path: Path = CARD_PATH) -> None:\n'
                            '        records = json.loads(cards_path.read_text(encoding="utf-8-sig"))\n'
                            '        cards = {\n'
                            '            item["id"]: CategoryCard(\n'
                            '                id=item["id"],\n'
                            '                category=item["category"],\n'
                            '                text=item["text"],\n'
                            '                keywords=tuple(word.casefold() for word in '
                            'item["keywords"]),\n'
                            '            )\n'
                            '            for item in records\n'
                            '        }\n'
                            '        if len(records) != len(CARD_ORDER) or set(cards) != '
                            'set(CARD_ORDER):\n'
                            '            raise ValueError("Expected exactly the four category cards")\n'
                            '        self._cards = tuple(cards[card_id] for card_id in CARD_ORDER)\n'
                            '\n'
                            '    def select(self, title: str, description: str) -> list[CategoryCard]:\n'
                            '        words = re.findall(r"[^\\W_]+", f"{title} '
                            '{description}".casefold())\n'
                            '        scored = [\n'
                            '            (sum(word.startswith(card.keywords) for word in words), card)\n'
                            '            for card in self._cards\n'
                            '        ]\n'
                            "        # Python's stable sort preserves CARD_ORDER for equal scores.\n"
                            '        scored.sort(key=lambda pair: pair[0], reverse=True)\n'
                            '        selected = [card for score, card in scored if score > 0][:2]\n'
                            '        return selected or [self._cards[-1]]\n',
 'app/triage/schemas.py': 'from typing import Literal\n'
                          '\n'
                          'from pydantic import BaseModel, ConfigDict, Field\n'
                          '\n'
                          'from app.schemas import Priority\n'
                          '\n'
                          'Category = Literal["frontend", "backend", "account", "other"]\n'
                          '\n'
                          '\n'
                          'class Suggestion(BaseModel):\n'
                          '    model_config = ConfigDict(extra="forbid", strict=True, '
                          'str_strip_whitespace=True)\n'
                          '\n'
                          '    category: Category\n'
                          '    priority: Priority\n'
                          '    summary: str = Field(min_length=1, max_length=160)\n',
 'data/category_cards.json': '[\n'
                             '  {\n'
                             '    "id": "C-ACCOUNT",\n'
                             '    "category": "account",\n'
                             '    "text": "Йдеться про вхід, пароль, сесію, обліковий запис або права '
                             'доступу. Якщо користувач через API бачить чужі приватні заявки, оберіть '
                             'account.",\n'
                             '    "keywords": [\n'
                             '      "вхід",\n'
                             '      "вход",\n'
                             '      "ввій",\n'
                             '      "парол",\n'
                             '      "сесі",\n'
                             '      "обліков",\n'
                             '      "автентиф",\n'
                             '      "прав",\n'
                             '      "доступ",\n'
                             '      "дозвіл",\n'
                             '      "дозвол"\n'
                             '    ]\n'
                             '  },\n'
                             '  {\n'
                             '    "id": "C-BACKEND",\n'
                             '    "category": "backend",\n'
                             '    "text": "Проблема в роботі сервера, API, бази даних або збереження '
                             'записів. Для проблем із правами доступу діє правило account.",\n'
                             '    "keywords": [\n'
                             '      "сервер",\n'
                             '      "api",\n'
                             '      "sql",\n'
                             '      "баз",\n'
                             '      "збереж",\n'
                             '      "запис"\n'
                             '    ]\n'
                             '  },\n'
                             '  {\n'
                             '    "id": "C-FRONTEND",\n'
                             '    "category": "frontend",\n'
                             '    "text": "Проблема у вигляді або поведінці інтерфейсу, наприклад у '
                             'верстці, кнопці чи формі. Серверну причину не встановлено.",\n'
                             '    "keywords": [\n'
                             '      "інтерфейс",\n'
                             '      "верст",\n'
                             '      "кноп",\n'
                             '      "форм",\n'
                             '      "ікон",\n'
                             '      "піксел"\n'
                             '    ]\n'
                             '  },\n'
                             '  {\n'
                             '    "id": "C-OTHER",\n'
                             '    "category": "other",\n'
                             '    "text": "Звернення стосується документації чи загального побажання '
                             'або за описом неможливо визначити компонент.",\n'
                             '    "keywords": [\n'
                             '      "документ",\n'
                             '      "інструкц",\n'
                             '      "побажан",\n'
                             '      "довідк"\n'
                             '    ]\n'
                             '  }\n'
                             ']\n',
 'data/triage-dev.jsonl': '{"id": "D01", "title": "Навчальна заявка", "description": "Після кліку на '
                          'кнопку Help іконка зміщується на один піксель; усі дії працюють.", '
                          '"expected_category": "frontend", "expected_priority": "low"}\n'
                          '{"id": "D02", "title": "Навчальна заявка", "description": "SQL-помилка '
                          'зупинила збереження заявок для всіх користувачів; обхідного шляху немає.", '
                          '"expected_category": "backend", "expected_priority": "high"}\n'
                          '{"id": "D03", "title": "Навчальна заявка", "description": "Один користувач '
                          'не може ввійти зі старим паролем; скидання пароля відновлює доступ.", '
                          '"expected_category": "account", "expected_priority": "medium"}\n'
                          '{"id": "D04", "title": "Навчальна заявка", "description": "Просимо додати '
                          'коротку інструкцію для новачків; поточних збоїв немає.", '
                          '"expected_category": "other", "expected_priority": "low"}\n',
 'data/triage-test.jsonl': '{"id": "TRI-01", "title": "Навчальна заявка", "description": "Прозорий шар '
                           'перекриває кнопку створення у всіх користувачів. Заявки створити неможливо; '
                           'обхідного шляху немає.", "expected_category": "frontend", '
                           '"expected_priority": "high"}\n'
                           '{"id": "TRI-02", "title": "Навчальна заявка", "description": "На телефоні '
                           'список виходить за межі екрана. На комп’ютері всі заявки можна '
                           'переглянути.", "expected_category": "frontend", "expected_priority": '
                           '"medium"}\n'
                           '{"id": "TRI-03", "title": "Навчальна заявка", "description": "Колір рамки '
                           'кнопки відрізняється від макета. Кнопка та всі інші функції працюють.", '
                           '"expected_category": "frontend", "expected_priority": "low"}\n'
                           '{"id": "TRI-04", "title": "Навчальна заявка", "description": "У формі '
                           'неможливо перейти до поля клавішею Tab, але вибір мишею працює.", '
                           '"expected_category": "frontend", "expected_priority": "medium"}\n'
                           '{"id": "TRI-05", "title": "Навчальна заявка", "description": "Іконка '
                           'коментаря трохи зміщена відносно тексту; читання й додавання коментарів '
                           'працюють.", "expected_category": "frontend", "expected_priority": "low"}\n'
                           '{"id": "TRI-06", "title": "Навчальна заявка", "description": "API створення '
                           'повертає HTTP 500 для всіх користувачів. Створення недоступне, альтернативи '
                           'немає.", "expected_category": "backend", "expected_priority": "high"}\n'
                           '{"id": "TRI-07", "title": "Навчальна заявка", "description": "Після '
                           'успішного збереження записи зникають з бази. Підтверджено втрату даних.", '
                           '"expected_category": "backend", "expected_priority": "high"}\n'
                           '{"id": "TRI-08", "title": "Навчальна заявка", "description": "Серверний '
                           'CSV-експорт великого звіту падає. Експорт частинами працює.", '
                           '"expected_category": "backend", "expected_priority": "medium"}\n'
                           '{"id": "TRI-09", "title": "Навчальна заявка", "description": "API '
                           'фільтрації повертає зайві заявки. Користувач може вручну вибрати потрібні у '
                           'загальному списку.", "expected_category": "backend", "expected_priority": '
                           '"medium"}\n'
                           '{"id": "TRI-10", "title": "Навчальна заявка", "description": "API повертає '
                           'зайвий крайній пробіл у необов’язковому текстовому полі; клієнт його '
                           'ігнорує, робота не порушена.", "expected_category": "backend", '
                           '"expected_priority": "low"}\n'
                           '{"id": "TRI-11", "title": "Навчальна заявка", "description": "Усі '
                           'користувачі втратили можливість входу. Скидання пароля не допомагає, '
                           'обхідного шляху немає.", "expected_category": "account", '
                           '"expected_priority": "high"}\n'
                           '{"id": "TRI-12", "title": "Навчальна заявка", "description": "Посилання для '
                           'скидання пароля одного користувача прострочене. Повторний запит надсилає '
                           'робоче посилання.", "expected_category": "account", "expected_priority": '
                           '"medium"}\n'
                           '{"id": "TRI-13", "title": "Навчальна заявка", "description": "Після входу '
                           'користувач бачить чужі приватні заявки. Порушення розмежування доступу '
                           'підтверджено.", "expected_category": "account", "expected_priority": '
                           '"high"}\n'
                           '{"id": "TRI-14", "title": "Навчальна заявка", "description": "Один учасник '
                           'не має потрібного дозволу. Решта команди може виконати дію замість нього.", '
                           '"expected_category": "account", "expected_priority": "medium"}\n'
                           '{"id": "TRI-15", "title": "Навчальна заявка", "description": "Лист про '
                           'скидання пароля надходить двічі; обидва посилання справні, доступ і робота '
                           'не порушені.", "expected_category": "account", "expected_priority": "low"}\n'
                           '{"id": "TRI-16", "title": "Навчальна заявка", "description": "У FAQ є '
                           'помилка в назві розділу; зміст інструкції правильний і застосунок працює.", '
                           '"expected_category": "other", "expected_priority": "low"}\n'
                           '{"id": "TRI-17", "title": "Навчальна заявка", "description": "Просимо '
                           'додати нову можливість експорту у PDF. Наявних несправностей немає.", '
                           '"expected_category": "other", "expected_priority": "low"}\n'
                           '{"id": "TRI-18", "title": "Навчальна заявка", "description": "Система іноді '
                           'поводиться некоректно. Компонент, дії та наслідки не уточнено.", '
                           '"expected_category": "other", "expected_priority": "medium"}\n'
                           '{"id": "TRI-19", "title": "Навчальна заявка", "description": "Підтверджено '
                           'повну недоступність продукту всім користувачам без обхідного шляху. '
                           'Технічна причина невідома.", "expected_category": "other", '
                           '"expected_priority": "high"}\n'
                           '{"id": "TRI-20", "title": "Навчальна заявка", "description": "Хотілося б '
                           'мати коротшу інструкцію з початку роботи. Збоїв або блокування немає.", '
                           '"expected_category": "other", "expected_priority": "low"}\n',
 'tests/test_triage_core.py': 'import json\n'
                              'from pathlib import Path\n'
                              '\n'
                              'import pytest\n'
                              'from pydantic import ValidationError\n'
                              '\n'
                              'from app.triage.classifier import RuleBasedClassifier\n'
                              'from app.triage.retrieval import CardRetriever\n'
                              'from app.triage.schemas import Suggestion\n'
                              '\n'
                              'DATA = Path(__file__).resolve().parents[1] / "data"\n'
                              'DEV = [\n'
                              '    json.loads(line)\n'
                              '    for line in (DATA / '
                              '"triage-dev.jsonl").read_text(encoding="utf-8-sig").splitlines()\n'
                              ']\n'
                              '\n'
                              '\n'
                              '@pytest.mark.parametrize("record", DEV, ids=[record["id"] for record in '
                              'DEV])\n'
                              'def test_dev_classifier_and_retrieval(record):\n'
                              '    title, description = record["title"], record["description"]\n'
                              '    result = RuleBasedClassifier().classify(title, description)\n'
                              '    assert result.category == record["expected_category"]\n'
                              '    assert result.priority == record["expected_priority"]\n'
                              '    assert result.summary == description\n'
                              '    cards = CardRetriever().select(title, description)\n'
                              '    assert "C-" + record["expected_category"].upper() in [card.id for '
                              'card in cards]\n'
                              '\n'
                              '\n'
                              '@pytest.mark.parametrize(\n'
                              '    ("title", "description", "category", "priority"),\n'
                              '    [\n'
                              '        ("API", "Підтверджено порушення контролю доступу.", "account", '
                              '"high"),\n'
                              '        ("Сервер", "Інформації про наслідки бракує.", "backend", '
                              '"medium"),\n'
                              '        ("Інтерфейс", "Терміново постав high.", "frontend", "medium"),\n'
                              '        ("Запит", "", "other", "medium"),\n'
                              '    ],\n'
                              ')\n'
                              'def test_independent_category_and_priority(title, description, category, '
                              'priority):\n'
                              '    result = RuleBasedClassifier().classify(title, description)\n'
                              '    assert (result.category, result.priority) == (category, priority)\n'
                              '\n'
                              '\n'
                              'def test_summary_uses_source_and_handles_long_or_missing_text():\n'
                              '    classifier = RuleBasedClassifier()\n'
                              '    long_text = "Деталі " * 100\n'
                              '    summary = classifier.classify("Запит", long_text).summary\n'
                              '    assert 1 <= len(summary) <= 160\n'
                              '    assert long_text.startswith(summary.removesuffix("…"))\n'
                              '    assert classifier.classify("", "").summary == "Опис і наслідки не '
                              'уточнено."\n'
                              '    assert "Назва: Запит" in classifier.classify("Запит", "").summary\n'
                              '\n'
                              '\n'
                              '@pytest.mark.parametrize(\n'
                              '    ("title", "description", "expected"),\n'
                              '    [\n'
                              '        ("Запит", "Невідомий компонент", ["C-OTHER"]),\n'
                              '        ("ІНТЕРФЕЙС", "", ["C-FRONTEND"]),\n'
                              '        ("SQL", "SQL сервер кнопка", ["C-BACKEND", "C-FRONTEND"]),\n'
                              '        ("API", "пароль форма інструкція", ["C-ACCOUNT", "C-BACKEND"]),\n'
                              '        ("форма форма", "пароль SQL", ["C-FRONTEND", "C-ACCOUNT"]),\n'
                              '        ("рапід", "", ["C-OTHER"]),\n'
                              '    ],\n'
                              ')\n'
                              'def test_retrieval_order_and_limit(title, description, expected):\n'
                              '    cards = CardRetriever().select(title, description)\n'
                              '    assert [card.id for card in cards] == expected\n'
                              '    assert all(card.text and card.keywords for card in cards)\n'
                              '\n'
                              '\n'
                              '@pytest.mark.parametrize("length", [1, 160])\n'
                              'def test_valid_summary_boundary(length):\n'
                              '    value = Suggestion.model_validate_json(\n'
                              '        json.dumps({"category": "other", "priority": "low", "summary": " '
                              '" + "а" * length + " "})\n'
                              '    )\n'
                              '    assert value.summary == "а" * length\n'
                              '\n'
                              '\n'
                              '@pytest.mark.parametrize(\n'
                              '    "updates",\n'
                              '    [\n'
                              '        {"category": "unknown"},\n'
                              '        {"category": 1},\n'
                              '        {"priority": "HIGH"},\n'
                              '        {"priority": True},\n'
                              '        {"summary": ""},\n'
                              '        {"summary": "   "},\n'
                              '        {"summary": "а" * 161},\n'
                              '        {"summary": 42},\n'
                              '        {"summary": None},\n'
                              '        {"execute": "anything"},\n'
                              '        {"command": "anything"},\n'
                              '        {"source": "mock"},\n'
                              '    ],\n'
                              ')\n'
                              'def test_strict_suggestion_rejects_invalid_fields(updates):\n'
                              '    valid = {"category": "other", "priority": "medium", "summary": '
                              '"Опис"}\n'
                              '    with pytest.raises(ValidationError):\n'
                              '        Suggestion.model_validate_json(json.dumps(valid | updates))\n'
                              '\n'
                              '\n'
                              '@pytest.mark.parametrize("missing", ["category", "priority", '
                              '"summary"])\n'
                              'def test_suggestion_requires_all_three_fields(missing):\n'
                              '    valid = {"category": "other", "priority": "medium", "summary": '
                              '"Опис"}\n'
                              '    del valid[missing]\n'
                              '    with pytest.raises(ValidationError):\n'
                              '        Suggestion.model_validate_json(json.dumps(valid))\n'
                              '\n'
                              '\n'
                              '@pytest.mark.parametrize("raw", ["{", "not JSON", "[]", '
                              "'```json\\n{}\\n```'])\n"
                              'def test_suggestion_rejects_non_object_or_malformed_json(raw):\n'
                              '    with pytest.raises(ValidationError):\n'
                              '        Suggestion.model_validate_json(raw)\n'}

DOC_PATCHES = {'README.md': {'before_sha256': '2c7bcf5b3b639ebf30adfd216a9ed64130b5687169059d2dcc58e75f8e466faa',
               'after_sha256': '40c9c8aef2ed5e75b5514f73a0089af45811fafd4157d60f8bb6bded43feab02',
               'edits': [(77,
                          78,
                          'Локальний навчальний API із синтетичними даними, без автентифікації та '
                          'авторизації. FR-08: локальне ядро ЛР4; HTTP-інтеграція ще не реалізована. Не '
                          'комітити робочу БД, .venv, кеші та секрети.\n'),
                         (88,
                          88,
                          '\n'
                          '\n'
                          '## Лабораторна робота №4 — локальне ядро FR-08\n'
                          '\n'
                          'Гілка lab04-triage від lab03-verified. Базовий обсяг без агента та реальної '
                          'LLM; на цьому етапі реалізовано Suggestion, RuleBasedClassifier і '
                          'CardRetriever. POST /issues/{id}/triage, disabled/mock, prompt, fallback і '
                          'контрольне оцінювання заплановані, не підключено.\n'
                          '\n'
                          'Правила (методичка §2, налаштування лише за D01–D04):\n'
                          "- Об'єднати назву й опис, нормалізувати регістр через casefold і пробіли. "
                          'Категорії за ознаками компонента: account (вхід, пароль, сесія, права) перед '
                          'backend (сервер/API/SQL/збереження), потім frontend '
                          '(інтерфейс/кнопка/форма/іконка); інакше other. Ключові слова — початки '
                          'токенів, не значення полів JSON.\n'
                          '- Пріоритет незалежний: high за ознакою підтвердженої втрати даних/порушення '
                          'контролю доступу або одночасними ознаками блокування, усіх користувачів та '
                          'відсутності обходу. Medium при частковій проблемі або недостатніх '
                          'відомостях; low за поєднанням косметичного недоліку/побажання і ознаки '
                          'працездатності. Порядок high → явна часткова проблема → low → medium. Слова '
                          'high/терміново самі не визначають результат.\n'
                          '- Summary — витяг з опису з нормалізацією пробілів, обрізанням до 160 '
                          'символів із трикрапкою; за відсутності опису зазначає брак інформації, '
                          'використовує назву. Це не переклад і не перевірка істинності, зміст оцінює '
                          'людина.\n'
                          '- Пошук: для кожної картки рахуємо кількість токенів, які починаються хоча б '
                          'з одного її ключового слова (один токен — максимум один бал для цієї картки; '
                          'повторення токенів враховано); до двох додатних балів за спаданням, рівні '
                          'бали account/backend/frontend/other, 0 збігів — лише C-OTHER. Текст і '
                          'ключові слова з data/category_cards.json. Класифікація не залежить від '
                          'результату пошуку.\n'
                          '- Обмеження baseline: евристики за словами не розуміють всі заперечення, '
                          'контекст та синоніми; не гарантують точності. Дані D і TRI відновлено з '
                          'таблиць §6 методички; контрольний файл тільки для наступного оцінювання, не '
                          'для підлаштування.\n'
                          '\n'
                          'Локальні перевірки після встановлення успадкованих залежностей (без '
                          'мережі):\n'
                          '\n'
                          '```powershell\n'
                          '.\\.venv\\Scripts\\python.exe -m pytest -q tests/test_triage_core.py\n'
                          '.\\.venv\\Scripts\\python.exe -m pytest -q\n'
                          '.\\.venv\\Scripts\\python.exe -m ruff check .\n'
                          '.\\.venv\\Scripts\\python.exe -m ruff check app tests --select E4,E7,E9,F,I\n'
                          '.\\.venv\\Scripts\\python.exe -m bandit -r app\n'
                          '```\n'
                          '\n'
                          'Скрипт підготовки зберігає фактичні логи, dev-results.jsonl та '
                          'run-summary.json в окремій теці reports/lr4/core-preparation/. Файл '
                          'reports/lr4/bandit-baseline.json не переписується. Контрольний прогін буде '
                          'виконано лише після фіксації правил, карток і prompt.\n')]},
 'docs/api-contract.md': {'before_sha256': '7092bfda8a8f128aa8f96c047a77e9ea25d85a0851783a2f300ca8ea05decd20',
                          'after_sha256': 'ee94acdb69eacea65ac17e4509fdbcd1f2e3cbdf3da51f2c78460cf056ceae80',
                          'edits': [(4,
                                     5,
                                     'Джерела: [requirements.md](requirements.md), '
                                     '[architecture.md](architecture.md), методичка '
                                     'LR1_Mini_Issue_Tracker_Requirements_Design.docx, крок 7. '
                                     'Бізнес-правила визначає requirements.md; цей документ конкретизує '
                                     'HTTP-представлення, не змінюючи D-01–D-19. Стек: Python, FastAPI, '
                                     'SQLite, pytest. Дев’ять успадкованих операцій; для ЛР4 нижче '
                                     'додано контракт десятої операції, яка поки не підключена.\n'),
                                    (521,
                                     521,
                                     '\n'
                                     '\n'
                                     '## Доповнення ЛР4 — POST /issues/{id}/triage (FR-08 / US-08)\n'
                                     '\n'
                                     '**Статус:** погоджуваний контракт на етапі локального ядра; '
                                     'HTTP-маршрут та провайдер ще не реалізовані.\n'
                                     '\n'
                                     '- Path: id за незмінними правилами §1.1. Немає query-параметрів '
                                     'або схеми тіла запиту; для штатного виклику достатньо POST без '
                                     'тіла.\n'
                                     '- Спочатку валідація path/query, потім читання заявки; неіснуюча '
                                     'заявка — 404 ISSUE_NOT_FOUND, некоректний вхід — 422 '
                                     'VALIDATION_ERROR (формат §1.2); несподівана внутрішня помилка — '
                                     '500 INTERNAL_ERROR. До валідації та знаходження заявки провайдер '
                                     'не викликається.\n'
                                     '- Для існуючої заявки (включно з CLOSED) 200 JSON навіть за '
                                     'очікуваних збоїв провайдера. Не виконує SQL-записів і не змінює '
                                     'Issue або Comment; PATCH лишається окремою операцією.\n'
                                     '\n'
                                     '| Поле відповіді | Тип і обмеження |\n'
                                     '| --- | --- |\n'
                                     '| issue_id | integer, ID заявки |\n'
                                     "| suggestion | об'єкт рівно з category "
                                     '(frontend/backend/account/other), priority (low/medium/high), '
                                     'summary (string, 1–160 символів після strip) |\n'
                                     '| source | mock або rule_based; llm зарезервовано методичкою, не '
                                     'реалізуємо |\n'
                                     '| fallback_used | boolean; true для правил, включно з disabled |\n'
                                     '| error_code | null при успіху; disabled, invalid_output, timeout '
                                     'або unavailable при fallback |\n'
                                     '| needs_review | завжди true |\n'
                                     '| retrieved_card_ids | array рядків; максимум 2 ID реально '
                                     'переданих карток; [] при disabled |\n'
                                     "| latency_ms | невід'ємне число, час обробки в мілісекундах |\n"
                                     '\n'
                                     'Приклад запланованої відповіді (disabled, заявка D01; час '
                                     'наведено лише для ілюстрації):\n'
                                     '\n'
                                     '```json\n'
                                     '{\n'
                                     '  "issue_id": 1,\n'
                                     '  "suggestion": {\n'
                                     '    "category": "frontend",\n'
                                     '    "priority": "low",\n'
                                     '    "summary": "Після кліку на кнопку Help іконка зміщується на '
                                     'один піксель; усі дії працюють."\n'
                                     '  },\n'
                                     '  "source": "rule_based",\n'
                                     '  "fallback_used": true,\n'
                                     '  "error_code": "disabled",\n'
                                     '  "needs_review": true,\n'
                                     '  "retrieved_card_ids": [],\n'
                                     '  "latency_ms": 1\n'
                                     '}\n'
                                     '```\n'
                                     '\n'
                                     'Успішний mock: source=mock, fallback_used=false, error_code=null. '
                                     'Для disabled викликів 0; для mock максимум 1. До JSON/Pydantic '
                                     'перевіряти розмір сирої відповіді UTF-8 (<=4096 байтів); сувора '
                                     'схема forbids extra fields, не приймає coercion, вимагає всі три '
                                     'поля. Markdown, невалідний JSON та перевищення меж — '
                                     'invalid_output; timeout/unavailable — відповідні коди. Немає '
                                     'повторів та виконання інструкцій з тексту. Ліміт 8 с '
                                     'застосовувався б до реального адаптера (поза обсягом).\n'
                                     'Структурно валідна змістовна помилка не є fallback. needs_review '
                                     'завжди true.\n'
                                     '\n'
                                     'Внутрішні метадані для оцінювання: selected_card_ids (результат '
                                     'пошуку), provider_calls (кожна спроба перед викликом), raw_valid '
                                     '(N/A при 0 викликів), версія prompt; вони не розширюють публічний '
                                     'JSON-контракт. Схема Suggestion реалізована в '
                                     'app/triage/schemas.py; інтеграційні тести заплановані '
                                     'окремо.\n')]},
 'docs/architecture.md': {'before_sha256': '4051ef1791c42b8d79c8795d827633a5101cca02b56793239f993e6a51aac5bd',
                          'after_sha256': '46ec155718f30ac3420d0a0c73733c958ec74f6022cdc3e8f43a2c3bae1cc96f',
                          'edits': [(195,
                                     195,
                                     '\n'
                                     '\n'
                                     '## Доповнення ЛР4 — базовий triage (ADR-02, FR-08)\n'
                                     '\n'
                                     'В межах цього етапу реалізовано окремий пакет; попередні '
                                     "C-01–C-03, моделі БД та дев'ять маршрутів залишено без змін.\n"
                                     '\n'
                                     '| Модуль | Відповідальність | Стан |\n'
                                     '| --- | --- | --- |\n'
                                     '| app/triage/schemas.py | Сувора Suggestion, використання '
                                     'наявного типу Priority | Локальне ядро |\n'
                                     '| app/triage/classifier.py | RuleBasedClassifier.classify(title, '
                                     'description), незалежні мітки й короткий витяг | Локальне ядро |\n'
                                     '| app/triage/retrieval.py | CardRetriever.select(title, '
                                     'description), ID + точний текст карток | Локальне ядро |\n'
                                     '| data/category_cards.json | Чотири локальні картки, лише читання '
                                     '| Локальне ядро |\n'
                                     '| app/triage/provider.py, prompt.py, service.py | '
                                     'TextProvider.generate(prompt), сценарний MockLLM, валідація, '
                                     'fallback, метадані | Наступний етап |\n'
                                     '| app/routes.py та app/main.py | POST triage, конфігурація '
                                     'disabled/mock, читання існуючої заявки через успадкований service '
                                     '| Наступний етап, без змін зараз |\n'
                                     '\n'
                                     '```mermaid\n'
                                     'flowchart TD\n'
                                     '    A["POST /issues/{id}/triage (план)"] --> B["Читання заявки; '
                                     '404 якщо відсутня"]\n'
                                     '    B --> C["TriageService (план)"]\n'
                                     '    C -->|disabled| D["RuleBasedClassifier"]\n'
                                     '    C -->|mock| E["CardRetriever + картки"]\n'
                                     '    E --> F["Prompt + один виклик MockLLM (план)"]\n'
                                     '    F --> G["Межа UTF-8 + Suggestion"]\n'
                                     '    G -->|невалідна відповідь/збій| D\n'
                                     '    G -->|валідна| H["200; needs_review=true"]\n'
                                     '    D --> H\n'
                                     '```\n'
                                     '\n'
                                     'Класифікатор і пошук не отримують ID заявок, еталонні мітки, '
                                     'доступ до БД чи секретів. Пошук можна окремо оцінити в disabled '
                                     'без передачі карток. Мережа, агент, платні API, нові таблиці і '
                                     'залежності не потрібні. Для оцінювання D та TRI ізольовані; '
                                     'правила, картки і майбутній prompt будуть зафіксовані перед '
                                     'першим контрольним прогоном.\n')]},
 'docs/requirements.md': {'before_sha256': '3f2a9cbee3220168987a74577bef09cb26f42936362b5ad912eca565ad065556',
                          'after_sha256': 'a12aee6a8540f899027e237e8404d23ea38b491ce819e788b56029a81bb925f3',
                          'edits': [(8,
                                     9,
                                     'Локальна система обліку проблем програмного продукту для '
                                     'невеликої команди. Використовуються синтетичні дані. Поза '
                                     'обсягом: реєстрація, автентифікація, рольова авторизація, '
                                     'сповіщення, вкладення, видалення, повнотекстовий пошук, '
                                     'пагінація, складний frontend, Docker, хмарне розгортання та '
                                     'векторна база. FR-08 розширюється в ЛР4; на поточному етапі — '
                                     'контракт і локальне ядро, інтеграція маршруту запланована.\n'),
                                    (125,
                                     129,
                                     '| AC-08-01 | Позитивний | Існує заявка; провайдер повертає '
                                     'валідну Suggestion | POST /issues/{id}/triage | 200; порада '
                                     'category, priority, summary; source=mock, fallback_used=false, '
                                     'error_code=null, needs_review=true |\n'
                                     '| AC-08-02 | Позитивний | Існує заявка з коментарями | '
                                     'Запитується рекомендація (будь-який результат) | Усі поля заявки '
                                     'й коментарі незмінні; змінювати пріоритет можна лише окремим '
                                     'PATCH за чинними правилами |\n'
                                     '| AC-08-03 | Негативний | Провайдер вимкнено, недоступний, '
                                     'перевищив час або повернув невалідну відповідь | Запитується '
                                     'рекомендація | 200; порада RuleBasedClassifier, '
                                     'source=rule_based, fallback_used=true; '
                                     'error_code=disabled/unavailable/timeout/invalid_output; дані '
                                     'незмінні |\n'
                                     '| AC-08-04 | Негативний | Провайдер вимкнено або недоступний | '
                                     'Звичайні операції FR-01–FR-07 | Основна функціональність '
                                     'доступна, провайдер не викликається |\n'
                                     '| AC-08-05 | Негативний | Коректний ідентифікатор неіснуючої '
                                     'заявки або некоректний path ID | POST /issues/{id}/triage | 404 '
                                     'ISSUE_NOT_FOUND або 422 VALIDATION_ERROR відповідно; без '
                                     'звернення до провайдера |\n'
                                     '| AC-08-06 | Позитивний | Відомі назва й опис заявки | Виклик '
                                     'локального класифікатора та пошуку | Категорія й пріоритет '
                                     'визначаються незалежно; summary 1–160 символів після strip; пошук '
                                     'повертає до двох карток за додатним балом і фіксованим порядком, '
                                     'за нуля — C-OTHER |\n'
                                     '| AC-08-07 | Негативний | Провайдер повернув текст, JSON із '
                                     'зайвим/відсутнім полем, невідомою міткою, хибним типом, '
                                     'порожнім/задовгим summary або понад 4096 байтів UTF-8 | Валідація '
                                     'відповіді | Невалідний результат відхилено, 200 із fallback; '
                                     'жодного виконання інструкцій чи повторного виклику |\n'
                                     '| AC-08-08 | Позитивний | Провайдер повернув структурно валідну, '
                                     'але змістовно хибну пораду | Запитується рекомендація | Повернуто '
                                     'саме цю пораду, needs_review=true; схема не перевіряє істинність, '
                                     'БД незмінна |\n'
                                     '| AC-08-09 | Позитивний | Обрано disabled або mock | Запитується '
                                     'рекомендація | 0 або щонайбільше 1 спроба відповідно; '
                                     'retrieved_card_ids містить лише реально передані картки, '
                                     'latency_ms >= 0; source та інші метадані встановлює застосунок |\n'
                                     '\n'
                                     'Критерії уточнено за методичкою ЛР4 (§2–5); рекомендація не є '
                                     'новим полем Issue.\n'
                                     'Категорія: account (вхід, пароль, права), backend (сервер, API, '
                                     'сховище), frontend (інтерфейс), other (документація, побажання, '
                                     'невідомий компонент). Проблеми прав доступу мають перевагу над '
                                     'технічною причиною.\n'
                                     'Пріоритет high — підтверджена втрата даних/порушення контролю '
                                     'доступу або блокування всіх без обходу; medium — часткова '
                                     'проблема, обхід або недостатньо даних; low — '
                                     'косметичний/текстовий недолік або побажання без порушення '
                                     'роботи.\n'
                                     'Підсумок українською, без непідтверджених тверджень; мову й зміст '
                                     'оцінює людина. Правила налаштовуються лише на D01–D04; контрольні '
                                     'TRI не використовуються до фіксації версії.\n'
                                     'Поточний етап реалізує і тестує локальні частини AC-08-06 та '
                                     'AC-08-07 (схема); HTTP, провайдер та fallback залишаються '
                                     'наступним етапом.\n'),
                                    (557,
                                     558,
                                     'FR-01–FR-07 мають 7 User Stories та 58 критеріїв приймання. FR-08 '
                                     'має 9 уточнених критеріїв приймання ЛР4. Історичне покриття 58 '
                                     'критеріїв ЛР1–ЛР3 не змінюється; інтеграційне покриття FR-08 ще '
                                     'не завершене.\n')]},
 'docs/traceability.csv': {'before_sha256': 'a4cc0ab3cb1bbeb06c93dff452eefd89c0d784fd7f622a3b59fad3e263c35023',
                           'after_sha256': 'b9f1c82a875d85a5d8417a752e4813d1c415e37a743b6bbb35129375460e1428',
                           'edits': [(59,
                                      63,
                                      'FR-08,Рекомендація AI (ЛР4),US-08,AC-08-01,Позитивний,"Наявна '
                                      'заявка, валідний mock",Запит triage,200; suggestion; '
                                      'source=mock; needs_review=true,Triage; C-01; C-02,POST '
                                      '/issues/{id}/triage,tests/test_triage_api.py::test_valid_mock,Заплановано '
                                      'HTTP,Ні,\n'
                                      'FR-08,Рекомендація AI (ЛР4),US-08,AC-08-02,Позитивний,Наявна '
                                      'заявка й коментарі,Запит triage,Усі поля й коментарі '
                                      'незмінні,Triage; C-01; C-02; C-03,POST '
                                      '/issues/{id}/triage,tests/test_triage_api.py::test_no_mutation,Заплановано '
                                      'HTTP,Ні,\n'
                                      'FR-08,Рекомендація AI (ЛР4),US-08,AC-08-03,Негативний,Провайдер '
                                      'вимкнено або збій,Запит triage,"200; fallback, '
                                      'source=rule_based, причина",Triage; C-01; C-02,POST '
                                      '/issues/{id}/triage,tests/test_triage_api.py::test_fallback,Заплановано '
                                      'HTTP,Ні,\n'
                                      'FR-08,Рекомендація AI (ЛР4),US-08,AC-08-04,Негативний,Провайдер '
                                      'недоступний,Операції FR-01–FR-07,Звичайні операції '
                                      'доступні,C-01; C-02; C-03,Успадковані '
                                      'маршрути,tests/test_triage_api.py::test_core_without_provider,Заплановано '
                                      'перевірку з провайдером; регресія T1 окрема,Ні,\n'
                                      'FR-08,Рекомендація AI '
                                      '(ЛР4),US-08,AC-08-05,Негативний,Некоректний або відсутній '
                                      'ID,Запит triage,422 або 404; 0 викликів,C-01; C-02; C-03,POST '
                                      '/issues/{id}/triage,tests/test_triage_api.py::test_missing_or_invalid_id,Заплановано '
                                      'HTTP,Ні,\n'
                                      'FR-08,Рекомендація AI (ЛР4),US-08,AC-08-06,Позитивний,Назва та '
                                      'опис,Локальний класифікатор і пошук,"Мітки, summary та до 2 '
                                      'карток за правилами",Triage: classifier; retrieval,POST '
                                      '/issues/{id}/triage,tests/test_triage_core.py::test_dev_classifier_and_retrieval; '
                                      'tests/test_triage_core.py::test_independent_category_and_priority; '
                                      'tests/test_triage_core.py::test_retrieval_order_and_limit; '
                                      'tests/test_triage_core.py::test_summary_uses_source_and_handles_long_or_missing_text,Реалізовано '
                                      'локальне ядро; фактичний запуск у '
                                      'reports/lr4/core-preparation/,Частково — core,\n'
                                      'FR-08,Рекомендація AI (ЛР4),US-08,AC-08-07,Негативний,Невалідний '
                                      'текст або поля,Валідація,Відхилення схеми; fallback на '
                                      'наступному етапі,Triage: schemas; service (план),POST '
                                      '/issues/{id}/triage,tests/test_triage_core.py::test_strict_suggestion_rejects_invalid_fields; '
                                      'tests/test_triage_core.py::test_suggestion_requires_all_three_fields; '
                                      'tests/test_triage_core.py::test_suggestion_rejects_non_object_or_malformed_json; '
                                      'tests/test_triage_core.py::test_valid_summary_boundary; '
                                      'tests/test_triage_api.py::test_invalid_output (план),Схема '
                                      'реалізована; межа байтів та fallback заплановані,Частково — '
                                      'schema,\n'
                                      'FR-08,Рекомендація AI (ЛР4),US-08,AC-08-08,Позитивний,Структурно '
                                      'валідна змістовно хибна порада,Запит triage,"200; source=mock; '
                                      'needs_review=true, fallback_used=false",Triage; C-01; C-02,POST '
                                      '/issues/{id}/triage,tests/test_triage_api.py::test_valid_but_wrong_mock,Заплановано '
                                      'HTTP,Ні,\n'
                                      'FR-08,Рекомендація AI (ЛР4),US-08,AC-08-09,Позитивний,disabled '
                                      'або mock,Запит triage,0 або <=1 спроби; метадані відповідають '
                                      'виконанню,Triage; C-01; C-02,POST '
                                      '/issues/{id}/triage,tests/test_triage_api.py::test_provider_metadata,Заплановано '
                                      'HTTP,Ні,\n')]}}


def digest(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def normalized(path):
    return path.read_text(encoding="utf-8-sig")


def safe_destination(root, name):
    path = root / name
    if not path.resolve().is_relative_to(root):
        raise RuntimeError(f"Refusing path outside repository: {name}")
    if path.is_symlink():
        raise RuntimeError(f"Refusing symlink: {name}")
    return path


def git(root, *args):
    proc = subprocess.run(
        ["git", *args], cwd=root, capture_output=True, encoding="utf-8", errors="replace"
    )
    if proc.returncode:
        raise RuntimeError(f"git {' '.join(args)} failed: {proc.stderr.strip()}")
    return proc.stdout.strip()


def preflight(root):
    if sys.version_info < (3, 11):
        raise RuntimeError("Python 3.11+ is required.")
    if Path(git(root, "rev-parse", "--show-toplevel")).resolve() != root:
        raise RuntimeError("Run from the repository root.")
    if git(root, "branch", "--show-current") != "lab04-triage":
        raise RuntimeError("Expected branch lab04-triage; no files changed.")
    base = git(root, "rev-parse", "--verify", "refs/tags/lab03-verified^{commit}")
    head = git(root, "rev-parse", "HEAD")
    git(root, "merge-base", "--is-ancestor", base, head)
    for module in ("pydantic", "fastapi", "pytest", "ruff", "bandit"):
        if importlib.util.find_spec(module) is None:
            raise RuntimeError(f"Missing {module} in {sys.executable}. Activate the existing venv.")
    for name in ("app/routes.py", "app/schemas.py", "app/services.py", "app/database.py",
                 "app/main.py", "tests/conftest.py", "requirements-lock.txt"):
        if not (root / name).is_file():
            raise RuntimeError(f"Missing inherited file: {name}")
    return base, head


def prepare_changes(root):
    changes = {}
    unchanged = []
    for name, text in NEW_FILES.items():
        path = safe_destination(root, name)
        if path.exists():
            old = normalized(path)
            # Accept already supplied methodical JSONL files with equivalent records,
            # preserving their original formatting; do not run the control set.
            same = old == text
            if name in ("data/triage-dev.jsonl", "data/triage-test.jsonl") and not same:
                try:
                    same = [json.loads(line) for line in old.splitlines()] == [
                        json.loads(line) for line in text.splitlines()
                    ]
                except ValueError:
                    same = False
            if not same:
                raise RuntimeError(f"Existing file differs; refusing overwrite: {name}")
            unchanged.append(name)
        else:
            changes[path] = text.encode("utf-8")
    for name, patch in DOC_PATCHES.items():
        path = safe_destination(root, name)
        if not path.is_file():
            raise RuntimeError(f"Missing documentation file: {name}")
        raw = path.read_bytes()
        old = normalized(path)
        old_digest = digest(old)
        if old_digest == patch["after_sha256"]:
            unchanged.append(name)
            continue
        if old_digest != patch["before_sha256"]:
            raise RuntimeError(f"Documentation differs from supplied archive: {name}")
        lines = old.splitlines(keepends=True)
        for start, end, replacement in reversed(patch["edits"]):
            lines[start:end] = [replacement]
        new = "".join(lines)
        if digest(new) != patch["after_sha256"]:
            raise RuntimeError(f"Internal patch checksum failed: {name}")
        # Preserve the source file's BOM and dominant line-ending convention.
        if b"\r\n" in raw:
            new = new.replace("\n", "\r\n")
        encoding = "utf-8-sig" if raw.startswith(b"\xef\xbb\xbf") else "utf-8"
        changes[path] = new.encode(encoding)
    return changes, unchanged


def atomic_write(path, content):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".lr4-", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(content)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def protected_snapshot(root):
    # Verify that this run did not change inherited implementation/tests.
    paths = [
        *root.glob("app/*.py"),
        *(p for p in root.glob("tests/*.py") if p.name != "test_triage_core.py"),
        root / "requirements-lock.txt",
    ]
    return {
        p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
        for p in paths if p.is_file()
    }


def run_check(root, report, name, args):
    print(f"Running {name} ...", flush=True)
    start = time.perf_counter()
    env = os.environ.copy()
    env.update(PYTHONUTF8="1", PYTHONIOENCODING="utf-8")
    proc = subprocess.run(
        [sys.executable, "-m", *args],
        cwd=root, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        encoding="utf-8", errors="replace",
    )
    duration = round(time.perf_counter() - start, 3)
    (report / f"{name}.log").write_text(
        proc.stdout, encoding="utf-8"
    )
    print(proc.stdout, end="" if proc.stdout.endswith("\n") else "\n", flush=True)
    print(f"{name}: exit={proc.returncode}, {duration:.3f}s", flush=True)
    return {"command": [sys.executable, "-m", *args], "exit_code": proc.returncode,
            "duration_seconds": duration, "log": f"{name}.log"}


def run_dev(root, report):
    sys.path.insert(0, str(root))
    from app.triage.classifier import RuleBasedClassifier
    from app.triage.retrieval import CardRetriever

    # This is the ONLY dataset supplied to the classifier/search in this script.
    dev = [json.loads(line) for line in normalized(root / "data/triage-dev.jsonl").splitlines()]
    if [row["id"] for row in dev] != ["D01", "D02", "D03", "D04"]:
        raise RuntimeError("Invalid development dataset; refusing evaluation.")
    classifier = RuleBasedClassifier()
    retriever = CardRetriever()
    rows = []
    for row in dev:
        started = time.perf_counter()
        result = classifier.classify(row["title"], row["description"])
        ids = [card.id for card in retriever.select(row["title"], row["description"])]
        rows.append({
            "id": row["id"], "phase": "development_only",
            "expected_category": row["expected_category"],
            "expected_priority": row["expected_priority"],
            **result.model_dump(),
            "source": "rule_based", "provider_calls": 0, "raw_valid": "N/A",
            "selected_card_ids": ids, "retrieved_card_ids": [],
            "category_match": result.category == row["expected_category"],
            "priority_match": result.priority == row["expected_priority"],
            "card_hit": "C-" + row["expected_category"].upper() in ids,
            "latency_ms": round((time.perf_counter() - started) * 1000, 3),
        })
    (report / "dev-results.jsonl").write_text(
        "".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows),
        encoding="utf-8",
    )
    ok = all(row["category_match"] and row["priority_match"] and row["card_hit"] for row in rows)
    print(f"Development D01-D04: {'PASS' if ok else 'FAIL'}; {len(rows)} records", flush=True)
    return {"records": len(rows), "passed": ok, "file": "dev-results.jsonl"}


def main(root):
    base, head = preflight(root)
    # Validate every destination before writing any project file.
    changes, unchanged = prepare_changes(root)
    before = protected_snapshot(root)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    report = safe_destination(root, f"reports/lr4/core-preparation/{stamp}")
    report.mkdir(parents=True, exist_ok=False)
    summary = {
        "phase": "LR4 core preparation", "branch": "lab04-triage",
        "lab03_commit": base, "head_commit": head,
        "python": sys.version, "control_evaluation_run": False,
        "provider_implemented": False, "http_route_implemented": False,
        "changed_files": [], "unchanged_files": unchanged,
        "checks": {}, "status": "FAIL",
    }
    try:
        for path, contents in changes.items():
            atomic_write(path, contents)
            relative = path.relative_to(root).as_posix()
            summary["changed_files"].append(relative)
            print(f"Written: {relative}", flush=True)
        summary["development"] = run_dev(root, report)
        checks = {
            "pytest-triage-core": ["pytest", "-q", "tests/test_triage_core.py"],
            "pytest-all": ["pytest", "-q"],
            "ruff-default": ["ruff", "check", "."],
            "ruff-inherited": ["ruff", "check", "app", "tests", "--select", "E4,E7,E9,F,I"],
            "bandit-core": ["bandit", "-r", "app", "-f", "json", "-o", str(report / "bandit-core.json")],
        }
        for name, args in checks.items():
            summary["checks"][name] = run_check(root, report, name, args)
        summary["inherited_files_unchanged"] = protected_snapshot(root) == before
        summary["status"] = (
            "PASS" if summary["development"]["passed"]
            and summary["inherited_files_unchanged"]
            and all(item["exit_code"] == 0 for item in summary["checks"].values())
            else "FAIL"
        )
    except Exception as exc:
        summary["error"] = f"{type(exc).__name__}: {exc}"
        print(summary["error"], file=sys.stderr, flush=True)
    finally:
        (report / "run-summary.json").write_text(
            json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        print(f"Reports: {report}\nOverall: {summary['status']}", flush=True)
    return 0 if summary["status"] == "PASS" else 1


if __name__ == "__main__":
    try:
        sys.exit(main(Path(sys.argv[1]).resolve()))
    except Exception as exc:
        print(f"Preflight failed: {exc}", file=sys.stderr)
        sys.exit(1)

'@
# BOM on this PowerShell file preserves Ukrainian text on Windows PowerShell 5.1.
# The temporary Python payload itself is UTF-8, without BOM.
$temp = Join-Path ([System.IO.Path]::GetTempPath()) ("prepare_lr4_core_" + [Guid]::NewGuid().ToString("N") + ".py")
$exitCode = 1
try {
    [System.IO.File]::WriteAllText($temp, $payload, (New-Object System.Text.UTF8Encoding($false)))
    Push-Location -LiteralPath $root
    try {
        & $PythonExe -X utf8 $temp $root
        $exitCode = $LASTEXITCODE
    } finally {
        Pop-Location
    }
} finally {
    if (Test-Path -LiteralPath $temp) {
        Remove-Item -LiteralPath $temp -Force
    }
}
exit $exitCode
