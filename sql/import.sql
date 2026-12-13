-- Временные таблицы принадлежат одной транзакции импорта.
CREATE TEMP TABLE ranked ON COMMIT DROP AS
SELECT s.*, row_number() OVER (PARTITION BY sheet, invoice, sku, description, qty, local_date,
                                   price, buyer, country ORDER BY row_no) AS occurrence
FROM source_rows s;

-- Для одинаковой позиции с тем же номером вхождения выбираем более ранний лист.
CREATE TEMP TABLE classified ON COMMIT DROP AS
SELECT r.*, row_number() OVER (PARTITION BY invoice, sku, description, qty, local_date,
            price, buyer, country, occurrence ORDER BY sheet) AS sheet_copy
FROM ranked r;
CREATE TEMP TABLE kept ON COMMIT DROP AS SELECT * FROM classified WHERE sheet_copy = 1;
CREATE TEMP TABLE overlap ON COMMIT DROP AS SELECT qty, price FROM classified WHERE sheet_copy > 1;
ANALYZE kept;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM kept GROUP BY invoice
       HAVING count(DISTINCT buyer) + bool_or(buyer IS NULL)::int > 1 OR
              count(DISTINCT country) + bool_or(country IS NULL)::int > 1) THEN
        RAISE EXCEPTION 'Несовместимые клиенты или страны на позициях одного счета';
    END IF;
END $$;

INSERT INTO retail.countries(country_name)
SELECT DISTINCT country FROM kept WHERE country IS NOT NULL ORDER BY country;
INSERT INTO retail.customers(customer_id, country_id)
SELECT DISTINCT ON (k.buyer) k.buyer, c.country_id
FROM kept k LEFT JOIN retail.countries c ON c.country_name = k.country
WHERE k.buyer IS NOT NULL ORDER BY k.buyer, (c.country_id IS NULL), k.local_date DESC, k.sheet DESC, k.row_no DESC;

WITH descriptions AS (
    SELECT DISTINCT ON (sku) sku, btrim(description) AS description FROM kept
    WHERE nullif(btrim(description),'') IS NOT NULL ORDER BY sku, local_date DESC, sheet DESC, row_no DESC
), prices AS (
    SELECT DISTINCT ON (sku) sku, price FROM kept WHERE price >= 0
    ORDER BY sku, local_date DESC, sheet DESC, row_no DESC
)
INSERT INTO retail.products(stock_code, product_name, unit_price)
SELECT k.sku, d.description, p.price FROM (SELECT DISTINCT sku FROM kept) k
LEFT JOIN descriptions d USING (sku) LEFT JOIN prices p USING (sku);

INSERT INTO retail.invoices(invoice_no, source_invoice_no, invoice_status, customer_id, invoice_date, country_id)
SELECT k.invoice, k.invoice, CASE left(k.invoice,1) WHEN 'C' THEN 'CANCELLED'
              WHEN 'A' THEN 'ADJUSTMENT' ELSE 'COMPLETED' END,
       min(k.buyer), min(k.local_date) AT TIME ZONE 'Europe/London', min(c.country_id)
FROM kept k LEFT JOIN retail.countries c ON c.country_name=k.country GROUP BY k.invoice;
INSERT INTO retail.invoice_items(invoice_no, stock_code, quantity, unit_price, source_sheet, source_row, source_invoice_date)
SELECT invoice, sku, qty, price, CASE sheet WHEN 1 THEN 'Year 2009-2010' ELSE 'Year 2010-2011' END,
       row_no, local_date AT TIME ZONE 'Europe/London' FROM kept ORDER BY sheet, row_no;
INSERT INTO retail.sales_fact(invoice_item_id,invoice_no, stock_code, customer_id,country_id,sale_date,quantity,unit_price)
SELECT t.invoice_item_id, t.invoice_no,t.stock_code,i.customer_id,i.country_id,
       coalesce(t.source_invoice_date,i.invoice_date),t.quantity,t.unit_price
FROM retail.invoice_items t JOIN retail.invoices i USING (invoice_no)
WHERE i.invoice_status='COMPLETED' AND t.quantity>0 AND t.unit_price>=0;
INSERT INTO retail.returns(invoice_item_id,invoice_no,stock_code,customer_id,quantity,return_date)
SELECT t.invoice_item_id,t.invoice_no,t.stock_code,i.customer_id,-t.quantity::bigint,
       coalesce(t.source_invoice_date,i.invoice_date)
FROM retail.invoice_items t JOIN retail.invoices i USING(invoice_no)
WHERE i.invoice_status='CANCELLED' AND t.quantity<0 AND t.unit_price>=0;
