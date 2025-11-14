-- imap_queue.lua
-- Скрипт для организации очереди IMAP-запросов по email-адресам

local EMAIL_LOCKS = {} -- таблица для хранения мьютексов по email
local QUEUE_TIMEOUT = 3 -- таймаут ожидания в очереди (секунды)
local LOCK_TIMEOUT = 4 -- таймаут блокировки (секунды)

-- Функция для извлечения email из IMAP команды LOGIN
function extract_email(txn)
    local data = txn.req:get()
    if not data then return nil end

    -- Ищем команду LOGIN в данных
    -- Формат: "tag LOGIN username password"
    local tag, command, username, password = string.match(data, "^(%S+)%s+LOGIN%s+(%S+)%s+(%S+)$")
    if command and string.upper(command) == "LOGIN" then
        -- Декодируем username (может быть в формате строки или literal)
        username = string.gsub(username, '^"', '')
        username = string.gsub(username, '"$', '')
        return username
    end

    -- Пробуем найти другие команды, содержащие идентификатор почтового ящика
    local mailbox_cmds = {"SELECT", "EXAMINE", "CREATE", "DELETE", "RENAME", "SUBSCRIBE", "UNSUBSCRIBE", "LIST", "LSUB", "STATUS", "APPEND"}

    for _, cmd in ipairs(mailbox_cmds) do
        local pattern = "^(%S+)%s+" .. cmd .. "%s+(%S+)$"
        local tag, mailbox = string.match(data, pattern)
        if mailbox then
            -- Извлекаем email из имени почтового ящика
            -- Предполагаем формат: INBOX или user@domain
            if string.match(mailbox, "@") then
                mailbox = string.gsub(mailbox, '^"', '')
                mailbox = string.gsub(mailbox, '"$', '')
                return mailbox
            end
        end
    end

    return nil
end

-- Функция для получения блокировки по email
function get_email_lock(txn)
    local email = extract_email(txn)
    if not email then
        core.Debug("Cannot extract email from IMAP command")
        return nil
    end

    core.Debug("Processing IMAP request for email: " .. email)

    -- Создаем мьютекс для email если его нет
    if not EMAIL_LOCKS[email] then
        EMAIL_LOCKS[email] = {lock = false, queue = 0, last_used = os.time()}
    end

    local lock_data = EMAIL_LOCKS[email]
    local start_time = os.time()

    -- Ожидаем освобождения блокировки
    while lock_data.lock do
        if os.time() - start_time > QUEUE_TIMEOUT then
            core.Debug("Queue timeout for email: " .. email)
            return nil
        end

        if os.time() - lock_data.last_used > LOCK_TIMEOUT then
            -- Сбрасываем зависшую блокировку
            lock_data.lock = false
            core.Debug("Reset stuck lock for email: " .. email)
            break
        end

        core.Debug("Waiting in queue for email: " .. email .. ", queue position: " .. lock_data.queue)
        lock_data.queue = lock_data.queue + 1
        core.msleep(100) -- ждем 100ms
        lock_data.queue = lock_data.queue - 1
    end

    -- Захватываем блокировку
    lock_data.lock = true
    lock_data.last_used = os.time()

    core.Debug("Acquired lock for email: " .. email)
    return email
end

-- Функция для освобождения блокировки
function release_email_lock(txn)
    local email = txn:get_var("txn.email_lock")
    if email and EMAIL_LOCKS[email] then
        EMAIL_LOCKS[email].lock = false
        EMAIL_LOCKS[email].last_used = os.time()
        core.Debug("Released lock for email: " .. email)
    end
end

-- Функция очистки старых блокировок
function cleanup_old_locks()
    local current_time = os.time()
    local removed = 0

    for email, lock_data in pairs(EMAIL_LOCKS) do
        if current_time - lock_data.last_used > LOCK_TIMEOUT then
            EMAIL_LOCKS[email] = nil
            removed = removed + 1
        end
    end

    if removed > 0 then
        core.Debug("Cleaned up " .. removed .. " old locks")
    end
end

-- Регистрируем функции в HAProxy
core.register_action("acquire_email_lock", { "tcp-req" }, function(txn)
    cleanup_old_locks()

    local email = get_email_lock(txn)
    if email then
        txn:set_var("txn.email_lock", email)
    else
        txn:set_var("txn.email_lock", "")
        -- Можно закрыть соединение или вернуть ошибку
        -- txn:close()
    end
end)

core.register_action("release_email_lock", { "tcp-res" }, function(txn)
    release_email_lock(txn)
end)

core.register_action("release_email_lock_on_error", { "tcp-res" }, function(txn)
    if txn:get_var("txn.email_lock") ~= "" then
        release_email_lock(txn)
    end
end)

-- Функция для отладки - выводит статистику блокировок
function debug_locks(txn)
    core.Debug("Current locks count: " .. table.getn(EMAIL_LOCKS))
    for email, lock_data in pairs(EMAIL_LOCKS) do
        core.Debug("Email: " .. email .. ", locked: " .. tostring(lock_data.lock) ..
                  ", queue: " .. lock_data.queue .. ", last_used: " ..
                  os.time() - lock_data.last_used .. "s ago")
    end
end

core.register_action("debug_locks", { "tcp-req" }, debug_locks)
