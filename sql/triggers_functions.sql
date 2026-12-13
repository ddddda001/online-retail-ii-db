BEGIN;

CREATE OR REPLACE FUNCTION retail.customer_return_risk(p_customer_id integer)
RETURNS TABLE (
    sold_units numeric,
    returned_units numeric,
    return_ratio numeric,
    risk_level text
)
LANGUAGE plpgsql
STABLE
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
    RETURN QUERY
    WITH totals AS (
        SELECT
            COALESCE((
                SELECT sum(s.quantity)::numeric
                FROM retail.sales_fact AS s
                WHERE s.customer_id = c.customer_id
            ), 0) AS sold,
            COALESCE((
                SELECT sum(r.quantity)
                FROM retail.returns AS r
                WHERE r.customer_id = c.customer_id
            ), 0) AS returned
        FROM retail.customers AS c
        WHERE c.customer_id = p_customer_id
    )
    SELECT
        sold,
        returned,
        returned / NULLIF(sold, 0),
        CASE
            WHEN sold = 0 AND returned = 0 THEN 'NO_DATA'
            WHEN sold = 0 OR returned * 5 >= sold THEN 'HIGH'
            WHEN returned * 20 >= sold THEN 'MEDIUM'
            ELSE 'LOW'
        END
    FROM totals;
END;
$$;

CREATE OR REPLACE FUNCTION retail.validate_manual_invoice_item(
    p_header retail.invoices,
    p_item retail.invoice_items
)
RETURNS void
LANGUAGE plpgsql
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    return_amount numeric;
    previous_year_sales numeric;
    year_start timestamptz;
    previous_year_start timestamptz;
BEGIN
    IF p_item.source_sheet IS NOT NULL THEN
        RETURN;
    END IF;

    IF (p_header.invoice_status IN ('PENDING', 'COMPLETED') AND p_item.quantity < 0)
       OR (p_header.invoice_status = 'CANCELLED' AND p_item.quantity > 0)
       OR p_header.invoice_status = 'ADJUSTMENT' THEN
        RAISE EXCEPTION 'Количество % несовместимо со статусом счета %',
            p_item.quantity, p_header.invoice_status USING ERRCODE = '23514';
    END IF;

    IF p_header.invoice_status <> 'CANCELLED' OR p_item.unit_price = 0 THEN
        RETURN;
    END IF;

    IF p_header.customer_id IS NULL THEN
        RAISE EXCEPTION 'Денежный возврат требует известного клиента' USING ERRCODE = '23514';
    END IF;
    IF NOT isfinite(p_header.invoice_date) THEN
        RAISE EXCEPTION 'Денежный возврат требует конечной даты счета' USING ERRCODE = '23514';
    END IF;

    year_start := date_trunc('year', p_header.invoice_date, 'Europe/London');
    previous_year_start := ((year_start AT TIME ZONE 'Europe/London') - interval '1 year')
        AT TIME ZONE 'Europe/London';

    SELECT COALESCE(sum(s.total_amount), 0) INTO previous_year_sales
    FROM retail.sales_fact AS s
    WHERE s.customer_id = p_header.customer_id
      AND s.sale_date >= previous_year_start AND s.sale_date < year_start;

    IF previous_year_sales = 0 THEN
        RAISE EXCEPTION 'У клиента % нет положительной суммы покупок за предыдущий календарный год',
            p_header.customer_id USING ERRCODE = '23514';
    END IF;

    return_amount := -p_item.quantity::numeric * p_item.unit_price;
    IF return_amount * 2 > previous_year_sales THEN
        RAISE EXCEPTION 'Сумма позиции возврата % превышает 50%% покупок за прошлый год (%)',
            return_amount, previous_year_sales USING ERRCODE = '23514';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION retail.validate_invoice_item()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    header retail.invoices%ROWTYPE;
    target_invoice_no text;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF (NEW.invoice_item_id, NEW.invoice_no, NEW.source_sheet,
            NEW.source_row, NEW.source_invoice_date)
           IS DISTINCT FROM
           (OLD.invoice_item_id, OLD.invoice_no, OLD.source_sheet,
            OLD.source_row, OLD.source_invoice_date) THEN
            RAISE EXCEPTION 'Идентификаторы и координаты источника позиции счета неизменяемы'
                USING ERRCODE = '23514';
        END IF;
    ELSIF TG_OP = 'INSERT' THEN
        IF NEW.source_sheet IS NOT NULL OR NEW.source_row IS NOT NULL
           OR NEW.source_invoice_date IS NOT NULL THEN
            RAISE EXCEPTION 'Координаты источника резервируются для первоначального импорта'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    target_invoice_no := CASE WHEN TG_OP = 'DELETE' THEN OLD.invoice_no ELSE NEW.invoice_no END;
    -- A row version makes concurrent header/item edits conflict under snapshot isolation too.
    UPDATE retail.invoices AS i
       SET created_at = i.created_at
     WHERE i.invoice_no = target_invoice_no
    RETURNING i.* INTO header;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Счёт % для позиции не найден', target_invoice_no
            USING ERRCODE = '23503';
    END IF;

    IF NEW.quantity IS NULL OR NEW.quantity = 0 THEN
        RAISE EXCEPTION 'Количество в позиции счета должно быть ненулевым'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.unit_price IS NULL OR NEW.unit_price::text IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'Для позиции нужна конечная цена за единицу'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.unit_price < 0 AND (
        NEW.source_sheet IS NULL OR NEW.unit_price IS DISTINCT FROM OLD.unit_price
    ) THEN
        RAISE EXCEPTION 'Цена за единицу не может быть отрицательной'
            USING ERRCODE = '23514';
    END IF;

    PERFORM retail.validate_manual_invoice_item(header, NEW);

    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION retail.sync_invoice_item_projection(
    p_header retail.invoices,
    p_item retail.invoice_items
)
RETURNS void
LANGUAGE plpgsql
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    event_date timestamptz := COALESCE(p_item.source_invoice_date, p_header.invoice_date);
BEGIN
    IF p_header.invoice_status = 'COMPLETED' AND p_item.quantity > 0 AND p_item.unit_price >= 0 THEN
        DELETE FROM retail.returns WHERE invoice_item_id = p_item.invoice_item_id;

        INSERT INTO retail.sales_fact AS s
            (invoice_item_id, invoice_no, stock_code, customer_id, country_id,
             sale_date, quantity, unit_price)
        VALUES
            (p_item.invoice_item_id, p_item.invoice_no, p_item.stock_code,
             p_header.customer_id, p_header.country_id, event_date, p_item.quantity, p_item.unit_price)
        ON CONFLICT (invoice_item_id) DO UPDATE
        SET stock_code = EXCLUDED.stock_code,
            customer_id = EXCLUDED.customer_id,
            country_id = EXCLUDED.country_id,
            sale_date = EXCLUDED.sale_date,
            quantity = EXCLUDED.quantity,
            unit_price = EXCLUDED.unit_price
        WHERE (s.stock_code, s.customer_id, s.country_id, s.sale_date, s.quantity, s.unit_price)
            IS DISTINCT FROM
              (EXCLUDED.stock_code, EXCLUDED.customer_id, EXCLUDED.country_id,
               EXCLUDED.sale_date, EXCLUDED.quantity, EXCLUDED.unit_price);
    ELSIF p_header.invoice_status = 'CANCELLED' AND p_item.quantity < 0 AND p_item.unit_price >= 0 THEN
        DELETE FROM retail.sales_fact WHERE invoice_item_id = p_item.invoice_item_id;

        INSERT INTO retail.returns AS r
            (invoice_item_id, invoice_no, stock_code, customer_id, return_date, quantity)
        VALUES
            (p_item.invoice_item_id, p_item.invoice_no, p_item.stock_code,
             p_header.customer_id, event_date, abs(p_item.quantity::bigint))
        ON CONFLICT (invoice_item_id) DO UPDATE
        SET stock_code = EXCLUDED.stock_code,
            customer_id = EXCLUDED.customer_id,
            return_date = EXCLUDED.return_date,
            quantity = EXCLUDED.quantity
        WHERE (r.stock_code, r.customer_id, r.return_date, r.quantity) IS DISTINCT FROM
              (EXCLUDED.stock_code, EXCLUDED.customer_id, EXCLUDED.return_date, EXCLUDED.quantity);
    ELSE
        DELETE FROM retail.sales_fact WHERE invoice_item_id = p_item.invoice_item_id;
        DELETE FROM retail.returns WHERE invoice_item_id = p_item.invoice_item_id;
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION retail.sync_after_item_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    header retail.invoices%ROWTYPE;
BEGIN
    SELECT i.* INTO STRICT header
    FROM retail.invoices AS i
    WHERE i.invoice_no = NEW.invoice_no;

    PERFORM retail.sync_invoice_item_projection(header, NEW);
    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION retail.sync_after_invoice_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    item retail.invoice_items%ROWTYPE;
BEGIN
    FOR item IN
        SELECT ii.*
        FROM retail.invoice_items AS ii
        WHERE ii.invoice_no = NEW.invoice_no
    LOOP
        PERFORM retail.validate_manual_invoice_item(NEW, item);
        PERFORM retail.sync_invoice_item_projection(NEW, item);
    END LOOP;

    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION retail.audit_row_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    previous_row jsonb;
    current_row jsonb;
    actor name := COALESCE(NULLIF(current_setting('role'), 'none'), session_user::text);
BEGIN
    IF TG_OP <> 'INSERT' THEN
        previous_row := to_jsonb(OLD);
    END IF;
    IF TG_OP <> 'DELETE' THEN
        current_row := to_jsonb(NEW);
    END IF;

    IF TG_TABLE_NAME = 'customers' THEN
        previous_row := previous_row - 'customer_name' - 'email';
        current_row := current_row - 'customer_name' - 'email';
        IF TG_OP = 'UPDATE' THEN
            current_row := current_row || jsonb_build_object(
                'contact_changed',
                (OLD.customer_name, OLD.email) IS DISTINCT FROM (NEW.customer_name, NEW.email)
            );
        END IF;
    ELSIF TG_TABLE_NAME = 'returns' THEN
        previous_row := previous_row - 'return_reason';
        current_row := current_row - 'return_reason';
        IF TG_OP = 'UPDATE' THEN
            current_row := current_row || jsonb_build_object(
                'return_reason_changed', OLD.return_reason IS DISTINCT FROM NEW.return_reason
            );
        END IF;
    END IF;

    INSERT INTO retail.audit_log (
        table_name, record_id, operation, changed_by, session_user_name, old_data, new_data
    )
    VALUES (
        TG_TABLE_NAME, COALESCE(current_row, previous_row)->>TG_ARGV[0],
        TG_OP, actor, session_user, previous_row, current_row
    );

    RETURN NULL;
END;
$$;

CREATE OR REPLACE TRIGGER validate_invoice_item
BEFORE INSERT OR UPDATE OR DELETE ON retail.invoice_items
FOR EACH ROW EXECUTE FUNCTION retail.validate_invoice_item();

CREATE OR REPLACE TRIGGER sync_after_item_change
AFTER INSERT OR UPDATE ON retail.invoice_items
FOR EACH ROW EXECUTE FUNCTION retail.sync_after_item_change();

CREATE OR REPLACE TRIGGER sync_after_invoice_change
AFTER UPDATE OF customer_id, country_id, invoice_date, invoice_status ON retail.invoices
FOR EACH ROW
WHEN ((OLD.customer_id, OLD.country_id, OLD.invoice_date, OLD.invoice_status)
   IS DISTINCT FROM (NEW.customer_id, NEW.country_id, NEW.invoice_date, NEW.invoice_status))
EXECUTE FUNCTION retail.sync_after_invoice_change();

CREATE OR REPLACE TRIGGER audit_customers
AFTER INSERT OR UPDATE OR DELETE ON retail.customers
FOR EACH ROW EXECUTE FUNCTION retail.audit_row_change('customer_id');

CREATE OR REPLACE TRIGGER audit_invoices
AFTER INSERT OR DELETE ON retail.invoices
FOR EACH ROW EXECUTE FUNCTION retail.audit_row_change('invoice_no');

CREATE OR REPLACE TRIGGER audit_invoice_updates
AFTER UPDATE ON retail.invoices
FOR EACH ROW WHEN (OLD.* IS DISTINCT FROM NEW.*)
EXECUTE FUNCTION retail.audit_row_change('invoice_no');

CREATE OR REPLACE TRIGGER audit_invoice_items
AFTER INSERT OR UPDATE OR DELETE ON retail.invoice_items
FOR EACH ROW EXECUTE FUNCTION retail.audit_row_change('invoice_item_id');

CREATE OR REPLACE TRIGGER audit_products
AFTER INSERT OR UPDATE OR DELETE ON retail.products
FOR EACH ROW EXECUTE FUNCTION retail.audit_row_change('stock_code');

CREATE OR REPLACE TRIGGER audit_returns
AFTER INSERT OR UPDATE OR DELETE ON retail.returns
FOR EACH ROW EXECUTE FUNCTION retail.audit_row_change('return_id');

CREATE OR REPLACE TRIGGER audit_sales_fact
AFTER INSERT OR UPDATE OR DELETE ON retail.sales_fact
FOR EACH ROW EXECUTE FUNCTION retail.audit_row_change('sale_id');

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA retail FROM PUBLIC;

COMMIT;
