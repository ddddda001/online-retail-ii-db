-- Для Q1 конец периода определяется по крайней дате, для Q6 нужен тот же ориентир.
CREATE INDEX retail_sales_date ON retail.sales_fact (sale_date);
-- В обычной книге все счета закрыты. Частичный индекс хранит только открытые.
CREATE INDEX retail_pending_customer ON retail.invoices (customer_id) WHERE invoice_status = 'PENDING';
-- Q2 группирует строки в порядке SKU и британского календарного месяца.
CREATE INDEX retail_sales_sku_month ON retail.sales_fact
    (stock_code, (date_trunc('month', sale_date AT TIME ZONE 'Europe/London')::date))
    INCLUDE (total_amount, sale_date);
-- Компактный источник для Q3: страна, уникальные счета и денежные суммы.
CREATE INDEX retail_sales_country_invoice ON retail.sales_fact (country_id, invoice_no) INCLUDE (total_amount);
-- Покрывает количество возвратов и сумму единиц по SKU для Q5.
CREATE INDEX retail_returns_sku ON retail.returns (stock_code) INCLUDE (quantity);
-- История покупок клиента используется в когортах и при расчёте возвратов.
CREATE INDEX retail_sales_customer_date ON retail.sales_fact (customer_id, sale_date) INCLUDE (total_amount, quantity);
CREATE INDEX retail_returns_customer ON retail.returns (customer_id) INCLUDE (quantity);
-- Уникальный ключ позволяет обновлять уже наполненную витрину CONCURRENTLY.
CREATE UNIQUE INDEX retail_customer_analytics_hash ON retail.customer_analytics (customer_hash);
