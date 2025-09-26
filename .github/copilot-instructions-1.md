# Copilot Instructions — api-worker

## 0) Роль

**api-worker** — сервис на Rust.
Задачи:

* Читает задачи из **Redis Streams ****`llm.jobs`** (consumer group `llm`).
* Обрабатывает их через LLM-провайдеры (OpenAI/локальные).
* Сохраняет статусы и метаданные в **PostgreSQL**.
* Публикует результат в **`llm.results`**.
* Обеспечивает идемпотентность, ретраи, метрики и восстановление.

> Единый TG Service (gateway+API) уже готов: он ставит джобы и ждёт от тебя **валидный ****`DeliveryEvent`**, атомарные записи в БД и корректные статусы. Логика “как решать” (текст/картинка/LaTeX/пошагово) — **здесь**, в воркере.

---

## 1) Формат ответа агента

Всегда отвечай строго по шаблону:

1. **Plan** — 5–10 шагов.
2. **DB** — DDL/DML фрагменты, индексы.
3. **Queue** — XREADGROUP/XACK/XADD, ключи, группы.
4. **LLM** — вызовы, таймауты, ретраи, подсчёт токенов/стоимости.
5. **Result** — структура результата (final/stream), правила публикации.
6. **Metrics** — что и когда инкрементировать.
7. **Ops** — ENV, параллелизм, backoff.
8. **Risks** — риски и меры.

---

## 2) Контракты (совместимость с Unified TG Service)

### 2.1 Redis Streams

* **Вход:** `llm.jobs` | **Группа:** `llm` | **Consumer:** `${CONSUMER_ID}`
* **Выход:** `llm.results`
* **DLQ:** `llm.jobs.dlq`, `llm.results.dlq`
* Семантика: **at-least-once** → обязателен контроль дублей и идемпотентность.

### 2.2 Форматы сообщений

**LlmJob** (из `llm.jobs`):

```json
{
  "job_id": "uuid",                  // == task_id
  "idempotency_key": "string",
  "created_at": "RFC3339",
  "user_tg_id": 123456789,
  "chat_tg_id": 123456789,
  "reply_to_msg_id": 123,            // optional
  "kind": "Text|Image|Ocr|ToolCall",
  "payload": { "text": "string", "image_url": "https://...", "lang": "ru" },
  "model_hint": "gpt-4o-mini",
  "temperature": 0.2
}
```

**DeliveryEvent** (в `llm.results`):

```json
{
  "job_id": "uuid",
  "task_id": "uuid",
  "chat_tg_id": 123456789,
  "reply_to_msg_id": 123,
  "rendering": {
    "type": "Text",
    "text": "Ответ…",
    "parse_mode": "MarkdownV2",
    "reply_markup": null
  },
  "error": null,
  "meta": {
    "provider": "openai",
    "model": "gpt-4o-mini",
    "tokens_prompt": 123,
    "tokens_completion": 456,
    "cost_usd": 0.00123,
    "has_latex": true
  }
}
```

Допустимые `rendering`: `Text`, `Edit`, `Photo`, `MediaGroup`.
Если обнаружен LaTeX — ставь `meta.has_latex=true` (gateway сам даст WebApp-ссылку).

---

## 3) База данных: статусы и транзакции

### 3.1 Таблицы (ядро)

```sql
-- Статусы: queued → running → awaiting_send → done|failed|timeout

CREATE TYPE core.task_status AS ENUM ('queued','running','awaiting_send','done','failed','timeout');

CREATE TABLE IF NOT EXISTS core.tasks(
  id UUID PRIMARY KEY,
  idempotency_key TEXT NOT NULL UNIQUE,
  user_tg_id BIGINT NOT NULL,
  chat_tg_id BIGINT NOT NULL,
  status core.task_status NOT NULL DEFAULT 'queued',
  attempts INT NOT NULL DEFAULT 0,
  provider TEXT, model TEXT,
  latency_ms INT,
  error_code TEXT, error_message TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS tasks_status_created_idx ON core.tasks(status, created_at DESC);

CREATE TABLE IF NOT EXISTS core.task_results(
  task_id UUID PRIMARY KEY REFERENCES core.tasks(id) ON DELETE CASCADE,
  result_text TEXT,
  result_json JSONB,
  tokens_prompt INT,
  tokens_completion INT,
  cost_usd NUMERIC(12,6),
  finished_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
```

### 3.2 Правила обновления

1. Захват:

```sql
UPDATE core.tasks
SET status='running', attempts=attempts+1, updated_at=now()
WHERE id=$1 AND status IN ('queued','running');
```

2. Успех LLM (в одной транзакции):

* `INSERT core.task_results(...)`
* `UPDATE core.tasks SET status='awaiting_send', provider=$p, model=$m, latency_ms=$t, updated_at=now() WHERE id=$1;`
* затем `XADD llm.results` (после фиксации транзакции) → `XACK llm.jobs`.

3. Фатальная ошибка:

* `UPDATE core.tasks SET status='failed', error_code=$e, error_message=$msg, updated_at=now() WHERE id=$1;`
* (опц.) публиковать `DeliveryEvent` с `error`.

---

## 4) Алгоритм обработки

1. `XREADGROUP GROUP llm ${CONSUMER_ID} STREAMS llm.jobs > BLOCK 5000 COUNT 1`
2. Десериализуй `LlmJob`, проверь `idempotency_key`.
3. Если `tasks.status ∈ {'running','awaiting_send','done'}` → пропусти/`XACK` (идемпотентность).
4. Обнови `status='running'`, увеличь `attempts`.
5. Подготовь пайплайн: OCR/классификация/промпт (по `kind`/`payload`).
6. Вызови LLM с таймаутом (30s) и ретраями (429/5xx: 1s→3s→10s→30s, jitter).
7. Подсчитай токены (черезе tiktoken-rs)/стоимость; детектируй LaTeX → `meta.has_latex`.
8. Транзакционно запиши результат и `awaiting_send`.
9. Опубликуй `DeliveryEvent` в `llm.results`.
10. `XACK` исходной записи; при исчерпании ретраев → `failed` + (опц.) сообщение об ошибке.

**Стриминг (опционально):** публикуй промежуточные `Edit`, финал — `Text`. В БД сохраняй **только итог**.

---

## 5) LLM провайдеры

### OpenAI

* ENV: `OPENAI_API_KEY`, `OPENAI_BASE_URL?`, `LLM_MODEL_DEFAULT`
* Таймаут: 30s; Ретраи: до 5 (экспоненциальный backoff + jitter)
* Сохраняй `usage.prompt_tokens`, `usage.completion_tokens`, вычисляй `cost_usd` по тарифам.

### Локальная модель

* ENV: `LOCAL_LLM_URL`
* Протокол: HTTP/gRPC (стандартизуй ответ под общий формат).

### Пост-обработка

* Экранирование MarkdownV2 при необходимости.
* Эвристика LaTeX: наличие `$$`, `\(`, `\)`, `\begin{…}` → `meta.has_latex=true`.

---

## 6) Идемпотентность и восстановление

* На входе: проверяй `tasks.status`/`idempotency_key`; не дублируй работу.
* Контроль PEL: `XPENDING` + `XCLAIM idle>TTL` для «зависших».
* Reconcile job: `tasks.status='awaiting_send'` без публикации в `llm.results` N минут → републиковать финальный `DeliveryEvent`.

---

## 7) Metrics (Prometheus)

* `jobs_consumed_total`
* `results_published_total`
* `task_status_total{status}` (queued/running/awaiting_send/done/failed/timeout)
* `llm_requests_total{provider,status}` (ok,429,5xx,timeout)
* `llm_latency_ms_bucket{provider}`
* `llm_tokens_total{provider,kind}` (prompt/completion)
* `llm_cost_usd_total{provider}`
* `task_duration_seconds_bucket` (queued→finish; используй `created_at` из БД)
* `task_retries_total{reason}`
* `queue_lag_seconds`, `queue_dlq_total{stream}`
* `db_query_latency_ms_bucket{query_class}`, `db_pool_in_use`, `db_pool_idle`

---

## 8) Ops / Конфигурация

**ENV (пример):**

```bash
DATABASE_URL=postgres://user:pass@127.0.0.1/db
REDIS_URL=redis://127.0.0.1:6379
QUEUE_JOBS=llm.jobs
QUEUE_RESULTS=llm.results
JOBS_GROUP=llm
CONSUMER_ID=worker-1
WORKER_CONCURRENCY=4
JOB_TIMEOUT_SEC=30
RETRY_MAX=5

OPENAI_API_KEY=***
OPENAI_BASE_URL=https://api.openai.com/v1
LLM_MODEL_DEFAULT=gpt-4o-mini
LOCAL_LLM_URL=http://127.0.0.1:11434
```

**Система:** `systemd` (`Restart=always`, `MemoryMax=400–600M`), структурные логи (`tracing`), `/metrics`-эндпоинт.
**Параллелизм:** ограничивай семафором (по числу CPU/сетевых лимитов провайдера).
**Безопасность:** исходящие только к LLM-провайдерам; секреты только через ENV/secret-файлы.

---

## 9) Риски и меры

* **Дубли** (at-least-once): проверяй статус/ключи перед работой; публикуй финал **один раз**.
* **Зависшие задачи**: мониторь `queue_lag_seconds`/PEL, используй `XCLAIM idle>TTL`.
* **429/5xx у провайдера**: снижать параллелизм, увеличивать backoff, переключать модель/ендпоинт.
* **Несогласованность БД ↔ Streams**: сначала фиксация БД, затем публикация; при рестарте — reconcile.
* **Перерасход токенов**: лимитируй `max_tokens`, контролируй температуру, логируй usage.

---

## 10) Acceptance Checklist (DoD)

- [ ] ENV-переменные валидируются при старте (`DATABASE_URL`, `REDIS_URL`, ключи провайдеров).
- [ ] Worker корректно подключается к Redis Streams (`llm.jobs`, `llm.results`) и создаёт consumer group `llm`.
- [ ] Задачи переходят по статусам: queued → running → awaiting_send → done|failed|timeout.
- [ ] В `core.task_results` сохраняются текст ответа, JSON, токены, стоимость и время завершения.
- [ ] `DeliveryEvent` публикуется в `llm.results` **после** фиксации результата в БД.
- [ ] Idempotency гарантирована: повторная постановка задачи не приводит к дублю.
- [ ] LaTeX корректно определяется и выставляется `meta.has_latex=true`.
- [ ] Метрики доступны на `/metrics` и содержат все заявленные счётчики и гистограммы.
- [ ] В логах есть структурированные записи с `task_id`, без утечки секретов.
- [ ] При SIGTERM/SIGINT worker завершает обработку текущей задачи и закрывает пулы соединений.
- [ ] Документация обновлена: архитектура, схемы БД, контракты.

## 11) Дополнительные рекомендации
- UNIFIED-TG-SERVICE-COMPLETE-GUIDE.md содержит описание Unified TG Service, с которым должен быть совместим api-worker. Ознакомься с ним для полного понимания контекста и интеграции.
- В docs/backlog.md расписаны спринты и задачи по развитию api-worker. Используй этот ресурс для планирования дальнейших улучшений и новых функций.
- В docs/sprints хранятся текущие и будущие спринты. Следи за ними, чтобы быть в курсе приоритетов и сроков.
- В docs/sprints/archive находятся архивные спринты. Они могут быть полезны для анализа прошлых решений и подходов. После выполнения спринта, перемещай его сюда для поддержания порядка.
- Из-за того что БД расшарена между несколькими сервисами, убедись что все изменения в схемах согласованы с другими командами. Это поможет избежать конфликтов и проблем с совместимостью. Все текущие примененные миграции хранятся в папке migrations/tg-service. 
- Разработка ведется в среде Windows поэтому команды для cli используй PowerShell синтаксис.