1) Базовый каркас приложения []
2) Подключение к Redis, написание скрипты .py для тестовой генерации сообщений в стрим []
3) Базовый LLM pipeline. Вызов OpenAI API. Подсчёт токенов. Запись usage в PG. Ошибки/ретраи. []
4) Интеграция полноценных метрик. Cost tracking
5) Интеграция с Unified TG Service. DeliveryEvent публикация. Статусы: queued → running → awaiting_send. ACK после фиксации БД. []

