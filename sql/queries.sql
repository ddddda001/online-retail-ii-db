-- Q1 Топ-5 клиентов по валовой выручке за год до последней продажи и их открытые счета.
WITH report_end AS (
    SELECT max(sale_date) AS last_sale_at
    FROM retail.sales_fact_anonymized
), yearly_sales AS (
    SELECT s.customer_hash,
           sum(s.total_amount) AS total_revenue,
           count(DISTINCT s.invoice_no) AS orders_count
    FROM retail.sales_fact_anonymized s
    CROSS JOIN report_end e
    WHERE s.customer_hash IS NOT NULL
      AND s.sale_date > ((e.last_sale_at AT TIME ZONE 'Europe/London') - interval '1 year')
                         AT TIME ZONE 'Europe/London'
    GROUP BY s.customer_hash
    ORDER BY total_revenue DESC, s.customer_hash
    LIMIT 5
), pending AS (
    SELECT i.customer_hash, count(*) AS pending_invoices
    FROM retail.invoices_anonymized i
    JOIN yearly_sales y USING (customer_hash)
    WHERE i.invoice_status = 'PENDING'
    GROUP BY i.customer_hash
)
SELECT y.customer_hash, y.total_revenue, y.orders_count,
       coalesce(p.pending_invoices, 0) AS pending_invoices
FROM yearly_sales y
LEFT JOIN pending p USING (customer_hash)
ORDER BY y.total_revenue DESC, y.customer_hash;

-- Q2 Товары с выручкой за активный месяц ниже 80 % среднего за их активные месяцы.
WITH monthly_sales AS (
    SELECT stock_code,
           date_trunc('month', sale_date AT TIME ZONE 'Europe/London')::date AS sale_month,
           sum(total_amount) AS monthly_revenue
    FROM retail.sales_fact_anonymized
    GROUP BY stock_code, sale_month
), with_average AS (
    SELECT *, sum(monthly_revenue) OVER (PARTITION BY stock_code) AS sku_total,
           count(*) OVER (PARTITION BY stock_code) AS active_months
    FROM monthly_sales
)
SELECT s.stock_code, p.product_name, s.sale_month, s.monthly_revenue,
       round(s.sku_total / s.active_months, 2) AS avg_revenue,
       round(100 * s.monthly_revenue * s.active_months / nullif(s.sku_total, 0), 2) AS revenue_percent_of_average
FROM with_average s
JOIN retail.products p USING (stock_code)
WHERE s.monthly_revenue * s.active_months < s.sku_total * 0.8
ORDER BY s.monthly_revenue, s.stock_code, s.sale_month;

-- Q3 Валовая выручка и средний чек по стране клиента, указанной в счёте, включая неизвестную страну.
SELECT c.country_name, count(DISTINCT s.invoice_no) AS orders_count,
       sum(s.total_amount) AS total_revenue,
       round(sum(s.total_amount) / count(DISTINCT s.invoice_no), 2) AS average_order_value
FROM retail.sales_fact_anonymized s
LEFT JOIN retail.countries c USING (country_id)
GROUP BY c.country_id, c.country_name
ORDER BY total_revenue DESC, c.country_name;

-- Q4 Месячная валовая выручка и изменение относительно предыдущего календарного месяца.
WITH monthly AS (
    SELECT date_trunc('month', sale_date AT TIME ZONE 'Europe/London')::date AS sale_month,
           sum(total_amount) AS revenue
    FROM retail.sales_fact_anonymized
    GROUP BY sale_month
), calendar AS (
    SELECT generate_series(min(sale_month)::timestamp, max(sale_month)::timestamp,
                           interval '1 month')::date AS sale_month
    FROM monthly
), with_previous AS (
    SELECT c.sale_month, coalesce(m.revenue, 0) AS revenue,
           lag(coalesce(m.revenue, 0)) OVER (ORDER BY c.sale_month) AS prev_month_revenue
    FROM calendar c
    LEFT JOIN monthly m USING (sale_month)
)
SELECT sale_month, revenue, prev_month_revenue,
       round(100 * (revenue - prev_month_revenue) / nullif(prev_month_revenue, 0), 2)
           AS revenue_change_percent
FROM with_previous
ORDER BY sale_month;

-- Q5 Топ-10 SKU по количеству товарных строк возврата; дополнительно показываем число единиц.
WITH counts AS (
    SELECT stock_code, count(*) AS returns_count, sum(quantity) AS returned_quantity
    FROM retail.returns_anonymized
    GROUP BY stock_code
)
SELECT r.stock_code, p.product_name, r.returns_count, r.returned_quantity
FROM counts r
JOIN retail.products p USING (stock_code)
ORDER BY r.returns_count DESC, r.returned_quantity DESC, r.stock_code
LIMIT 10;

-- Q6 RFM: давность покупки, число проведённых счетов и валовая выручка по клиентам из витрины.
WITH report_end AS (
    SELECT (max(sale_date) AT TIME ZONE 'Europe/London')::date AS last_sale_day
    FROM retail.sales_fact_anonymized
), rfm AS (
    SELECT c.customer_hash, c.last_purchase_date,
           e.last_sale_day - (c.last_purchase_date AT TIME ZONE 'Europe/London')::date
               AS recency_days,
           c.total_orders AS frequency,
           c.total_revenue AS monetary
    FROM retail.customer_analytics c
    CROSS JOIN report_end e
    WHERE c.total_orders > 0
)
SELECT *,
       CASE
           WHEN recency_days <= 90 AND monetary >= 10000 AND frequency >= 10 THEN 'CHAMPION'
           WHEN recency_days <= 180 AND monetary >= 5000 AND frequency >= 5 THEN 'LOYAL'
           WHEN recency_days <= 180 AND monetary >= 1000 THEN 'POTENTIAL'
           ELSE 'AT_RISK'
       END AS rfm_segment
FROM rfm
ORDER BY monetary DESC, customer_hash;

-- Q7 Когорты по месяцу первой покупки: активные покупатели и выручка по месяцам.
WITH activity AS (
    SELECT customer_hash,
           date_trunc('month', sale_date AT TIME ZONE 'Europe/London')::date AS activity_month,
           sum(total_amount) AS revenue
    FROM retail.sales_fact_anonymized
    WHERE customer_hash IS NOT NULL
    GROUP BY customer_hash, activity_month
), cohorts AS (
    SELECT *, min(activity_month) OVER (PARTITION BY customer_hash) AS cohort_month
    FROM activity
)
SELECT cohort_month, activity_month,
       count(*) AS active_customers,
       sum(revenue) AS total_revenue
FROM cohorts
GROUP BY cohort_month, activity_month
ORDER BY cohort_month, activity_month;
