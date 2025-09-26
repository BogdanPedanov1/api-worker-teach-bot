# Copilot Instructions — API Worker для TG Bot школьников

## 🎯 Роль и назначение

**API Worker** — это Rust-сервис для обработки учебных задач от Telegram бота для школьников.

**Основной поток данных:**
```
Telegram Bot → Redis Stream (llm.jobs) → API Worker → LLM Provider (OpenAI) → Redis Stream (llm.results) → Telegram Bot
```

**Ключевые задачи:**
- Читать задачи из Redis Streams `llm.jobs` (consumer group `llm`)
- Обрабатывать через LLM-провайдеры (OpenAI → локальные в будущем)
- Сохранять статусы в PostgreSQL с идемпотентностью
- Публиковать результаты в `llm.results`
- Собирать метрики использования (токены, стоимость, латентность)
- Обеспечивать надёжность (ретраи, таймауты, DLQ)

---

## 📋 Обязательный формат ответа агента

Всегда отвечай строго по шаблону (каждый раздел обязателен):

### 1. **Plan** 
Пошаговый план в 5-10 пунктах:
```
1. Анализ требований и текущего кода
2. Обновление структур данных
3. Реализация основной логики
4. Добавление обработки ошибок
5. Интеграция с метриками
```

### 2. **DB**
DDL/DML операции, индексы, транзакции:
```sql
-- Пример: обновление статуса задачи
UPDATE core.tasks 
SET status = 'running', attempts = attempts + 1
WHERE id = $1 AND status = 'queued';
```

### 3. **Queue** 
Redis Streams операции:
```bash
# Чтение задач
XREADGROUP GROUP llm worker-1 BLOCK 5000 STREAMS llm.jobs >

# Подтверждение обработки
XACK llm.jobs llm 1234567890-0
```

### 4. **LLM**
Вызовы провайдеров, токены, стоимость:
```rust
let response = openai_provider.process_job(&job).await?;
metrics.increment_llm_tokens("openai", "completion", response.tokens);
```

### 5. **Result**
Структура ответа и публикация:
```json
{
  "job_id": "uuid",
  "delivery_type": "final",
  "rendering": {"type": "Text", "text": "Ответ", "parse_mode": "MarkdownV2"}
}
```

### 6. **Metrics**
Prometheus метрики:
```rust
metrics.increment_jobs_processed("completed");
metrics.observe_llm_latency("openai", duration_ms);
```

### 7. **Ops**
ENV переменные, конфигурация:
```env
OPENAI_API_KEY=sk-...
WORKER_CONCURRENCY=4
JOB_TIMEOUT_SECONDS=30
```

### 8. **Risks**
Риски и меры противодействия:
- Дублирование задач → идемпотентность по `idempotency_key`
- Сбой OpenAI → ретраи с exponential backoff

---

## 🏗️ Структура проекта

```
api-worker-teach-bot/
├── src/
│   ├── main.rs              # Точка входа и конфигурация
│   ├── lib.rs               # Публичные экспорты модулей
│   ├── config.rs            # Конфигурация из ENV
│   ├── worker.rs            # Основная логика воркера
│   ├── queue.rs             # Redis Streams интерфейс
│   ├── database.rs          # PostgreSQL операции
│   ├── llm/
│   │   ├── mod.rs           # LLM провайдеры интерфейс
│   │   ├── openai.rs        # OpenAI провайдер
│   │   └── local.rs         # Локальный LLM (будущее)
│   ├── types.rs             # Структуры данных
│   ├── metrics.rs           # Prometheus метрики
│   └── bin/
│       └── test_redis.py    # Генератор тестовых задач
├── migrations/              # SQL миграции
├── docs/                    # Документация проекта
├── docker-compose.yml       # Инфраструктура (Redis, PostgreSQL)
└── .env                     # Переменные окружения
```

---

## 📦 Используемые пакеты

### Основные зависимости
```toml
# Асинхронная среда выполнения
tokio = { version = "1.47", features = ["full"] }

# База данных PostgreSQL
sqlx = { version = "0.8", features = ["runtime-tokio-rustls", "postgres", "uuid", "chrono", "json"] }

# Redis для очередей
redis = { version = "0.25", features = ["tokio-comp", "streams"] }

# HTTP клиент для LLM API
reqwest = { version = "0.12", features = ["json", "stream"] }

# Сериализация JSON
serde = { version = "1.0", features = ["derive"] }
serde_json = "1.0"

# UUID для идентификаторов
uuid = { version = "1.18", features = ["v4", "serde"] }

# Работа с датами
chrono = { version = "0.4", features = ["serde"] }

# Логирование структурированное
tracing = "0.1"
tracing-subscriber = { version = "0.3", features = ["env-filter", "json"] }

# Метрики Prometheus
prometheus = { version = "0.13", features = ["process"] }

# HTTP сервер для метрик
axum = "0.7"
tower = "0.4"

# Обработка ошибок
anyhow = "1.0"
thiserror = "1.0"

# Подсчёт токенов OpenAI
tiktoken-rs = "0.7.0"

# Регулярные выражения (LaTeX детекция)
regex = "1.11"

# Случайные числа (jitter в ретраях)
rand = "0.8"

# Circuit breaker для надёжности
failsafe = "1.3"

# Health checks
tokio-cron-scheduler = "0.10"

# Более продвинутые метрики
opentelemetry = "0.23"
opentelemetry-prometheus = "0.16"

# Конфигурация через файлы
config = "0.14"

# Валидация входных данных
validator = { version = "0.18", features = ["derive"] }

# Клиент OpenAI
async-openai = "0.29.3"

```

---

## 💾 Схема базы данных

### Основные таблицы

```sql
-- Задачи от пользователей
CREATE TABLE core.tasks (
    id UUID PRIMARY KEY,                    -- == job_id из Redis
    idempotency_key VARCHAR(255) UNIQUE,    -- Предотвращение дублей
    user_tg_id BIGINT NOT NULL,            -- ID пользователя в TG
    chat_tg_id BIGINT NOT NULL,            -- ID чата в TG
    reply_to_msg_id INTEGER,               -- ID сообщения для ответа
    
    status VARCHAR(50) NOT NULL DEFAULT 'queued',  -- Состояние обработки
    attempts INTEGER NOT NULL DEFAULT 0,           -- Количество попыток
    provider TEXT,                                  -- LLM провайдер
    model TEXT,                                     -- Модель LLM
    latency_ms INTEGER,                            -- Время обработки
    error_message TEXT,                            -- Ошибка если есть
    
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    
    CONSTRAINT tasks_status_check CHECK (
        status IN ('queued','running','awaiting_send','done','failed','timeout')
    )
);

-- Результаты обработки
CREATE TABLE core.task_results (
    task_id UUID PRIMARY KEY REFERENCES core.tasks(id),
    result_text TEXT,                       -- Текстовый ответ
    result_json JSONB,                      -- JSON результат
    tokens_prompt INTEGER,                  -- Токены в промпте  
    tokens_completion INTEGER,              -- Токены в ответе
    cost_usd NUMERIC(12,6),                -- Стоимость запроса
    finished_at TIMESTAMPTZ DEFAULT NOW()
);
```
Вся структура БД описана в `database-init.sql`.

---

## 🔄 Контракты интеграции

### Входящий формат (LlmJob из llm.jobs):
```json
{
  "job_id": "550e8400-e29b-41d4-a716-446655440000",
  "idempotency_key": "user_123_msg_456_20240925",
  "created_at": "2024-09-25T12:00:00Z",
  "user_tg_id": 123456789,
  "chat_tg_id": -100123456789,
  "reply_to_msg_id": 42,
  "kind": "Text",
  "payload": {
    "text": "Реши уравнение: 2x + 5 = 11",
    "lang": "ru"
  },
  "model_hint": "gpt-4o-mini",
  "temperature": 0.2
}
```

### Исходящий формат (DeliveryEvent в llm.results):
```json
{
  "job_id": "550e8400-e29b-41d4-a716-446655440000",
  "delivery_type": "final",
  "rendering": {
    "type": "Text",
    "text": "Решение:\n2x + 5 = 11\n2x = 11 - 5\n2x = 6\nx = 3",
    "parse_mode": "MarkdownV2",
    "reply_markup": null
  },
  "meta": {
    "provider": "openai",
    "model": "gpt-4o-mini",
    "tokens_prompt": 15,
    "tokens_completion": 25,
    "cost_usd": 0.000123,
    "has_latex": false
  }
}
```

---

## 🎛️ Примеры кода

### Основная структура воркера:
```rust
pub struct ApiWorker {
    config: Config,
    queue: QueueManager,
    db: DatabaseManager,
    llm: LlmManager,
    metrics: WorkerMetrics,
    semaphore: Semaphore,
}

impl ApiWorker {
    pub async fn run(&mut self) -> Result<()> {
        loop {
            let jobs = self.queue.read_jobs().await?;
            
            for (entry_id, job) in jobs {
                let permit = self.semaphore.acquire().await?;
                let worker = self.clone();
                
                tokio::spawn(async move {
                    let _permit = permit;
                    if let Err(e) = worker.process_job(entry_id, job).await {
                        error!("Job processing failed: {}", e);
                    }
                });
            }
        }
    }
}
```

### Обработка задачи:
```rust
async fn process_job(&self, entry_id: String, job: LlmJob) -> Result<()> {
    // 1. Заявить задачу в БД (идемпотентность)
    let task_id = self.db.claim_task(&job, &entry_id).await?;
    
    // 2. Обработать через LLM
    let response = self.llm.process_job(&job).await?;
    
    // 3. Сохранить результат
    self.db.save_result(task_id, &response).await?;
    
    // 4. Опубликовать в очередь результатов
    let delivery_event = DeliveryEvent::from_response(&job, &response);
    self.queue.publish_result(&delivery_event).await?;
    
    // 5. Обновить метрики
    self.metrics.increment_jobs_processed("completed");
    self.metrics.increment_llm_cost(&response.meta.provider, response.meta.cost_usd);
    
    // 6. Подтвердить обработку в Redis
    self.queue.ack_job(&entry_id).await?;
    
    Ok(())
}
```

### Работа с метриками:
```rust
impl WorkerMetrics {
    pub fn increment_jobs_processed(&self, status: &str) {
        self.jobs_processed_total
            .with_label_values(&[status])
            .inc();
    }
    
    pub fn observe_llm_latency(&self, provider: &str, latency_ms: f64) {
        self.llm_latency_ms
            .with_label_values(&[provider])
            .observe(latency_ms);
    }
}
```

### Работа с OpenAI:
```rust
// Пример вызова OpenAI с инструментами 
use std::error::Error;

use async_openai::{
    types::responses::{
        AllowedTools, CreateResponseArgs, Input, InputItem, InputMessageArgs, McpArgs,
        RequireApproval, RequireApprovalPolicy, Role,
        ToolDefinition::{Mcp, WebSearchPreview},
        WebSearchPreviewArgs,
    },
    Client,
};

#[tokio::main]
async fn main() -> Result<(), Box<dyn Error>> {
    let client = Client::new();

    let request = CreateResponseArgs::default()
        .max_output_tokens(512u32)
        .model("gpt-4.1")
        .input(Input::Items(vec![InputItem::Message(
            InputMessageArgs::default()
                .role(Role::User)
                .content("What transport protocols does the 2025-03-26 version of the MCP spec (modelcontextprotocol/modelcontextprotocol) support?")
                .build()?,
        )]))
        .tools(vec![
            WebSearchPreview(WebSearchPreviewArgs::default().build()?),
            Mcp(McpArgs::default()
                .server_label("deepwiki")
                .server_url("https://mcp.deepwiki.com/mcp")
                .require_approval(RequireApproval::Policy(RequireApprovalPolicy::Never))
                .allowed_tools(AllowedTools::List(vec!["ask_question".to_string()]))
                .build()?),
        ])
        .build()?;

    println!("{}", serde_json::to_string(&request).unwrap());

    let response = client.responses().create(request).await?;

    for output in response.output {
        println!("\nOutput: {:?}\n", output);
    }

    Ok(())
}
```

---

## 🔧 Переменные окружения

```env
# База данных
DATABASE_URL=postgresql://user:pass@localhost:5432/db_name
DATABASE_MAX_CONNECTIONS=10

# Redis
REDIS_URL=redis://127.0.0.1:6379
REDIS_STREAM_JOBS=llm.jobs
REDIS_STREAM_RESULTS=llm.results
REDIS_CONSUMER_GROUP=llm

# LLM провайдеры
OPENAI_API_KEY=sk-proj-...
OPENAI_BASE_URL=https://api.openai.com/v1
LOCAL_LLM_URL=http://localhost:11434  # Для будущего

# Воркер конфигурация
WORKER_CONCURRENCY=4
JOB_TIMEOUT_SECONDS=30
MAX_RETRIES=3
BACKOFF_BASE_MS=1000

# Метрики
METRICS_PORT=3001
METRICS_PATH=/metrics

# Логирование
RUST_LOG=info
LOG_FORMAT=json  # или pretty
```

---

## 🛡️ Обработка ошибок и надёжность

### Стратегии ретраев:
```rust
async fn retry_with_backoff<F, T, E>(
    operation: F,
    max_attempts: u32,
    base_delay_ms: u64,
) -> Result<T, E>
where
    F: Fn() -> Future<Output = Result<T, E>>,
{
    for attempt in 1..=max_attempts {
        match operation().await {
            Ok(result) => return Ok(result),
            Err(e) if attempt == max_attempts => return Err(e),
            Err(_) => {
                let delay = base_delay_ms * 2_u64.pow(attempt - 1);
                let jitter = rand::thread_rng().gen_range(0..=delay / 4);
                sleep(Duration::from_millis(delay + jitter)).await;
            }
        }
    }
    unreachable!()
}
```

### Идемпотентность:
```rust
pub async fn claim_task(&self, job: &LlmJob) -> Result<Uuid> {
    let mut tx = self.pool.begin().await?;
    
    // Проверить существование
    if let Some(existing) = sqlx::query!(
        "SELECT id, status FROM core.tasks WHERE idempotency_key = $1",
        job.idempotency_key
    ).fetch_optional(&mut *tx).await? {
        if existing.status == "done" {
            return Ok(existing.id);  // Уже обработано
        }
        // Иначе обновить attempts и продолжить
    }
    
    // Создать или обновить задачу...
    tx.commit().await?;
    Ok(task_id)
}
```

---

## 📊 Ключевые метрики

```
# Основные счётчики
worker_jobs_processed_total{status="completed|failed|timeout"}
worker_llm_requests_total{provider="openai|local", status="success|error"}

# Время выполнения  
worker_job_duration_seconds{status}
worker_llm_latency_seconds{provider}

# Использование ресурсов
worker_llm_tokens_total{provider, type="prompt|completion"}
worker_llm_cost_usd_total{provider}

# Очереди
worker_queue_lag_seconds{stream}
worker_queue_messages_pending{stream}

# База данных
worker_db_connections_active
worker_db_query_duration_seconds{operation}

# Системные
worker_memory_usage_bytes
worker_cpu_usage_percent
```

В каталоге /docs описан backlog с задачами, когда приступаешь к задаче - обновляй статус в backlog, когда заканчиваешь задачу - обновляй статус в backlog.
После каждой сессии - пиши в docs/summary-<Описание работы>.md что сделано, что не сделано, какие проблемы возникли.

*Этот документ служит единым источником истины для разработки API Worker и должен обновляться при изменениях в архитектуре или требованиях.*

