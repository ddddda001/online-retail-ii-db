BEGIN;

-- Идентификатор аналитика — случайный UUID; связь с исходным ID хранится в закрытой таблице.
CREATE VIEW retail.customers_anonymized AS
SELECT customer_hash, country_id, registration_date
FROM retail.customers;

CREATE VIEW retail.invoices_anonymized AS
SELECT i.invoice_no, c.customer_hash, i.invoice_date, i.country_id, i.invoice_status
FROM retail.invoices i
LEFT JOIN retail.customers c ON c.customer_id = i.customer_id
WHERE i.invoice_status <> 'ADJUSTMENT';

CREATE VIEW retail.sales_fact_anonymized AS
SELECT s.invoice_no, s.stock_code, c.customer_hash, s.country_id, s.sale_date,
       s.quantity, s.unit_price, s.total_amount
FROM retail.sales_fact s
LEFT JOIN retail.customers c ON c.customer_id = s.customer_id;

CREATE VIEW retail.returns_anonymized AS
SELECT stock_code, return_date, quantity
FROM retail.returns;

CREATE MATERIALIZED VIEW retail.customer_analytics AS
WITH sales AS (
    SELECT customer_id,
           count(DISTINCT invoice_no) AS total_orders,
           sum(total_amount) AS total_revenue,
           min(sale_date) AS first_purchase_date,
           max(sale_date) AS last_purchase_date,
           count(DISTINCT stock_code) AS unique_products_purchased
    FROM retail.sales_fact
    WHERE customer_id IS NOT NULL
    GROUP BY customer_id
), return_counts AS (
    SELECT customer_id, count(*) AS returned_lines, sum(quantity) AS returned_units
    FROM retail.returns
    WHERE customer_id IS NOT NULL
    GROUP BY customer_id
)
SELECT c.customer_hash, c.country_id,
       coalesce(s.total_orders, 0) AS total_orders,
       coalesce(s.total_revenue, 0) AS total_revenue,
       round(s.total_revenue / nullif(s.total_orders, 0), 2) AS average_order_value,
       s.first_purchase_date, s.last_purchase_date,
       coalesce(s.unique_products_purchased, 0) AS unique_products_purchased,
       coalesce(r.returned_lines, 0) AS returned_lines,
       coalesce(r.returned_units, 0) AS returned_units,
       CASE
           WHEN s.total_revenue >= 10000 THEN 'HIGH_VALUE'
           WHEN s.total_revenue >= 1000 THEN 'MEDIUM_VALUE'
           ELSE 'LOW_VALUE'
       END AS customer_segment
FROM retail.customers c
LEFT JOIN sales s ON s.customer_id = c.customer_id
LEFT JOIN return_counts r ON r.customer_id = c.customer_id
WITH NO DATA;

COMMIT;

-- Первое наполнение после импорта:
-- REFRESH MATERIALIZED VIEW retail.customer_analytics;
-- После первого наполнения и создания уникального индекса customer_hash:
-- REFRESH MATERIALIZED VIEW CONCURRENTLY retail.customer_analytics;
