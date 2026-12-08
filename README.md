
# Mini Issue Tracker

## Опис проєкту

Mini Issue Tracker — система обліку заявок та проблем у програмному продукті, призначена для невеликої команди розробників.

Проєкт розробляється в межах циклу з чотирьох лабораторних робіт із використанням AI-асистента.

## Автор

- Студент: Танцур Ярослав
- Група: ПЗПІ-23-8
- Університет: ХНУРЕ
- Форма виконання: індивідуальна

## Мета проєкту

Розробити систему для створення, перегляду та редагування заявок, керування їх статусами, призначення виконавців і додавання коментарів.

## Основні функціональні можливості

- FR-01 — створення заявки.
- FR-02 — перегляд та фільтрація заявок.
- FR-03 — часткове редагування заявки.
- FR-04 — керування статусом заявки.
- FR-05 — призначення виконавця.
- FR-06 — додавання та перегляд коментарів.
- FR-07 — збереження та валідація даних.
- FR-08 — формування рекомендацій за допомогою AI (ЛР4).

## Запланований технологічний стек

- Python — мова програмування.
- FastAPI — розробка REST API.
- SQLite — збереження даних.
- pytest — автоматизоване тестування.
- Git та GitHub — контроль версій.
- ChatGPT — AI-асистент для аналізу, проєктування та перевірки результатів.

## Етапи виконання

| Лабораторна робота | Зміст | Стан |
|---|---|---|
| ЛР1 | Вимоги та проєктування з AI-асистентом | У процесі |
| ЛР2 | Реалізація системи | Заплановано |
| ЛР3 | Тестування системи | Заплановано |
| ЛР4 | Інтеграція AI-компонента | Заплановано |

## Запланована структура документації

- docs/requirements.md — специфікація вимог.
- docs/architecture.md — архітектура та архітектурні рішення.
- docs/api-contract.md — контракт REST API.
- docs/traceability.csv — матриця простежуваності вимог.
- docs/ai-log.md — журнал взаємодії з AI.
- docs/lab-01.md — звіт з лабораторної роботи №1.

## Межі проєкту

Система призначена для локального використання із синтетичними даними.

Реєстрація, автентифікація, рольова авторизація, сповіщення, вкладення, видалення заявок та хмарне розгортання не входять до обов'язкового обсягу проєкту.

AI-компонент формуватиме рекомендації, але не змінюватиме заявки автоматично.

## Поточний етап

Лабораторна робота №1 — аналіз вимог та проєктування системи.

На цьому етапі програмна реалізація не передбачається.

## Репозиторій

https://github.com/yaroslavtantsur10/mini_issue_trackerlab

## Local development

### Prerequisites

- Python 3.11.9
- Git

### Installation

```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install -r requirements-lock.txt
```

### Run the application

```powershell
python -m uvicorn app.main:app --reload --host 127.0.0.1 --port 8000
```

### Available endpoints

| Method | Endpoint | Description |
|--------|----------|-------------|
| GET | /health | Application health check |
| GET | /users | List predefined users |

Swagger UI: http://127.0.0.1:8000/docs

### Database

The SQLite database is initialized automatically on application startup.

Database file: `data/tracker.db`

Tables:

- `users`
- `issues`
- `comments`

Predefined users:

- Agent A (id: 1)
- Agent B (id: 2)

Database initialization is idempotent.
Existing data is preserved after application restart.

### Run tests

```powershell
python -m pytest -v
python -m pytest --cov=app --cov-report=term-missing
```

### Code quality checks

```powershell
python -m ruff check app tests --select E4,E7,E9,F,I
python -m bandit -r app
```


### Application skeleton verification

| Check | Result |
|-------|--------|
| GET /health | Passed |
| GET /users | Passed |
| Swagger UI | Passed |
| SQLite initialization | Passed |
| Pytest | 8/8 tests passed |
| Code coverage | 100% |
| Ruff | All checks passed |
| Bandit | No issues identified |

A non-blocking HTTPX warning was observed during testing.
All tests completed successfully.

### Implementation status

- [x] Lab 1 requirements and architecture
- [x] API contract
- [x] Tracker-slice Skill v0
- [x] Skill activation evaluation
- [x] Python environment setup
- [x] FastAPI and SQLite skeleton
- [x] Slice A
- [ ] Slice B
- [ ] Slice C
- [ ] Slice D
- [ ] Skill refinement and final evaluation

## Slice A - Create and read issues

Implemented endpoints:

| Method | Endpoint | Description |
|---|---|---|
| POST | /issues | Create an issue |
| GET | /issues | List issues |
| GET | /issues/{id} | Get issue by ID |

Issues are stored in SQLite and persist after application restart.

New issues have OPEN status and medium priority by default.

### Verification results

- pytest: 75 passed, 1 warning
- Coverage: 97%
- Ruff: all checks passed
- Bandit: no issues identified

![Swagger UI - Slice A](docs/evidence/swagger-slice-a.png)

Detailed report: [Lab 02](docs/lab-02.md)
