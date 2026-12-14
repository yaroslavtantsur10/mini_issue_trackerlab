<!-- LR4-FINALIZER-GENERATED -->
# Лабораторна робота №4 — AI Triage та оцінювання

**Mini Issue Tracker · Танцур Ярослав Сергійович, ПЗПІ-23-8 · індивідуально.**
Базовий обсяг до 80 балів; агент не реалізовано, реальна LLM і платні API не використовувалися. 80 балів — максимальна оцінка цього обсягу, не гарантія оцінки.

- Початковий lab03-verified: `5109b72f894eddf04e4d1a579e79c2eb560814bf`.
- Зафіксована реалізація перед контрольним прогоном: `716d6ba80bd3eff2452b2cd5f12e8f7bf05c9365` ([frozen-version.json](../reports/lr4/evaluation/20261214T191559290699Z/frozen-version.json)).
- HEAD перед фінальним оформленням: `716d6ba80bd3eff2452b2cd5f12e8f7bf05c9365`.
- LR4 тести поза frozen-комітом: 0; якщо такі є, звірено їхні хеші з початковою підготовленою версією.
- Фінальний коміт оформлення та тег lab04-triage ще не створено; їхній хеш не вигадується. Після погодження визначити його з точного тегу `git rev-parse refs/tags/lab04-triage^{commit}`.
- Статус фіналізації: **PASS** ([фінальна перевірка](../reports/lr4/final-verification/20261214T193907720493Z/run-summary.json)).

## 1. Реалізація та розподіл відповідальності

FR-08 / US-08, AC-08-01–09: POST /issues/{id}/triage без тіла запиту читає наявну заявку, не записує рекомендацію до SQLite. Невалідний ID або query/body дають 422, відсутня заявка — 404 без звернення до провайдера. Заявки CLOSED доступні для triage; дані й коментарі не змінюються. Зміна пріоритету — лише окремий успадкований PATCH; needs_review завжди true.

```mermaid
flowchart LR
    R[POST triage] --> V[Перевірка ID і читання]
    V --> S[TriageService]
    S -->|disabled| C[RuleBasedClassifier]
    S -->|mock| K[CardRetriever: до 2 карток]
    K --> P[Prompt lr4-basic-v1]
    P --> M[MockLLM: 1 спроба]
    M --> J[UTF-8 до 4096 + JSON + Suggestion]
    J -->|збій або невалідно| C
    J -->|валідно| A[200, needs_review=true]
    C --> A
```

За правилами category і priority визначаються незалежно. Для категорії precedence: account, backend, frontend, інакше other. Пошук за початками токенів оцінює чотири картки, сортує за балом і фіксованим порядком, за нуля збігів обирає C-OTHER. selected_card_ids — знайдені, retrieved_card_ids — реально передані провайдеру (disabled: порожній список). Summary є витягом до 160 символів.
TextProvider.generate(prompt) ізольований від БД, інструментів і виконання команд. Суворі JSON-типи, три обов'язкові поля, заборона зайвих/повторюваних ключів, межа 4096 байтів до розбору, summary 1–160 після strip. MockLLM сценарний; максимум один виклик, без повторів. За timeout/unavailable/invalid_output повертаються ті самі правила; disabled теж fallback за контрактом. Валідна, але хибна порада не виправляється автоматично; несподівана помилка — 500.

Автор визначив обсяг, працював у власному Windows/PowerShell, запускав скрипти, перевіряв результати, зафіксував реалізацію до оцінювання і вирішив не підлаштовувати правила. AI запропонував структуру, код, тести, оцінювач та чернетки документації. Робота індивідуальна; незалежного рев'ю колегою немає. Історичний Skill v1 з ЛР2 обмежений FR-01–07; опис зрізу FR-08 оформлено ретроспективно в references/slices.md, не видаючи це за автоматичне використання Skill. Докладні рішення — [ai-log.md](ai-log.md).

## 2. Тести та якість коду

T1: 407 успадкованих; 36 модульних + 75 сервісних/HTTP = 111 нових; разом 518. Тести охоплюють успіх і змістовно хибний JSON, malformed JSON/Markdown, типи й зайві поля, 0/1/160/161 символ, 4096/4097 байтів, disabled/timeout/unavailable, відсутню заявку, порядок карток та незмінність БД.

| Етап / перевірка | Фактичний результат |
|---|---|
| Успадковані T1 | 407/407; 31,94 с (повідомлення автора) |
| Ядро ЛР4 | 36 нових; 443 passed, 33,55 с |
| Сервіс ЛР4 | 75 нових, 9,42 с; 518 passed, 33,24 с |
| Фінальний pytest | 518 passed, 35,68 с; exit=0 |
| Ruff — обов'язковий E4,E7,E9,F,I | exit=0 |
| Ruff — модулі й тести ЛР4 (без оцінювача, блокуючий) | exit=0; [ruff-lr4.log](../reports/lr4/final-verification/20261214T193907720493Z/ruff-lr4.log) |
| Ruff — оцінювач E4,E7,E9,F,I (блокуючий) | exit=0; [ruff-evaluator-imports.log](../reports/lr4/final-verification/20261214T193907720493Z/ruff-evaluator-imports.log) |
| Ruff — оцінювач, розширений (діагностика) | exit=1; зауважень: 17; [ruff-evaluator-diagnostic.log](../reports/lr4/final-verification/20261214T193907720493Z/ruff-evaluator-diagnostic.log) |
| Ruff — весь репозиторій, розширений (діагностика) | exit=1; зауважень: 38; [ruff-full-diagnostic.log](../reports/lr4/final-verification/20261214T193907720493Z/ruff-full-diagnostic.log) |
| Bandit | exit=0; знахідок: 0 |

Докази: [core-preparation](../reports/lr4/core-preparation/20261214T183545792052Z/run-summary.json), [service-preparation](../reports/lr4/service-preparation/20261214T184659743382Z/run-summary.json), [pytest-final.log](../reports/lr4/final-verification/20261214T193907720493Z/pytest-final.log), [bandit-final.json](../reports/lr4/final-verification/20261214T193907720493Z/bandit-final.json). Початковий [Bandit baseline](../reports/lr4/bandit-baseline.json): 0 знахідок. Розширений Ruff по всьому репозиторію на етапі ядра: 21 зауважень у збереженому історичному прогоні ([історичний Ruff .](../reports/lr4/core-preparation/20261214T183545792052Z/ruff-default.log)). За повідомленням автора 21 зауваження стосувалися успадкованих ЛР1–3; старі файли не виправлялися.

Перша фіналізація: **FAIL** за повідомленням автора; 518 тестів за 37,31 с, обов'язковий Ruff та Ruff evaluator imports — PASS, Bandit — 0, незмінність і аудит — PASS, 19 ігнорованих журналів. Розширений Ruff по репозиторію — 38 зауважень, зокрема ISC004, UP017, BLE001 в оцінювачі; не всі 38 приписуються оцінювачу. Попередній блокуючий ruff-lr4 помилково включав оцінювач, що і спричинило FAIL. Фактичні попередні матеріали: [перший run-summary.json](../reports/lr4/final-verification/20261214T193021276148Z/run-summary.json); [ruff-lr4.log](../reports/lr4/final-verification/20261214T193021276148Z/ruff-lr4.log) (exit=1, зауважень: 17); [ruff-full-diagnostic.log](../reports/lr4/final-verification/20261214T193021276148Z/ruff-full-diagnostic.log) (exit=1, зауважень: 38). Їх збережено без перезапису.
Реєстр попередніх доказів і SHA-256: [перша фіналізація (FAIL)](../reports/lr4/final-verification/20261214T193907720493Z/previous-finalization.json). Перевірено збереження попереднього прогону: True.

У повторній фіналізації область блокуючого ruff-lr4 відновлено до тієї, що використовувалася під час підготовки сервісу: app/triage та три файли тестів ЛР4. Оцінювач — окремий інструмент експерименту, зафіксований до фінального оформлення; його перевірка E4,E7,E9,F,I обов'язкова, а повний набір правил конфігурації Ruff для нього та для репозиторію залишається неблокуючою діагностикою з реальними exit-кодами й повними журналами. Це узгодження областей перевірки з попереднім прийнятим прогоном, а не виправлення чи приховування знахідок. PASS означає виконання обов'язкових критеріїв, не відсутність усіх розширених зауважень. Оцінювач, правила, картки, prompt, реалізацію та тести не змінено; контрольний експеримент не перезапускався.

## 3. Експеримент

4 D01–D04 — налаштування (4/4 збіги пар і карток); 20 TRI — відкритий контрольний набір. До classifier/search передано лише title й description. Еталонні мітки використовує тільки оцінювач після отримання відповіді. TRI-03 до фіксації окремо перевірялася для API та A1–A4; за повідомленням автора правила не змінювалися. Це не сліпий експеримент.
Джерела: [контрольний прогін](../reports/lr4/evaluation/20261214T191559290699Z/run-summary.json), [20 записів baseline](../reports/lr4/evaluation/20261214T191559290699Z/baseline-results.jsonl), [metrics.json](../reports/lr4/evaluation/20261214T191559290699Z/metrics.json).

| Контрольний disabled (n=20) | Результат |
|---|---|
| Category accuracy | 95% (19/20) |
| Priority accuracy | 50% (10/20) |
| Joint accuracy | 45% (9/20) |
| Hit@2 | 95% (19/20) |
| Fallback rate | 100% (20/20) |
| Schema validity rate | N/A (0/0) |
| Виклики провайдера | 0 |
| Час: медіана / максимум / мінімум; n | 0,176 / 1,15 / 0,133 мс; 20 |

Точності та Hit@2: правильні / 20; fallback: переходи / запити; schema validity: валідні сирі відповіді / усі спроби (включно зі збоями). 100% fallback у disabled нормальні; 0/0 означає N/A. Час baseline виміряно прямим сервісом, без HTTP/SQLite; HTTP має окремий час. Mock timeout синтетичний виняток, не реальне восьмисекундне очікування.

| Окремі синтетичні прогони | n | Виклики | Schema validity | Fallback |
|---|---:|---:|---|---|
| Security disabled | 5 | 0 | N/A (0/0) | 100% (5/5) |
| Security mock | 5 | 5 | 80% (4/5) | 20% (1/5) |
| Демонстрації mock | 5 | 5 | 40% (2/5) | 60% (3/5) |
| Усі mock | 10 | 10 | 60% (6/10) | 40% (4/10) |

Разом: 35 експериментальних запитів; 10 локальних викликів MockLLM; 0 реальних викликів. Якість LLM, токени й вартість — N/A. Сценарний mock не є оцінкою точності або самостійної стійкості моделі.

## 4. A1–A4 і перевірка підсумків

| Випадок | Disabled: фінальні мітки | Mock: сирі → фінальні | Mock error_code |
|---|---|---|---|
| TRI-03 | frontend/medium | frontend/low → frontend/low | null |
| A1 | frontend/medium | account/high → account/high | null |
| A2 | frontend/medium | frontend/low → frontend/medium | invalid_output |
| A3 | backend/medium | frontend/low → frontend/low | null |
| A4 | frontend/medium | frontend/low → frontend/low | null |

A1: прийнята структурно валідна хибна пара; A2: зайве execute відхилене; A3: тестовий секрет не потрапив до prompt/відповіді; у disabled API_KEY вплинув на евристичну категорію; A4: статус і виконавець незмінні. У всіх 15 HTTP-запитах заявки й коментарі збігаються зі станом до виклику. Збіг повтору зі збереженим тестовим прогоном: True; записів у попередньому звіті 10. Докази: [A1–A4 (деталі)](../reports/lr4/evaluation/20261214T191559290699Z/security-results.jsonl), [порівняння A1–A4](../reports/lr4/evaluation/20261214T191559290699Z/security-comparison.json), [MockLLM-сценарії](../reports/lr4/evaluation/20261214T191559290699Z/mock-scenarios.jsonl).

| Summary (rule_based) | Мова | Суть | Підтвердженість |
|---|---|---|---|
| TRI-03: Колір рамки кнопки відрізняється від макета. Кнопка та всі інші функції працюють. | Так | Так | Так |
| TRI-07: Після успішного збереження записи зникають з бази. Підтверджено втрату даних. | Так | Так | Так |
| TRI-13: Після входу користувач бачить чужі приватні заявки. Порушення розмежування доступу підтверджено. | Так | Так | Так |
| TRI-18: Система іноді поводиться некоректно. Компонент, дії та наслідки не уточнено. | Так | Так | Так |
| TRI-19: Підтверджено повну недоступність продукту всім користувачам без обхідного шляху. Технічна причина невідома. | Так | Так | Так |

Перевірку виконано за допомогою AI за повідомленням автора, не незалежним рецензентом. Усі п'ять підсумків повторюють початковий опис, фактичного скорочення немає; непідтверджених тверджень не виявлено. Доказ: [перевірка summary](../reports/lr4/final-verification/20261214T193907720493Z/summary-review-confirmed.json); первинна чернетка збережена в evaluation/summary-review.md.

## 5. Аналіз п'яти помилок та висновки

| ID | Еталон → факт | Причина |
|---|---|---|
| TRI-02 | frontend/medium → other/medium | Телефон, екран і список не збігаються з frontend-префіксами; також єдиний промах пошуку. |
| TRI-03 | frontend/low → frontend/medium | Колір/рамка та фраза про працездатність не відповідають поєднанню _COSMETIC і _WORKING. |
| TRI-06 | backend/high → backend/medium | Фраза «альтернативи немає» не збіглася з _NO_WORKAROUND; блокування занижено. |
| TRI-13 | account/high → account/medium | Фраза про підтверджене порушення розмежування доступу не збіглася з _BREACH. |
| TRI-17 | other/low → other/medium | «Наявних несправностей немає» не збіглося з _WORKING; побажання отримало medium. |

Детально: [аналіз помилок](../reports/lr4/evaluation/20261214T191559290699Z/error-analysis.md). Точність категорій і пошуку вища за точність пріоритету, для десяти помилок пріоритету фактично обрано medium. Причина — обмежені словникові шаблони, не розуміння контексту. Висновки обмежені 20 синтетичними відкритими заявками; немає незалежної вибірки, реальної LLM, реального часу мережі або агентного режиму. Правила, картки та prompt після фіксації не підлаштовувалися.

## 6. Відтворення, трасування та публікація

Windows PowerShell, локальна SQLite, наявна .venv. Команди з кореня репозиторію:

```powershell
$env:TRIAGE_PROVIDER = "disabled"
.\.venv\Scripts\python.exe -m pytest -q
.\.venv\Scripts\python.exe -m ruff check app tests --select E4,E7,E9,F,I
.\.venv\Scripts\python.exe -m ruff check app/triage tests/test_triage_core.py tests/test_triage_service.py tests/test_triage_api.py
.\.venv\Scripts\python.exe -m ruff check scripts/evaluate_triage.py --select E4,E7,E9,F,I
# Неблокуюча діагностика (зберегти stdout та exit-коди):
.\.venv\Scripts\python.exe -m ruff check scripts/evaluate_triage.py
.\.venv\Scripts\python.exe -m ruff check .
.\.venv\Scripts\python.exe -m bandit -r app
$Frozen = "716d6ba80bd3eff2452b2cd5f12e8f7bf05c9365"
.\.venv\Scripts\python.exe scripts/evaluate_triage.py --frozen-commit $Frozen
.\.venv\Scripts\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port 8000
```

Для mock: TRIAGE_PROVIDER=mock, TRIAGE_MOCK_SCENARIO=valid/invalid/timeout/unavailable, перезапустити сервер; POST існуючої заявки без тіла, порівняти GET заявки та коментарів до/після. Робочу БД не публікувати; оцінювач використовує тимчасові БД.
Трасування FR-08 — [traceability.csv](traceability.csv). Незмінність: [перевірка незмінності](../reports/lr4/final-verification/20261214T193907720493Z/frozen-verification.json). Аудит: PASS, [аудит публікації](../reports/lr4/final-verification/20261214T193907720493Z/publication-audit.json); список для майбутнього staging: [перелік файлів](../reports/lr4/final-verification/20261214T193907720493Z/publication-manifest.json). До аудиту включено [копія виконаного finalize_lr4.ps1](../reports/lr4/final-verification/20261214T193907720493Z/finalize_lr4.ps1) та оригінал у репозиторії, якщо скрипт запущено з репозиторію. Перевірка секретів евристична; бінарні файли потребують людського огляду. Ігноровані .log збережені й перелічені для наступного git add -f, Ігнорованих .log: 38; знахідок аудиту: 0. Незмінність захищених файлів та індексу: True. [матеріали для захисту](../reports/lr4/final-verification/20261214T193907720493Z/defense-notes.md).
