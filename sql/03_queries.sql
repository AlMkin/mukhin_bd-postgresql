SET search_path TO rental, public;

-- 1. Пять моделей с наибольшим числом дней завершённого проката.
-- В выборку входят заказы, начавшиеся с 2 по 8 февраля 2026 года.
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

-- 2. Реестр оплаты заказов с началом проката 2 февраля 2026 года.
-- Позиции и платежи агрегируются по заказу независимо друг от друга.
WITH orders_for_day AS (
    SELECT order_id, customer_id, branch_id, starts_on, due_on
    FROM rental_orders
    WHERE starts_on = DATE '2026-02-02' AND status <> 'cancelled'
), charges AS (
    SELECT i.order_id, SUM((o.due_on - o.starts_on) * i.daily_rate_rub) AS accrued_rub
    FROM orders_for_day AS o
    INNER JOIN rental_items AS i ON i.order_id = o.order_id
    GROUP BY i.order_id
), payment_totals AS (
    SELECT p.order_id, SUM(p.amount_rub) FILTER (WHERE p.status = 'paid') AS paid_rub
    FROM orders_for_day AS o
    INNER JOIN payments AS p ON p.order_id = o.order_id
    GROUP BY p.order_id
)
SELECT
    o.order_id,
    o.starts_on,
    c.full_name,
    b.branch_name,
    COALESCE(charges.accrued_rub, 0.00) AS accrued_rub,
    COALESCE(pay.paid_rub, 0.00) AS paid_rub,
    COALESCE(charges.accrued_rub, 0.00) - COALESCE(pay.paid_rub, 0.00) AS balance_rub,
    CASE
        WHEN charges.order_id IS NULL THEN 'Нет позиций'
        WHEN pay.order_id IS NULL THEN 'Без платежей'
        WHEN pay.paid_rub IS NULL THEN 'Нет успешной оплаты'
        WHEN pay.paid_rub < charges.accrued_rub THEN 'Частично оплачен'
        WHEN pay.paid_rub = charges.accrued_rub THEN 'Оплачен'
        ELSE 'Переплата'
    END AS payment_state
FROM orders_for_day AS o
INNER JOIN customers AS c ON c.customer_id = o.customer_id
INNER JOIN branches AS b ON b.branch_id = o.branch_id
LEFT JOIN charges ON charges.order_id = o.order_id
LEFT JOIN payment_totals AS pay ON pay.order_id = o.order_id
ORDER BY o.order_id;

-- 3. Динамика начислений за восемь недель по каждому пункту выдачи.
-- Сетка календаря сохраняет недели без завершённых заказов.
WITH weeks AS (
    SELECT DATE '2026-02-02' + 7 * n AS week_start
    FROM generate_series(0, 7) AS g(n)
), weekly_accrual AS (
    SELECT
        o.branch_id,
        date_trunc('week', o.starts_on::timestamp)::date AS week_start,
        SUM((o.due_on - o.starts_on) * i.daily_rate_rub) AS accrued_rub
    FROM rental_orders AS o
    INNER JOIN rental_items AS i ON i.order_id = o.order_id
    WHERE o.status = 'completed'
      AND o.starts_on >= DATE '2026-02-02'
      AND o.starts_on < DATE '2026-03-30'
    GROUP BY o.branch_id, date_trunc('week', o.starts_on::timestamp)::date
), branch_weeks AS (
    SELECT b.branch_id, b.branch_name, w.week_start,
           COALESCE(a.accrued_rub, 0.00) AS accrued_rub
    FROM branches AS b
    CROSS JOIN weeks AS w
    LEFT JOIN weekly_accrual AS a ON a.branch_id = b.branch_id AND a.week_start = w.week_start
)
SELECT
    branch_name,
    week_start,
    accrued_rub,
    accrued_rub - LAG(accrued_rub) OVER branch_history AS change_rub,
    SUM(accrued_rub) OVER (
        branch_history ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS cumulative_rub
FROM branch_weeks
WINDOW branch_history AS (PARTITION BY branch_id ORDER BY week_start)
ORDER BY branch_id, week_start;
