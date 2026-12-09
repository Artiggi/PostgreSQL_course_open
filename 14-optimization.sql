-- =====================================================
-- Пара 13: Углублённая оптимизация запросов
-- Демонстрационные запросы
-- =====================================================
select 1;
-- =====================================================
-- 1. СТАТИСТИКА В POSTGRESQL
-- =====================================================

-- Просмотр статистики по таблице
SELECT
    relname AS table_name,
    n_live_tup AS live_rows,
    n_dead_tup AS dead_rows,
    last_analyze,
    last_autoanalyze
FROM pg_stat_user_tables
WHERE schemaname = 'bookings';

-- Детальная статистика по колонкам (реальные колонки flights)
SELECT
    attname AS column_name,
    n_distinct,
    most_common_vals,
    most_common_freqs,
    correlation
FROM pg_stats
WHERE tablename = 'flights'
  AND attname IN ('status', 'route_no', 'scheduled_departure');

-- =====================================================
-- 2. ANALYZE — ОБНОВЛЕНИЕ СТАТИСТИКИ
-- =====================================================

-- Обновление статистики для таблицы
ANALYZE flights;

-- Проверка времени последнего анализа
SELECT
    relname,
    last_analyze,
    last_autoanalyze,
    analyze_count,
    autoanalyze_count
FROM pg_stat_user_tables
WHERE relname = 'flights';

-- =====================================================
-- 3. ИЗМЕНЕНИЕ ТОЧНОСТИ СТАТИСТИКИ
-- =====================================================

-- Текущее значение
SHOW default_statistics_target;

-- Увеличение для конкретной колонки (status — реальная колонка flights)
ALTER TABLE flights
ALTER COLUMN status SET STATISTICS 500;

-- Обновить статистику
ANALYZE flights (status);

-- Проверить гистограмму
SELECT
    attname,
    array_length(histogram_bounds, 1) AS histogram_buckets
FROM pg_stats
WHERE tablename = 'flights'
  AND attname = 'status';

-- =====================================================
-- 4. SELECTIVITY — ДЕМОНСТРАЦИЯ
-- =====================================================

-- Подсчёт общего количества строк
SELECT count(*) AS total_rows FROM flights;

-- Селективность разных условий (используем routes для departure_airport)
SELECT
    'flight_id = 1' AS condition,
    count(*)::float / (SELECT count(*) FROM flights) AS selectivity
FROM flights WHERE flight_id = 1
UNION ALL
SELECT
    'departure_airport = ''SVO'' (routes)',
    count(*)::float / (SELECT count(*) FROM routes)
FROM routes WHERE departure_airport = 'SVO'
UNION ALL
SELECT
    'status = ''Arrived'' (flights)',
    count(*)::float / (SELECT count(*) FROM flights)
FROM flights WHERE status = 'Arrived';

-- =====================================================
-- 5. CARDINALITY — СРАВНЕНИЕ ОЦЕНКИ И РЕАЛЬНОСТИ
-- =====================================================

-- Запрос с оценкой кардинальности
EXPLAIN
SELECT * FROM flights WHERE status = 'Cancelled';


EXPLAIN ANALYZE
SELECT * FROM flights WHERE status = 'Cancelled';

-- Сравнение: rows=X (estimate) vs actual rows=Y
-- Большое расхождение = плохая статистика

-- =====================================================
-- 6. NESTED LOOP JOIN
-- =====================================================

-- Nested Loop используется для маленьких результатов
EXPLAIN ANALYZE
SELECT t.*, a.city
FROM timetable t
JOIN airports a ON t.departure_airport = a.airport_code
WHERE t.flight_id = 1;

-- Nested Loop с Index Scan на обеих сторонах
EXPLAIN ANALYZE
SELECT t.route_no, a.city
FROM timetable t
JOIN airports a ON t.departure_airport = a.airport_code
WHERE t.departure_airport = 'SVO'
  AND a.airport_code = 'SVO';

-- =====================================================
-- 7. HASH JOIN
-- =====================================================

-- Hash Join для больших таблиц
EXPLAIN ANALYZE
SELECT t.route_no, a.city
FROM timetable t
JOIN airports a ON t.departure_airport = a.airport_code;

-- Hash Join с фильтром
EXPLAIN ANALYZE
SELECT t.route_no, a.city, count(*)
FROM timetable t
JOIN airports a ON t.departure_airport = a.airport_code
GROUP BY t.route_no, a.city;

-- =====================================================
-- 8. MERGE JOIN
-- =====================================================

-- Отключим другие методы для демонстрации
SET enable_hashjoin = off;
SET enable_nestloop = off;

EXPLAIN ANALYZE
SELECT t.*, a.city
FROM timetable t
JOIN airports a ON t.departure_airport = a.airport_code;

-- Вернём настройки
RESET enable_hashjoin;
RESET enable_nestloop;

-- =====================================================
-- 9. СРАВНЕНИЕ JOIN МЕТОДОВ
-- =====================================================

-- Функция для тестирования
DO $$
DECLARE
    v_start timestamp;
    v_end timestamp;
BEGIN
    -- Nested Loop
    SET enable_hashjoin = off;
    SET enable_mergejoin = off;
    v_start := clock_timestamp();
    PERFORM count(*) FROM timetable t
    JOIN airports a ON t.departure_airport = a.airport_code;
    v_end := clock_timestamp();
    RAISE NOTICE 'Nested Loop: %', v_end - v_start;

    -- Hash Join
    SET enable_hashjoin = on;
    SET enable_nestloop = off;
    SET enable_mergejoin = off;
    v_start := clock_timestamp();
    PERFORM count(*) FROM timetable t
    JOIN airports a ON t.departure_airport = a.airport_code;
    v_end := clock_timestamp();
    RAISE NOTICE 'Hash Join: %', v_end - v_start;

    -- Merge Join
    SET enable_hashjoin = off;
    SET enable_nestloop = off;
    SET enable_mergejoin = on;
    v_start := clock_timestamp();
    PERFORM count(*) FROM timetable t
    JOIN airports a ON t.departure_airport = a.airport_code;
    v_end := clock_timestamp();
    RAISE NOTICE 'Merge Join: %', v_end - v_start;

    -- Сброс
    RESET ALL;
END $$;

-- =====================================================
-- 10. WORK_MEM — ВЛИЯНИЕ НА ПЛАН
-- =====================================================

-- Текущее значение
SHOW work_mem;

-- Запрос с маленьким work_mem
SET work_mem = '64kB';
EXPLAIN ANALYZE
SELECT * FROM flights ORDER BY scheduled_departure;

-- Запрос с большим work_mem
SET work_mem = '256MB';
EXPLAIN ANALYZE
SELECT * FROM flights ORDER BY scheduled_departure;

-- Сброс
RESET work_mem;

-- =====================================================
-- 11. ИНДЕКСЫ ДЛЯ ORDER BY
-- =====================================================

-- Без индекса — сортировка
EXPLAIN ANALYZE
SELECT * FROM flights
ORDER BY scheduled_departure DESC
LIMIT 100;

-- Проверим наличие индекса
SELECT indexname, indexdef
FROM pg_indexes
WHERE tablename = 'flights'
  AND indexdef LIKE '%scheduled_departure%';

-- Создадим индекс если нет
CREATE INDEX IF NOT EXISTS idx_flights_sched_departure
ON flights (scheduled_departure DESC);

-- С индексом — без сортировки
EXPLAIN ANALYZE
SELECT * FROM flights
ORDER BY scheduled_departure DESC
LIMIT 100;

-- =====================================================
-- 12. ИНДЕКСЫ ДЛЯ GROUP BY
-- =====================================================

-- GROUP BY без индекса
EXPLAIN ANALYZE
SELECT status, count(*)
FROM flights
GROUP BY status;

-- GROUP BY с индексом
CREATE INDEX IF NOT EXISTS idx_flights_status ON flights (status);

EXPLAIN ANALYZE
SELECT status, count(*)
FROM flights
GROUP BY status;

-- HashAggregate vs GroupAggregate
SET enable_hashagg = off;
EXPLAIN ANALYZE
SELECT status, count(*)
FROM flights
GROUP BY status;
RESET enable_hashagg;

-- =====================================================
-- 13. COVERING INDEX (INCLUDE)
-- =====================================================

-- Создадим покрывающий индекс на flights (только реальные колонки)
CREATE INDEX idx_flights_covering
ON flights (status)
INCLUDE (route_no, scheduled_departure);

-- Index Only Scan
EXPLAIN ANALYZE
SELECT status, route_no, scheduled_departure
FROM flights
WHERE status = 'Cancelled';

-- Проверка visibility map
SELECT
    relname,
    n_live_tup,
    n_dead_tup
FROM pg_stat_user_tables
WHERE relname = 'flights';

-- VACUUM для обновления visibility map
VACUUM flights;

-- Повторный запрос — должен быть Index Only Scan
EXPLAIN ANALYZE
SELECT status, route_no, scheduled_departure
FROM flights
WHERE status = 'Cancelled';

-- =====================================================
-- 14. N+1 ПРОБЛЕМА — ДЕМОНСТРАЦИЯ
-- =====================================================

-- Плохой подход: отдельные запросы
-- (имитация в SQL через timetable, которая имеет departure_airport)
DO $$
DECLARE
    rec RECORD;
    city TEXT;
BEGIN
    FOR rec IN SELECT flight_id, departure_airport FROM timetable LIMIT 100
    LOOP
        SELECT a.city INTO city
        FROM airports a
        WHERE a.airport_code = rec.departure_airport;
    END LOOP;
END $$;

-- Хороший подход: один JOIN
EXPLAIN ANALYZE
SELECT t.flight_id, a.city
FROM timetable t
JOIN airports a ON t.departure_airport = a.airport_code
LIMIT 100;

-- =====================================================
-- 15. ИЗБЫТОЧНЫЕ ПОДЗАПРОСЫ
-- =====================================================

-- Плохо: коррелированный подзапрос
EXPLAIN ANALYZE
SELECT
    t.flight_id,
    t.route_no,
    (SELECT city FROM airports WHERE airport_code = t.departure_airport) AS dep_city,
    (SELECT city FROM airports WHERE airport_code = t.arrival_airport) AS arr_city
FROM timetable t
LIMIT 1000;

-- Хорошо: JOIN
EXPLAIN ANALYZE
SELECT
    t.flight_id,
    t.route_no,
    dep.city AS dep_city,
    arr.city AS arr_city
FROM timetable t
JOIN airports dep ON t.departure_airport = dep.airport_code
JOIN airports arr ON t.arrival_airport = arr.airport_code
LIMIT 1000;

-- =====================================================
-- 16. OR vs UNION
-- =====================================================

-- OR условие на routes (имеет departure/arrival_airport)
EXPLAIN ANALYZE
SELECT * FROM routes
WHERE departure_airport = 'SVO' OR arrival_airport = 'SVO';

-- Создадим индекс на arrival_airport
CREATE INDEX IF NOT EXISTS idx_routes_arrival ON routes (arrival_airport);

-- UNION с двумя индексами
EXPLAIN ANALYZE
SELECT * FROM routes WHERE departure_airport = 'SVO'
UNION
SELECT * FROM routes WHERE arrival_airport = 'SVO';

-- UNION ALL (если дубликаты допустимы или невозможны)
EXPLAIN ANALYZE
SELECT * FROM routes WHERE departure_airport = 'SVO'
  AND arrival_airport != 'SVO'
UNION ALL
SELECT * FROM routes WHERE arrival_airport = 'SVO';

-- =====================================================
-- 17. ОПТИМИЗАЦИЯ DISTINCT
-- =====================================================

-- DISTINCT
EXPLAIN ANALYZE
SELECT DISTINCT city FROM airports;

-- GROUP BY (часто эффективнее)
EXPLAIN ANALYZE
SELECT city FROM airports GROUP BY city;

-- С подсчётом
EXPLAIN ANALYZE
SELECT city, count(*) FROM airports GROUP BY city;

-- =====================================================
-- 18. LIMIT И TOP-N SORT
-- =====================================================

-- Без LIMIT — полная сортировка (используем segments.price)
EXPLAIN ANALYZE
SELECT * FROM segments
ORDER BY price DESC NULLS LAST;

-- С LIMIT — Top-N Heapsort
EXPLAIN ANALYZE
SELECT * FROM flights
ORDER BY scheduled_departure
LIMIT 10;

-- С индексом — ещё быстрее
EXPLAIN ANALYZE
SELECT * FROM flights
ORDER BY scheduled_departure DESC
LIMIT 10;

-- =====================================================
-- 19. OFFSET — ПРОБЛЕМЫ ПАГИНАЦИИ
-- =====================================================

-- Плохо: OFFSET для глубокой пагинации
EXPLAIN ANALYZE
SELECT * FROM flights
ORDER BY flight_id
OFFSET 30000 LIMIT 10;

-- Keyset Pagination — намного лучше
-- Предположим, последний flight_id на предыдущей странице был 30000
EXPLAIN ANALYZE
SELECT * FROM flights
WHERE flight_id > 30000
ORDER BY flight_id
LIMIT 10;

-- =====================================================
-- 20. МАТЕРИАЛИЗАЦИЯ CTE
-- =====================================================

-- CTE по умолчанию может быть встроен (PostgreSQL 12+)
EXPLAIN ANALYZE
WITH expensive_segments AS (
    SELECT * FROM segments WHERE price > 50000
)
SELECT * FROM expensive_segments WHERE flight_id = 1;

-- Принудительная материализация
EXPLAIN ANALYZE
WITH expensive_segments AS MATERIALIZED (
    SELECT * FROM segments WHERE price > 50000
)
SELECT * FROM expensive_segments WHERE flight_id = 1;

-- Принудительное встраивание
EXPLAIN ANALYZE
WITH expensive_segments AS NOT MATERIALIZED (
    SELECT * FROM segments WHERE price > 50000
)
SELECT * FROM expensive_segments WHERE flight_id = 1;

-- =====================================================
-- 21. EXISTS vs IN
-- =====================================================

-- IN (использует timetable для departure_airport)
EXPLAIN ANALYZE
SELECT * FROM timetable
WHERE departure_airport IN (
    SELECT airport_code FROM airports WHERE city = 'Москва'
);

-- EXISTS
EXPLAIN ANALYZE
SELECT * FROM timetable t
WHERE EXISTS (
    SELECT 1 FROM airports a
    WHERE a.airport_code = t.departure_airport
      AND a.city = 'Москва'
);

-- JOIN (часто лучший вариант)
EXPLAIN ANALYZE
SELECT t.*
FROM timetable t
JOIN airports a ON t.departure_airport = a.airport_code
WHERE a.city = 'Москва';

-- =====================================================
-- 22. КОМПЛЕКСНЫЙ ПРИМЕР ОПТИМИЗАЦИИ
-- =====================================================

-- Исходный медленный запрос
EXPLAIN ANALYZE
SELECT
    t.route_no,
    dep.city AS departure_city,
    arr.city AS arrival_city,
    t.scheduled_departure,
    count(s.ticket_no) AS tickets_sold,
    sum(s.price) AS revenue
FROM timetable t
JOIN airports dep ON t.departure_airport = dep.airport_code
JOIN airports arr ON t.arrival_airport = arr.airport_code
LEFT JOIN segments s ON t.flight_id = s.flight_id
WHERE t.scheduled_departure BETWEEN '2017-08-01' AND '2017-08-07'
  AND dep.city = 'Москва'
GROUP BY t.flight_id, t.route_no, dep.city, arr.city, t.scheduled_departure
ORDER BY revenue DESC NULLS LAST
LIMIT 20;

-- Создадим вспомогательные индексы
CREATE INDEX IF NOT EXISTS idx_airports_city ON airports (city);
CREATE INDEX IF NOT EXISTS idx_segments_flight_id ON segments (flight_id);

-- Повторим запрос
EXPLAIN ANALYZE
SELECT
    t.route_no,
    dep.city AS departure_city,
    arr.city AS arrival_city,
    t.scheduled_departure,
    count(s.ticket_no) AS tickets_sold,
    sum(s.price) AS revenue
FROM timetable t
JOIN airports dep ON t.departure_airport = dep.airport_code
JOIN airports arr ON t.arrival_airport = arr.airport_code
LEFT JOIN segments s ON t.flight_id = s.flight_id
WHERE t.scheduled_departure BETWEEN '2017-08-01' AND '2017-08-07'
  AND dep.city = 'Москва'
GROUP BY t.flight_id, t.route_no, dep.city, arr.city, t.scheduled_departure
ORDER BY revenue DESC NULLS LAST
LIMIT 20;

-- =====================================================
-- 23. МОНИТОРИНГ ПРОИЗВОДИТЕЛЬНОСТИ
-- =====================================================

-- Создание расширения (если есть права)
-- CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

-- Статистика по индексам
SELECT
    schemaname,
    relname AS table_name,
    indexrelname AS index_name,
    idx_scan AS index_scans,
    idx_tup_read,
    idx_tup_fetch
FROM pg_stat_user_indexes
ORDER BY idx_scan DESC
LIMIT 10;

-- Неиспользуемые индексы
SELECT
    schemaname,
    relname AS table_name,
    indexrelname AS index_name,
    pg_size_pretty(pg_relation_size(indexrelid)) AS index_size
FROM pg_stat_user_indexes
WHERE idx_scan = 0
  AND schemaname = 'bookings'
ORDER BY pg_relation_size(indexrelid) DESC;
