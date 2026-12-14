BEGIN;

SET LOCAL search_path TO rental, public;

-- Повторный запуск снова измеряет запрос без оптимизирующего индекса.
DROP INDEX IF EXISTS rental.rental_orders_completed_start_idx;

PREPARE model_demand_week AS
WITH model_demand AS (
    SELECT
        u.model_id,
        COUNT(*) AS rental_lines,
        SUM(o.due_on - o.starts_on) AS rental_days,
        SUM((o.due_on - o.starts_on) * i.daily_rate_rub) AS accrued_rub
    FROM rental_orders AS o
    INNER JOIN rental_items AS i ON i.order_id = o.order_id
    INNER JOIN equipment_units AS u ON u.unit_id = i.unit_id
    WHERE o.status = 'completed'
      AND o.starts_on >= DATE '2026-02-02'
      AND o.starts_on < DATE '2026-02-09'
    GROUP BY u.model_id
)
SELECT m.model_name, d.rental_lines, d.rental_days, d.accrued_rub
FROM model_demand AS d
INNER JOIN equipment_models AS m ON m.model_id = d.model_id
ORDER BY d.rental_days DESC, d.accrued_rub DESC, d.model_id
LIMIT 5;

-- План до создания индекса.
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) EXECUTE model_demand_week;

CREATE INDEX rental_orders_completed_start_idx
    ON rental_orders (starts_on, order_id) INCLUDE (due_on)
    WHERE status = 'completed';

-- Повторный замер того же запроса.
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) EXECUTE model_demand_week;

DEALLOCATE model_demand_week;

-- Для каждого отобранного заказа сначала считаются итоги по его моделям.
PREPARE model_demand_week_per_order AS
WITH model_demand AS (
    SELECT
        demand.model_id,
        SUM(demand.rental_lines)::bigint AS rental_lines,
        SUM(demand.rental_lines * (o.due_on - o.starts_on))::bigint AS rental_days,
        SUM(demand.daily_total_rub * (o.due_on - o.starts_on)) AS accrued_rub
    FROM rental_orders AS o
    INNER JOIN LATERAL (
        SELECT u.model_id, COUNT(*) AS rental_lines,
               SUM(i.daily_rate_rub) AS daily_total_rub
        FROM rental_items AS i
        INNER JOIN equipment_units AS u ON u.unit_id = i.unit_id
        WHERE i.order_id = o.order_id
        GROUP BY u.model_id
    ) AS demand ON true
    WHERE o.status = 'completed'
      AND o.starts_on >= DATE '2026-02-02'
      AND o.starts_on < DATE '2026-02-09'
    GROUP BY demand.model_id
)
SELECT m.model_name, d.rental_lines, d.rental_days, d.accrued_rub
FROM model_demand AS d
INNER JOIN equipment_models AS m ON m.model_id = d.model_id
ORDER BY d.rental_days DESC, d.accrued_rub DESC, d.model_id
LIMIT 5;

-- Замер переписанного запроса с индексом и вывод пяти строк для сверки.
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) EXECUTE model_demand_week_per_order;
EXECUTE model_demand_week_per_order;

DEALLOCATE model_demand_week_per_order;

COMMIT;
