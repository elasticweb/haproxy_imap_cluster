# HAProxy IMAP Queue Manager

Lua-скрипт для организации очереди IMAP-запросов по email-адресам в HAProxy, предназначенный для решения проблем с конфликтами файлов индексов и кешей в кластере Dovecot.

## Проблема

При использовании кластера Dovecot с TCP-балансировкой несколько одновременных подключений к одному почтовому ящику (от разных пользователей или устройств) могут вызывать конфликты:

Повреждение файлов индексов
Конфликты кешей
Потеря данных
Нестабильная работа почтового ящика
Решение

## Скрипт обеспечивает последовательную обработку IMAP-запросов для каждого email-адреса:

Запросы к одному почтовому ящику выполняются строго по очереди
Параллельные подключения к одному email ставятся в очередь
Автоматическое управление блокировками
Защита от зависаний через таймауты

## Установка

1. Копирование скрипта
```
bash
sudo cp imap_queue.lua /etc/haproxy/
sudo chown haproxy:haproxy /etc/haproxy/imap_queue.lua
```
2. Настройка HAProxy

Добавьте в haproxy.cfg:
```
haproxy
global
lua-load /etc/haproxy/imap_queue.lua

defaults
mode tcp
timeout connect 5s
timeout client 30s
timeout server 30s
log global

frontend imap_frontend
bind *:143
bind *:993 ssl crt /etc/ssl/cert.pem

    # Получаем блокировку для email
    tcp-request content lua.acquire_email_lock
    
    # Закрываем соединение если не удалось получить блокировку
    tcp-request content reject if { var(txn.email_lock) -m str "" }
    
    # Освобождаем блокировку при завершении
    tcp-response content lua.release_email_lock
    
    use_backend imap_backend

backend imap_backend
balance first
option tcplog

    # Освобождаем блокировку при ошибках
    on-error lua.release_email_lock_on_error
    
    server dovecot1 192.168.1.10:143 check
    server dovecot2 192.168.1.11:143 check
    server dovecot3 192.168.1.12:143 check
    
``` 

3. Настройка логирования

Убедитесь, что в HAProxy включено логирование:
```
haproxy
global
log 127.0.0.1:514 local0 debug
```

Конфигурация

### Параметры скрипта

В начале файла imap_queue.lua можно настроить:
```
lua
local QUEUE_TIMEOUT = 30     -- Таймаут ожидания в очереди (секунды)
local LOCK_TIMEOUT = 300     -- Таймаут жизни блокировки (секунды)
```
Поддерживаемые IMAP команды

Скрипт обрабатывает следующие команды для извлечения email:
```
LOGIN - аутентификация
SELECT - выбор почтового ящика
EXAMINE - просмотр почтового ящика
CREATE - создание почтового ящика
DELETE - удаление почтового ящика
RENAME - переименование почтового ящика
SUBSCRIBE/UNSUBSCRIBE - подписка
LIST/LSUB - список почтовых ящиков
STATUS - статус почтового ящика
APPEND - добавление сообщения
```