# Mini Issue Tracker

Навчальний локальний REST API. Танцур Ярослав Сергійович, ПЗПІ-23-8, індивідуальна робота.

ЛР1 — специфікація; ЛР2 — реалізація FR-01–FR-07, зрізи A–D. FR-08 відкладено до ЛР4.

ЛР3 — перевірка тестів, контрольовані мутації, виправлення та аналіз безпеки.

## Встановлення та запуск

Python 3.11.9, FastAPI, Pydantic, SQLite, pytest, Ruff, Bandit.

```powershell
git clone https://github.com/yaroslavtantsur10/mini_issue_trackerlab.git
cd mini_issue_trackerlab
git switch --detach lab02-implemented
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements-lock.txt
.\.venv\Scripts\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port 8000
```

Swagger: http://127.0.0.1:8000/docs. Маршрут `/` не передбачено контрактом.

## API

| Метод | Маршрут | Призначення |
|---|---|---|
| GET | `/health` | Стан API |
| GET | `/users` | Користувачі |
| POST | `/issues` | Створення |
| GET | `/issues` | Список і фільтри |
| GET | `/issues/{id}` | Читання |
| PATCH | `/issues/{id}` | Редагування та виконавець |
| PATCH | `/issues/{id}/status` | Статус |
| POST | `/issues/{id}/comments` | Додавання коментаря |
| GET | `/issues/{id}/comments` | Список коментарів |

У другому PowerShell:

```powershell
$Base = "http://127.0.0.1:8000"
$Issue = Invoke-RestMethod -Method Post -Uri "$Base/issues" -ContentType "application/json" -Body '{"title":"Login error","priority":"high"}'
$Id = $Issue.id
Invoke-RestMethod -Method Patch -Uri "$Base/issues/$Id" -ContentType "application/json" -Body '{"assignee_id":1}'
Invoke-RestMethod -Method Post -Uri "$Base/issues/$Id/comments" -ContentType "application/json" -Body '{"author_id":1,"text":"Investigating"}'
Invoke-RestMethod "$Base/issues?status=OPEN&priority=high"
Invoke-RestMethod -Method Patch -Uri "$Base/issues/$Id/status" -ContentType "application/json" -Body '{"status":"CLOSED"}'
```

OPEN → IN_PROGRESS або CLOSED; IN_PROGRESS → CLOSED. Повторний статус не змінює дані. Зворотні переходи та редагування CLOSED повертають 409. Коментарі до CLOSED дозволено. Фільтри поєднуються через AND, без збігів — 200 і [].

SQLite створює `data/tracker.db` автоматично; Agent A (1), Agent B (2). Дані зберігаються після перезапуску. Тести використовують тимчасові БД.

## Перевірки

```powershell
.\.venv\Scripts\python.exe -m pytest -q
.\.venv\Scripts\python.exe -m pytest --cov=app --cov-report=term-missing -q
.\.venv\Scripts\python.exe -m ruff check app tests --select E4,E7,E9,F,I
.\.venv\Scripts\python.exe -m bandit -r app
```

За підсумками ЛР2: 400 passed, coverage 97%, обов’язковий Ruff PASS, Bandit без знахідок. Попередження httpx та зауваження розширеного Ruff описано у звіті.

## Документація

- [Вимоги](docs/requirements.md), [архітектура](docs/architecture.md), [API-контракт](docs/api-contract.md).
- [Звіт ЛР2](docs/lab-02.md), [трасування](docs/traceability.csv), [AI-log](docs/ai-log.md).
- [Мікроексперимент](docs/experiment-lr2.csv), [початковий патч](docs/evidence/ai-patch-initial.patch).
- [Skill v1](.agents/skills/tracker-slice/SKILL.md), [зрізи](.agents/skills/tracker-slice/references/slices.md).

Теги: `lab01-spec`, `lab02-skill-v0`, `lab02-ai-draft`, `lab02-implemented`.

Skill використовувався вручну; тести запускав студент. Обидві задачі мікроексперименту виконано з AI, тому порівняння з режимом без AI неможливе.

## Обмеження

Локальний навчальний API із синтетичними даними, без автентифікації та авторизації. FR-08 не реалізовано. Не комітити робочу БД, .venv, кеші та секрети.


## Лабораторна робота №3

- [Звіт ЛР3](docs/lab-03.md), [реєстр висновків AI/Bandit](docs/lr3-findings.csv), [походження тестів](reports/lr3/test-origins.csv), [матриця мутацій](reports/lr3/mutation-matrix/mutation-matrix.csv).
- R0 — lab02-implemented; T1 — `7ba78e5eeea436264f4d9b219b56fd4c16ec75b7`. T0: 400/400; T1: 407/407. Рядки 97,14%, гілки 88,64%; MS 33,33% → 100% (3/3 картки).
- M1/M3 виправлено тільки в окремих експериментальних гілках. Інтеграційний код залишається R0, FR-08 не додано.
- Локальна фінальна перевірка: T1 PASS, Ruff PASS, Bandit 0 знахідок; [докази](reports/lr3/final-verification/).
- Локальний навчальний API без автентифікації; author_id — вибір запису з довідника, не доказ особи. Не використовувати дефектні гілки для розгортання.
- Для переходу до версії ЛР3 після отримання гілки: `git switch lab03-testing`. Тег lab03-verified створюється після рев'ю; команда з тегом lab02-implemented вище збережена для відтворення ЛР2.
