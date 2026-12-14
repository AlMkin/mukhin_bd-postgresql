BEGIN;

SET LOCAL search_path TO rental, public;

INSERT INTO branches (branch_name, address) VALUES
    ('Центральный', 'Пермь, ул. Ленина, 24'),
    ('Парк Горького', 'Пермь, ул. Сибирская, 49'),
    ('Эспланада', 'Пермь, ул. Петропавловская, 51'),
    ('Камская набережная', 'Пермь, ул. Монастырская, 2');

INSERT INTO equipment_categories (category_name) VALUES
    ('Велоспорт'), ('Зимний спорт'), ('Туризм'), ('Водный спорт');

INSERT INTO equipment_models (category_id, model_name, base_daily_rate_rub) VALUES
    (1, 'Велосипед горный', 900.00),
    (1, 'Велосипед городской', 700.00),
    (2, 'Лыжи беговые', 650.00),
    (2, 'Коньки фигурные', 450.00),
    (1, 'Велосипед детский', 500.00),
    (1, 'Велосипед складной', 750.00),
    (2, 'Сноуборд универсальный', 1050.00),
    (2, 'Снегоступы', 550.00),
    (3, 'Палатка двухместная', 800.00),
    (3, 'Палатка четырёхместная', 1250.00),
    (3, 'Рюкзак туристический', 350.00),
    (3, 'Палки треккинговые', 280.00),
    (4, 'SUP-доска прогулочная', 1150.00),
    (4, 'Каяк одноместный', 1300.00),
    (4, 'Жилет спасательный', 250.00),
    (4, 'Гермомешок', 200.00);

INSERT INTO customers (full_name, email, phone, registered_on)
SELECT
    format('Клиент %s', n),
    format('client%s@example.test', n),
    CASE WHEN n % 5 <> 0 THEN '+7900' || lpad(n::text, 7, '0') END,
    DATE '2021-12-01' + n % 365
FROM generate_series(1, 20000) AS g(n)
ORDER BY n;

INSERT INTO equipment_units (model_id, inventory_code)
SELECT
    CASE
        WHEN slot < 84 THEN 1
        WHEN slot < 154 THEN 2
        WHEN slot < 212 THEN 3
        WHEN slot < 255 THEN 4
        ELSE 5 + slot % 12
    END,
    'СП-' || lpad(n::text, 5, '0')
FROM generate_series(1, 3600) AS g(n)
CROSS JOIN LATERAL (SELECT (n - 1) % 600 AS slot) AS s
ORDER BY n;

INSERT INTO rental_orders (customer_id, branch_id, ordered_at, starts_on, due_on, status)
SELECT
    1 + (n * 37 + day_no * 13) % 20000,
    1 + (n + day_no * 3) % 4,
    (DATE '2023-01-01' + day_no - n % 4) + TIME '09:00' + slot * INTERVAL '2 minutes',
    DATE '2023-01-01' + day_no,
    DATE '2023-01-01' + day_no + 1 + (n * 7 + day_no) % 5,
    CASE
        WHEN (n + day_no) % 17 = 0 THEN 'cancelled'
        WHEN day_no >= 1196 AND n % 3 = 0 THEN 'active'
        WHEN day_no >= 1196 THEN 'booked'
        ELSE 'completed'
    END
FROM generate_series(1, 240000) AS g(n)
CROSS JOIN LATERAL (SELECT (n - 1) / 200 AS day_no, (n - 1) % 200 AS slot) AS s
ORDER BY n;

INSERT INTO rental_items (order_id, unit_id, daily_rate_rub)
SELECT
    o.order_id,
    u.unit_id,
    round(m.base_daily_rate_rub * (100 - (o.order_id + line_no * 3) % 13) / 100, 2)
FROM rental_orders AS o
CROSS JOIN LATERAL generate_series(
    1, CASE WHEN o.order_id % 4 = 0 THEN 3 ELSE 2 END
) AS item(line_no)
CROSS JOIN LATERAL (
    SELECT (o.order_id - 1) / 200 AS day_no, (o.order_id - 1) % 200 AS slot
) AS s
JOIN equipment_units AS u
    ON u.unit_id = 1 + (day_no % 6) * 600 + (slot * 3 + line_no - 1 + day_no * 7) % 600
JOIN equipment_models AS m ON m.model_id = u.model_id
ORDER BY o.order_id, u.unit_id;

WITH charges AS (
    SELECT i.order_id, SUM(i.daily_rate_rub * (o.due_on - o.starts_on)) AS charged_rub
    FROM rental_items AS i
    JOIN rental_orders AS o USING (order_id)
    GROUP BY i.order_id
), payment_schedule AS (
    SELECT
        o.order_id,
        o.ordered_at + INTERVAL '1 hour' AS first_attempt_at,
        c.charged_rub,
        CASE
            WHEN o.status IN ('booked', 'active') THEN 'pending'
            WHEN o.order_id % 11 = 0 THEN 'failed'
            ELSE 'paid'
        END AS first_status,
        o.status = 'completed' AND o.order_id % 11 <> 0
            AND o.order_id % 13 <> 0 AND o.order_id % 7 = 0 AS split_paid,
        o.status = 'completed' AND o.order_id % 11 <> 0
            AND o.order_id % 13 = 0 AS partial_paid
    FROM rental_orders AS o
    JOIN charges AS c USING (order_id)
    WHERE o.status <> 'cancelled' AND o.order_id % 19 <> 0
)
INSERT INTO payments (order_id, operation_code, attempted_at, paid_at, amount_rub, method, status)
SELECT
    order_id,
    format('ОП-%s-1', order_id),
    first_attempt_at,
    CASE WHEN first_status = 'paid' THEN first_attempt_at + INTERVAL '1 minute' END,
    CASE WHEN split_paid OR partial_paid THEN round(charged_rub * 0.35, 2) ELSE charged_rub END,
    CASE order_id % 3 WHEN 0 THEN 'cash' WHEN 1 THEN 'card' ELSE 'online' END,
    first_status
FROM payment_schedule
UNION ALL
SELECT
    order_id,
    format('ОП-%s-2', order_id),
    first_attempt_at + INTERVAL '1 day',
    first_attempt_at + INTERVAL '1 day 1 minute',
    charged_rub - round(charged_rub * 0.35, 2),
    'card',
    'paid'
FROM payment_schedule
WHERE split_paid;

COMMIT;

VACUUM (ANALYZE) rental.customers;
VACUUM (ANALYZE) rental.branches;
VACUUM (ANALYZE) rental.equipment_categories;
VACUUM (ANALYZE) rental.equipment_models;
VACUUM (ANALYZE) rental.equipment_units;
VACUUM (ANALYZE) rental.rental_orders;
VACUUM (ANALYZE) rental.rental_items;
VACUUM (ANALYZE) rental.payments;
