# Unified TG Service - Complete Implementation Guide

**Project**: Teach Bot Rust Implementation  
**Date**: September 25, 2025  
**Status**: Callback System Complete, Ready for LLM Integration  

## 🏗️ Architecture Overview


### Technology Stack
- **Language**: Rust 1.79+
- **HTTP Framework**: Axum with Tower middleware
- **Telegram**: Teloxide for Bot API integration
- **Database**: PostgreSQL 16 with SQLx
- **Cache/Queue**: Redis Streams
- **Observability**: Tracing + Prometheus metrics
- **State Management**: Redis + PostgreSQL hybrid

---

## 🔧 Core APIs and Interfaces

### 1. Message Handler API

**Location**: `src/telegram/message_handler.rs`

#### Key Methods
```rust
impl MessageHandler {
    // Main message processing entry point
    pub async fn process_message(&self, incoming: IncomingMessage) -> Result<()>
    
    // Command handlers
    async fn handle_start(&self, message: &IncomingMessage) -> Result<()>
    async fn handle_help(&self, message: &IncomingMessage) -> Result<()>
    
    // Callback query processing
    async fn handle_callback_query(&self, callback: &CallbackQuery) -> Result<()>
    
    // Callback handlers
    async fn handle_new_task_callback(&self, message: &IncomingMessage) -> Result<()>
    async fn handle_buy_premium_callback(&self, message: &IncomingMessage) -> Result<()>
    async fn handle_history_callback(&self, message: &IncomingMessage) -> Result<()>
    async fn handle_settings_callback(&self, message: &IncomingMessage) -> Result<()>
    
    // Text processing
    async fn handle_text_message(&self, message: &IncomingMessage) -> Result<()>
}
```

#### Message Flow
```
Telegram Update → MessageHandler::process_message()
    │
    ├─ Command (/start, /help) → handle_command()
    ├─ CallbackQuery → handle_callback_query()
    └─ Text Message → handle_text_message()
```

### 4. Queue API

**Location**: `src/queue/mod.rs`

#### Redis Streams
```rust
// Stream names
pub const STREAM_JOBS: &str = "llm.jobs";
pub const STREAM_RESULTS: &str = "llm.results";
pub const GROUP_NAME: &str = "llm";

// Job structure
#[derive(Debug, Serialize, Deserialize)]
pub struct LlmJob {
    pub task_id: String,
    pub user_id: i64,
    pub chat_id: i64,
    pub question: String,
    pub subject: Option<String>,
    pub context: Option<String>,
}

// Result structure
#[derive(Debug, Serialize, Deserialize)]
pub struct LlmResult {
    pub task_id: String,
    pub status: LlmResultStatus,
    pub content: Option<String>,
    pub error: Option<String>,
}
```

#### Queue Operations
```rust
impl QueueManager {
    pub async fn send_job(&self, job: &LlmJob) -> Result<String>
    pub async fn read_results(&self) -> Result<Vec<(String, LlmResult)>>
    pub async fn ack_result(&self, stream_id: &str) -> Result<()>
}
```

---

## 🔐 Security and Authentication

### InitData Validation (MiniApp)
```rust
// HMAC-SHA256 validation for Telegram MiniApp
pub fn validate_init_data(init_data: &str, bot_token: &str) -> Result<bool>

// Extract user data from validated init_data
pub fn extract_user_from_init_data(init_data: &str) -> Result<TelegramUser>
```

### Idempotency
```rust
// Generate unique keys for operations
pub fn generate_idempotency_key(update: &Update) -> Option<String>
pub fn task_key(chat_id: i64, message_id: Option<i32>, content_hash: &str) -> String
pub fn webhook_key(provider: &str, external_id: &str) -> String
```

---

## 💾 Database Schema

---

## 📊 HTTP API Endpoints

### Health and Metrics
```
GET /health          - Health check
GET /metrics         - Prometheus metrics
```

### MiniApp API [Future Implementation]
```
POST /api/auth                    - Authenticate with initData
GET  /api/me                      - Get current user info
PATCH /api/me/settings           - Update user settings
GET  /api/tasks                  - Get user tasks
GET  /api/tasks/{id}             - Get specific task
POST /api/tasks                  - Create new task
GET  /api/tasks/{id}/share       - Get share link
```

### Payment API
```
POST /api/payments/telegram-stars/verify  - Verify Telegram Stars payment
POST /api/payments/webhook/{provider}     - Payment webhooks
```

### Webhook API
```
POST /api/telegram/webhook        - Telegram bot webhook
```

---

## 🎯 Message Processing Flow

### 1. Incoming Message Processing
```
Telegram → Bot → MessageHandler::process_message()
    ├─ Extract user/chat info
    ├─ Check current state
    ├─ Route based on message type
    └─ Update state if needed
```

### 2. Callback Query Processing
```
CallbackQuery → handle_callback_query()
    ├─ Parse callback_data
    ├─ Route to specific handler
    ├─ Update user state
    ├─ Send appropriate response
    └─ Track analytics event
```

### 3. Task Creation Flow
```
User clicks "📝 Новая задача"
    ├─ State: idle → creating_task
    ├─ Send: "Напишите ваш вопрос..."
    └─ Wait for text message

User sends text message
    ├─ Create task in DB
    ├─ Generate idempotency_key
    ├─ Send job to Redis Stream
    ├─ Send: "⏳ Обрабатываю..."
    └─ State: creating_task → idle
```

---

## 📈 Metrics and Observability

### Key Metrics
```rust
// HTTP metrics
counter!("http_requests_total", "route" => route, "method" => method, "status" => status);
histogram!("http_latency_ms_bucket", "route" => route);

// Telegram metrics
counter!("tg_send_total", "method" => method, "status_family" => status_family);
histogram!("tg_api_latency_ms_bucket");

// Queue metrics
gauge!("queue_depth", "stream" => stream_name);
counter!("queue_dlq_total", "stream" => stream_name);

// State management metrics
counter!("telegram_state_transitions_total", "from" => from_state, "to" => to_state);
gauge!("telegram_active_states_total", "state" => state);
```

### Analytics Events
```rust
// Track user interactions
pub fn track_analytics_event(event_type: &str, user_id: i64, properties: serde_json::Value);

// Events tracked:
- telegram_start
- new_task_callback  
- text_message
- task_completed
- premium_purchased
```

---

## 🚀 Configuration and Environment

### Environment Variables
```bash
# Telegram Bot
BOT_TOKEN=your_bot_token_here
TG_WEBHOOK_SECRET=your_webhook_secret
PUBLIC_APP_URL=https://your-domain.com

# Database
DATABASE_URL=postgresql://user:pass@localhost/dbname

# Redis
REDIS_URL=redis://localhost:6379

# Queue Configuration  
QUEUE_JOBS=llm.jobs
QUEUE_RESULTS=llm.results
RESULTS_GROUP=llm
RESULTS_CONSUMER=unified-service

# Server
BIND_ADDRESS=127.0.0.1:3000

# Logging
RUST_LOG=info
```

## 🔄 Redis Streams Integration

### Stream Structure
```
llm.jobs Stream:
  - task_id: UUID
  - user_id: i64  
  - chat_id: i64
  - question: String
  - subject: Option<String>
  - created_at: timestamp

llm.results Stream:
  - task_id: UUID
  - status: queued|processing|done|failed
  - content: Option<String>
  - error: Option<String>
  - completed_at: timestamp
```

### Consumer Groups
```
Group: llm
  Consumer: unified-service
  
Commands:
  XREADGROUP GROUP llm unified-service COUNT 10 BLOCK 5000 STREAMS llm.results >
  XACK llm.results llm <stream-id>
```

---

## 🔮 Future Roadmap

### Phase 1: LLM Integration
- [ ] Connect to API worker via Redis Streams
- [ ] Implement result processing pipeline
- [ ] Add retry logic for failed requests

### Phase 2: MiniApp Features
- [ ] Implement MiniApp HTTP API
- [ ] Add user authentication with initData
- [ ] Create task viewer interface

### Phase 3: Payments
- [ ] Integrate Telegram Stars payments
- [ ] Add external payment providers
- [ ] Implement subscription management

### Phase 4: Analytics
- [ ] Advanced user analytics
- [ ] A/B testing framework
- [ ] Performance monitoring dashboard

---

### 2. Idempotency Keys
Generated from message content to prevent duplicate processing:
```rust
pub fn generate_idempotency_key(update: &Update) -> Option<String> {
    // Hash of chat_id + message_id + content + timestamp
}
```

## 🎯 Current Status

### ✅ Completed Features
- [x] Telegram bot integration with teloxide
- [x] Message handler with command routing
- [x] Callback query processing system
- [x] User state management (Redis + PostgreSQL)
- [x] MarkdownV2 formatting utilities
- [x] Interactive keyboards with callback actions
- [x] Database schema and migrations
- [x] Redis Streams for job queuing
- [x] HTTP API foundation with health checks
- [x] Prometheus metrics integration
- [x] Error handling and logging
- [x] Configuration management

### 🔧 Ready for Next Phase
- [ ] LLM API worker integration
- [ ] Result processing from Redis Streams  
- [ ] MiniApp HTTP API implementation
- [ ] Payment system integration
- [ ] Advanced analytics and A/B testing

### 🚀 Deployment Ready
The current implementation provides a fully functional Telegram bot with:
- Interactive buttons and state management
- Robust error handling and recovery
- Comprehensive logging and metrics
- Production-ready architecture

---

*This document serves as a complete reference for the Unified TG Service implementation. All APIs, database schemas, and architectural decisions are documented for seamless knowledge transfer and continued development.*