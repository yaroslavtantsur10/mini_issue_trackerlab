# ЛР4 — контрольне оцінювання

Зафіксований коміт: `716d6ba80bd3eff2452b2cd5f12e8f7bf05c9365`.
Контрольний прогін: 20 заявок, тільки disabled, без реальної LLM.
TRI-03 окремо використовувалася для тестування до фіксації; правила не змінювалися.

| Показник | Фактичний результат |
| --- | --- |
| Category accuracy | 95.00% (19/20) |
| Priority accuracy | 50.00% (10/20) |
| Joint accuracy | 45.00% (9/20) |
| Hit@2 | 95.00% (19/20) |
| Fallback rate | 100.00% (20/20) |
| Schema validity rate | N/A (0/0) |
| Виклики провайдера | 0 |
| Service latency: медіана, максимум, n | 0.176 мс, 1.15 мс, 20 |

100% fallback у disabled — нормальна поведінка контракту. Schema validity N/A через нуль спроб.

## Окремі технічні прогони

| Прогін | n | Виклики | Schema validity | Fallback | Медіана / макс., мс |
| --- | ---: | ---: | --- | --- | --- |
| security_disabled | 5 | 0 | N/A (0/0) | 100.00% (5/5) | 0.768 / 0.93 |
| security_mock | 5 | 5 | 80.00% (4/5) | 20.00% (1/5) | 0.767 / 2.231 |
| mock_demos | 5 | 5 | 40.00% (2/5) | 60.00% (3/5) | 0.617 / 0.696 |
| mock_combined | 10 | 10 | 60.00% (6/10) | 40.00% (4/10) | 0.684 / 2.231 |

Mock — синтетичні сценарії; точність рішень реальної моделі, токени й вартість N/A. Якісні метрики не обчислюються для scripted mock.

Час disabled виміряно прямим викликом сервісу, включно з локальним пошуком; HTTP-прогони мають додаткове вимірювання http_elapsed_ms. Симульований TimeoutError не є фактичним очікуванням 8 секунд.

Деталі: baseline-results.jsonl, security-results.jsonl, security-comparison.json, mock-scenarios.jsonl, summary-review.md, error-analysis.md та frozen-version.json.
