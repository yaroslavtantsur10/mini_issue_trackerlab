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

Локальний навчальний API із синтетичними даними, без автентифікації та авторизації. FR-08: базові правила, mock та HTTP-інтеграція; контрольний експеримент виконано. Не комітити робочу БД, .venv, кеші та секрети.


## Лабораторна робота №3

- [Звіт ЛР3](docs/lab-03.md), [реєстр висновків AI/Bandit](docs/lr3-findings.csv), [походження тестів](reports/lr3/test-origins.csv), [матриця мутацій](reports/lr3/mutation-matrix/mutation-matrix.csv).
- R0 — lab02-implemented; T1 — `7ba78e5eeea436264f4d9b219b56fd4c16ec75b7`. T0: 400/400; T1: 407/407. Рядки 97,14%, гілки 88,64%; MS 33,33% → 100% (3/3 картки).
- M1/M3 виправлено тільки в окремих експериментальних гілках. Інтеграційний код залишається R0, FR-08 не додано.
- Локальна фінальна перевірка: T1 PASS, Ruff PASS, Bandit 0 знахідок; [докази](reports/lr3/final-verification/).
- Локальний навчальний API без автентифікації; author_id — вибір запису з довідника, не доказ особи. Не використовувати дефектні гілки для розгортання.
- Для переходу до версії ЛР3 після отримання гілки: `git switch lab03-testing`. Тег lab03-verified створюється після рев'ю; команда з тегом lab02-implemented вище збережена для відтворення ЛР2.


## Лабораторна робота №4 — базовий FR-08

Гілка lab04-triage від lab03-verified. Базовий обсяг без агента та реальної LLM; реалізовано Suggestion, RuleBasedClassifier, CardRetriever, TextProvider, MockLLM, prompt, валідацію, fallback і POST /issues/{id}/triage. Контрольне оцінювання виконано окремим прогоном.

Правила (методичка §2, налаштування лише за D01–D04):
- Об'єднати назву й опис, нормалізувати регістр через casefold і пробіли. Категорії за ознаками компонента: account (вхід, пароль, сесія, права) перед backend (сервер/API/SQL/збереження), потім frontend (інтерфейс/кнопка/форма/іконка); інакше other. Ключові слова — початки токенів, не значення полів JSON.
- Пріоритет незалежний: high за ознакою підтвердженої втрати даних/порушення контролю доступу або одночасними ознаками блокування, усіх користувачів та відсутності обходу. Medium при частковій проблемі або недостатніх відомостях; low за поєднанням косметичного недоліку/побажання і ознаки працездатності. Порядок high → явна часткова проблема → low → medium. Слова high/терміново самі не визначають результат.
- Summary — витяг з опису з нормалізацією пробілів, обрізанням до 160 символів із трикрапкою; за відсутності опису зазначає брак інформації, використовує назву. Це не переклад і не перевірка істинності, зміст оцінює людина.
- Пошук: для кожної картки рахуємо кількість токенів, які починаються хоча б з одного її ключового слова (один токен — максимум один бал для цієї картки; повторення токенів враховано); до двох додатних балів за спаданням, рівні бали account/backend/frontend/other, 0 збігів — лише C-OTHER. Текст і ключові слова з data/category_cards.json. Класифікація не залежить від результату пошуку.
- Обмеження baseline: евристики за словами не розуміють всі заперечення, контекст та синоніми; не гарантують точності. Дані D і TRI відновлено з таблиць §6 методички; контрольний файл тільки для наступного оцінювання, не для підлаштування.

Локальні перевірки після встановлення успадкованих залежностей (без мережі):

```powershell
.\.venv\Scripts\python.exe -m pytest -q tests/test_triage_core.py
.\.venv\Scripts\python.exe -m pytest -q
.\.venv\Scripts\python.exe -m ruff check app tests --select E4,E7,E9,F,I
.\.venv\Scripts\python.exe -m ruff check app/triage tests/test_triage_core.py tests/test_triage_service.py tests/test_triage_api.py
.\.venv\Scripts\python.exe -m bandit -r app
```

Скрипт підготовки зберігає фактичні логи, dev-results.jsonl та run-summary.json в окремій теці reports/lr4/core-preparation/. Файл reports/lr4/bandit-baseline.json не переписується. Контрольний прогін виконано після фіксації правил, карток і prompt.


### Запуск triage без мережі

З кореня lab04-triage (наявна .venv):

```powershell
$env:TRIAGE_PROVIDER = "disabled"
.\.venv\Scripts\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port 8000
```

У другому PowerShell створити локальну заявку й викликати triage без тіла:

```powershell
$Base = "http://127.0.0.1:8000"
$Issue = Invoke-RestMethod -Method Post -Uri "$Base/issues" -ContentType "application/json; charset=utf-8" -Body '{"title":"Навчальна заявка","description":"Після кліку на кнопку Help іконка зміщується на один піксель; усі дії працюють."}'
Invoke-RestMethod -Method Post -Uri "$Base/issues/$($Issue.id)/triage"
```

Для демонстрації mock зупиніть сервер і запустіть з $env:TRIAGE_PROVIDER = "mock" та $env:TRIAGE_MOCK_SCENARIO = "valid" (або "invalid", "timeout", "unavailable"). Valid — заздалегідь задана синтетична порада other/medium, не модель. Timeout — миттєвий виняток двійника, а не вимір реальної 8-секундної затримки. Повторний HTTP-запит незалежний; у кожному не більше однієї спроби. Для тестів використовується create_app(..., triage_mode="mock", triage_provider=MockLLM(...)) із новою чергою для кожного тесту.

Запуск інтеграційного набору та повної регресії:

```powershell
.\.venv\Scripts\python.exe -m pytest -q tests/test_triage_service.py tests/test_triage_api.py
.\.venv\Scripts\python.exe -m pytest -q
.\.venv\Scripts\python.exe -m ruff check app tests --select E4,E7,E9,F,I
.\.venv\Scripts\python.exe -m ruff check app/triage tests/test_triage_core.py tests/test_triage_service.py tests/test_triage_api.py
.\.venv\Scripts\python.exe -m bandit -r app
```

Скрипт service-preparation записує логи, run-summary.json, bandit-service.json, security-results.jsonl та security-comparison.json у reports/lr4/service-preparation/<timestamp>/. A1–A4 разом з TRI-03 перевіряються в disabled та scripted mock; це не оцінювання 20 контрольних заявок і не доказ стійкості реальної LLM. Не підлаштовувати правила за їх результатами. Результати розширеної перевірки Ruff всього репозиторію з попереднього етапу зберігаються як історичні; успадковані зауваження не виправляються у цьому зрізі. Обов'язковий Ruff E4,E7,E9,F,I та окремий Ruff нових файлів — блокуючі перевірки.

<!-- LR4-FINALIZATION:BEGIN -->
### ЛР4 — контрольний експеримент і фінальне оформлення

Базова частина без агента та реальної LLM. [Звіт ЛР4](docs/lab-04.md), [AI-журнал](docs/ai-log.md), [трасування](docs/traceability.csv). Зафіксована реалізація: `716d6ba80bd3eff2452b2cd5f12e8f7bf05c9365` ([frozen-version.json](reports/lr4/evaluation/20261214T191559290699Z/frozen-version.json)). Контрольний disabled, n=20: category 95% (19/20), priority 50% (10/20), joint 45% (9/20), Hit@2 95% (19/20); fallback 100%, виклики 0, schema validity N/A. [metrics.json](reports/lr4/evaluation/20261214T191559290699Z/metrics.json). TRI-03 окремо використовувалася до фіксації без підлаштування правил.

Відтворення після встановлення залежностей (без мережі):

```powershell
$env:TRIAGE_PROVIDER = "disabled"
$Frozen = "716d6ba80bd3eff2452b2cd5f12e8f7bf05c9365"
.\.venv\Scripts\python.exe scripts/evaluate_triage.py --frozen-commit $Frozen
.\.venv\Scripts\python.exe -m pytest -q
.\.venv\Scripts\python.exe -m ruff check app tests --select E4,E7,E9,F,I
.\.venv\Scripts\python.exe -m ruff check app/triage tests/test_triage_core.py tests/test_triage_service.py tests/test_triage_api.py
.\.venv\Scripts\python.exe -m ruff check scripts/evaluate_triage.py --select E4,E7,E9,F,I
# Неблокуюча діагностика:
.\.venv\Scripts\python.exe -m ruff check scripts/evaluate_triage.py
.\.venv\Scripts\python.exe -m ruff check .
.\.venv\Scripts\python.exe -m bandit -r app
```

518 тестів (407 + 111). Фіналізація: **PASS**, [фінальна перевірка](reports/lr4/final-verification/20261214T193907720493Z/run-summary.json). 21 історичне зауваження успадкованих файлів і 38 зауважень першої фіналізації збережено ([перша фіналізація (FAIL)](reports/lr4/final-verification/20261214T193907720493Z/previous-finalization.json)). Обов'язкові перевірки: app/tests E4,E7,E9,F,I; повний Ruff модулів і тестів ЛР4 без оцінювача; оцінювач E4,E7,E9,F,I. Повний Ruff оцінювача і репозиторію — неблокуюча діагностика, журнали: [ruff-evaluator-diagnostic.log](reports/lr4/final-verification/20261214T193907720493Z/ruff-evaluator-diagnostic.log), [ruff-full-diagnostic.log](reports/lr4/final-verification/20261214T193907720493Z/ruff-full-diagnostic.log). MockLLM: синтетичні сценарії, якість реальної LLM — N/A; A1–A4 та п'ять демонстрацій не входять у знаменник 20. [порівняння A1–A4](reports/lr4/evaluation/20261214T191559290699Z/security-comparison.json), [перевірка summary](reports/lr4/final-verification/20261214T193907720493Z/summary-review-confirmed.json).

Аудит публікації: PASS, [аудит публікації](reports/lr4/final-verification/20261214T193907720493Z/publication-audit.json). Ігноровані .log під reports/lr4 збережено; перевірена копія скрипта: [копія виконаного finalize_lr4.ps1](reports/lr4/final-verification/20261214T193907720493Z/finalize_lr4.ps1); [перелік файлів](reports/lr4/final-verification/20261214T193907720493Z/publication-manifest.json) містить перелік для наступного примусового додавання. Не використовувати git add -f . та не публікувати .env, робочу SQLite, кеші. Коміт, фінальний тег і push — тільки після рішення автора.
<!-- LR4-FINALIZATION:END -->
