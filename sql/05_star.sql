BEGIN;

CREATE SCHEMA rental_mart;

CREATE TABLE rental_mart.dim_date (
    calendar_date date PRIMARY KEY,
    year_no smallint NOT NULL,
    quarter_no smallint NOT NULL CHECK (quarter_no BETWEEN 1 AND 4),
    month_no smallint NOT NULL CHECK (month_no BETWEEN 1 AND 12),
    week_start date NOT NULL,
    iso_weekday smallint NOT NULL CHECK (iso_weekday BETWEEN 1 AND 7)
);

CREATE TABLE rental_mart.dim_customer (
    customer_id bigint PRIMARY KEY,
    full_name text NOT NULL
);

CREATE TABLE rental_mart.dim_branch (
    branch_id integer PRIMARY KEY,
    branch_name text NOT NULL,
    address text NOT NULL
);

CREATE TABLE rental_mart.dim_equipment (
    unit_id integer PRIMARY KEY,
    inventory_code text NOT NULL UNIQUE,
    model_id integer NOT NULL,
    model_name text NOT NULL,
    category_id integer NOT NULL,
    category_name text NOT NULL
);

CREATE TABLE rental_mart.fact_rental (
    order_id bigint NOT NULL,
    unit_id integer NOT NULL REFERENCES rental_mart.dim_equipment (unit_id),
    customer_id bigint NOT NULL REFERENCES rental_mart.dim_customer (customer_id),
    branch_id integer NOT NULL REFERENCES rental_mart.dim_branch (branch_id),
    starts_on date NOT NULL REFERENCES rental_mart.dim_date (calendar_date),
    due_on date NOT NULL REFERENCES rental_mart.dim_date (calendar_date),
    daily_rate_rub numeric(10,2) NOT NULL CHECK (daily_rate_rub BETWEEN 0.01 AND 99999999.99),
    rental_days integer GENERATED ALWAYS AS (due_on - starts_on) STORED,
    accrued_rub numeric GENERATED ALWAYS AS ((due_on - starts_on) * daily_rate_rub) STORED,
    PRIMARY KEY (order_id, unit_id),
    CHECK (starts_on < due_on)
);

INSERT INTO rental_mart.dim_date
SELECT
    d.calendar_date,
    EXTRACT(YEAR FROM d.calendar_date),
    EXTRACT(QUARTER FROM d.calendar_date),
    EXTRACT(MONTH FROM d.calendar_date),
    date_trunc('week', d.calendar_date::timestamp)::date,
    EXTRACT(ISODOW FROM d.calendar_date)
FROM (
    SELECT min(starts_on) AS first_date, max(due_on) AS last_date
    FROM rental.rental_orders
    WHERE status = 'completed'
) AS bounds
CROSS JOIN LATERAL generate_series(0, bounds.last_date - bounds.first_date) AS day_no(n)
CROSS JOIN LATERAL (SELECT bounds.first_date + day_no.n AS calendar_date) AS d;

INSERT INTO rental_mart.dim_customer
SELECT customer_id, full_name FROM rental.customers;

INSERT INTO rental_mart.dim_branch
SELECT branch_id, branch_name, address FROM rental.branches;

INSERT INTO rental_mart.dim_equipment
SELECT u.unit_id, u.inventory_code, m.model_id, m.model_name, c.category_id, c.category_name
FROM rental.equipment_units AS u
JOIN rental.equipment_models AS m USING (model_id)
JOIN rental.equipment_categories AS c USING (category_id);

INSERT INTO rental_mart.fact_rental (
    order_id, unit_id, customer_id, branch_id, starts_on, due_on, daily_rate_rub
)
SELECT o.order_id, i.unit_id, o.customer_id, o.branch_id, o.starts_on, o.due_on, i.daily_rate_rub
FROM rental.rental_items AS i
JOIN rental.rental_orders AS o USING (order_id)
WHERE o.status = 'completed';

COMMIT;

-- Сверка начислений по моделям через витрину за тот же период, что в запросе 1.
SELECT e.model_name, COUNT(*) AS rental_lines,
       SUM(f.rental_days) AS rental_days, SUM(f.accrued_rub) AS accrued_rub
FROM rental_mart.fact_rental AS f
JOIN rental_mart.dim_equipment AS e USING (unit_id)
WHERE f.starts_on >= DATE '2026-02-02' AND f.starts_on < DATE '2026-02-09'
GROUP BY e.model_id, e.model_name
ORDER BY rental_days DESC, accrued_rub DESC, e.model_id
LIMIT 5;
