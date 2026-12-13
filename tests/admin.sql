\set ON_ERROR_STOP on
\echo 'Права ролей, валидация, синхронизация и аудит'
BEGIN;

INSERT INTO retail.products (stock_code, product_name, unit_price)
VALUES ('__ADMIN_TEST_SKU', 'Тестовый товар', 2.0000);

SET LOCAL ROLE sales_operator;

INSERT INTO retail.customers (customer_id)
VALUES (2147483645), (2147483646), (2147483647);

INSERT INTO retail.invoices (invoice_no, customer_id, invoice_date, invoice_status)
VALUES ('__ADMIN_TEST_SALE', 2147483645, '2025-01-02 12:00+00', 'PENDING'),
       ('__ADMIN_TEST_RETURN', 2147483645, '2026-01-04 12:00+00', 'CANCELLED');

INSERT INTO retail.invoice_items (invoice_no, stock_code, quantity, unit_price)
VALUES ('__ADMIN_TEST_SALE', '__ADMIN_TEST_SKU', 20, 2.1250),
       ('__ADMIN_TEST_RETURN', '__ADMIN_TEST_SKU', -1, 0);

UPDATE retail.returns SET return_reason = 'Тестовая причина'
WHERE invoice_no = '__ADMIN_TEST_RETURN';

DO $$
BEGIN
    BEGIN
        INSERT INTO retail.invoice_items (invoice_no, stock_code, quantity, unit_price)
        VALUES ('__ADMIN_TEST_RETURN', '__ADMIN_TEST_SKU', -1, 2.0000);
        RAISE EXCEPTION 'Денежный возврат без покупок за прошлый год был принят';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO retail.invoice_items (invoice_no, stock_code, quantity, unit_price)
        VALUES ('__ADMIN_TEST_RETURN', '__ADMIN_TEST_SKU', 1, 2.0000);
        RAISE EXCEPTION 'Положительное количество для CANCELLED было принято';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO retail.invoice_items (invoice_no, stock_code, quantity, unit_price)
        VALUES ('__ADMIN_TEST_SALE', '__ADMIN_TEST_SKU', 0, 2.0000);
        RAISE EXCEPTION 'Нулевое количество было принято';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO retail.invoice_items (invoice_no, stock_code, quantity, unit_price)
        VALUES ('__ADMIN_TEST_SALE', '__ADMIN_TEST_SKU', 1, 'NaN');
        RAISE EXCEPTION 'Цена NaN была принята';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE retail.invoices
        SET invoice_status = 'CANCELLED' WHERE invoice_no = '__ADMIN_TEST_SALE';
        RAISE EXCEPTION 'Ручная позиция с положительным количеством была переведена в CANCELLED';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        DELETE FROM retail.invoice_items WHERE invoice_no = '__ADMIN_TEST_SALE';
        RAISE EXCEPTION 'Оператор удалил позицию';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        UPDATE retail.returns SET quantity = 77 WHERE invoice_no = '__ADMIN_TEST_RETURN';
        RAISE EXCEPTION 'Оператор изменил производное количество возврата';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM email FROM retail.customers WHERE customer_id = 2147483645;
        RAISE EXCEPTION 'Оператор прочитал поле с контактом';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;

SET LOCAL ROLE db_admin;
DO $$
BEGIN
    IF EXISTS (SELECT FROM retail.sales_fact WHERE invoice_no = '__ADMIN_TEST_SALE') THEN
        RAISE EXCEPTION 'Ожидающий счет попал в факты продаж';
    END IF;
    BEGIN
        UPDATE retail.audit_log SET changed_by = 'db_admin' WHERE false;
        RAISE EXCEPTION 'Учебная роль администратора получила возможность исправить историю аудита';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        INSERT INTO retail.invoice_items
            (invoice_no, stock_code, quantity, unit_price, source_sheet, source_row)
        VALUES ('__ADMIN_TEST_SALE', '__ADMIN_TEST_SKU', -1, -2, 'Строка для проверки', 2);
        RAISE EXCEPTION 'Ручная запись получила признаки исторического импорта';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END;
$$;

SET LOCAL ROLE sales_operator;
UPDATE retail.invoices
SET invoice_status = 'COMPLETED', invoice_date = '2025-01-03 12:00+00'
WHERE invoice_no = '__ADMIN_TEST_SALE';

UPDATE retail.invoice_items SET unit_price = 21.2500 WHERE invoice_no = '__ADMIN_TEST_RETURN';
DO $$
BEGIN
    BEGIN
        INSERT INTO retail.invoice_items (invoice_no, stock_code, quantity, unit_price)
        VALUES ('__ADMIN_TEST_RETURN', '__ADMIN_TEST_SKU', -1, 21.2501);
        RAISE EXCEPTION 'Вставлен возврат на сумму выше 50%% прошлогодних покупок';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE retail.invoice_items SET unit_price = 21.2501 WHERE invoice_no = '__ADMIN_TEST_RETURN';
        RAISE EXCEPTION 'Правка возврата на сумму выше 50%% прошлогодних покупок была принята';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE retail.invoices SET customer_id = 2147483647 WHERE invoice_no = '__ADMIN_TEST_RETURN';
        RAISE EXCEPTION 'Переназначен денежный возврат клиенту без истории';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE retail.invoices SET invoice_date = '2027-01-04 12:00+00'
        WHERE invoice_no = '__ADMIN_TEST_RETURN';
        RAISE EXCEPTION 'Денежный возврат перенесён на дату без покупок за прошлый год';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END;
$$;

SET LOCAL ROLE sales_manager;
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT FROM retail.sales_fact
        WHERE invoice_no = '__ADMIN_TEST_SALE' AND total_amount = 42.5000
          AND sale_date = '2025-01-03 12:00+00'
    ) THEN
        RAISE EXCEPTION 'Перевод счета в COMPLETED не создал правильный факт';
    END IF;
    IF NOT EXISTS (
        SELECT FROM retail.customer_return_risk(2147483645)
        WHERE (sold_units, returned_units, return_ratio, risk_level) = (20, 1, 0.05, 'MEDIUM')
    ) THEN
        RAISE EXCEPTION 'Средний уровень риска рассчитан неверно';
    END IF;
    IF NOT EXISTS (
        SELECT FROM retail.customer_return_risk(2147483646)
        WHERE sold_units = 0 AND returned_units = 0 AND return_ratio IS NULL AND risk_level = 'NO_DATA'
    ) THEN
        RAISE EXCEPTION 'Пустая история обработана неверно';
    END IF;
    IF EXISTS (SELECT FROM retail.customer_return_risk(-1)) THEN
        RAISE EXCEPTION 'По неизвестному клиенту получен результат';
    END IF;
END;
$$;

SET LOCAL ROLE sales_operator;
UPDATE retail.invoice_items SET quantity = -4, unit_price = 0 WHERE invoice_no = '__ADMIN_TEST_RETURN';
UPDATE retail.invoices SET customer_id = 2147483647 WHERE invoice_no = '__ADMIN_TEST_RETURN';

SET LOCAL ROLE sales_manager;
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT FROM retail.returns
        WHERE invoice_no = '__ADMIN_TEST_RETURN' AND customer_id = 2147483647
          AND quantity = 4 AND return_reason = 'Тестовая причина'
    ) THEN
        RAISE EXCEPTION 'При изменении позиции или шапки потерялись данные возврата';
    END IF;
    IF NOT EXISTS (
        SELECT FROM retail.customer_return_risk(2147483647)
        WHERE sold_units = 0 AND returned_units = 4 AND return_ratio IS NULL AND risk_level = 'HIGH'
    ) THEN
        RAISE EXCEPTION 'Возвраты без продаж обработаны неверно';
    END IF;
    IF NOT EXISTS (
        SELECT FROM retail.customer_return_risk(2147483645)
        WHERE (sold_units, returned_units, return_ratio, risk_level) = (20, 0, 0, 'LOW')
    ) THEN
        RAISE EXCEPTION 'После переназначения возврата риск старого клиента остался прежним';
    END IF;
END;
$$;

SET LOCAL ROLE retail_analyst;
SELECT * FROM retail.customers_anonymized LIMIT 1;
SELECT * FROM retail.invoices_anonymized LIMIT 1;
SELECT * FROM retail.returns_anonymized LIMIT 1;
SELECT * FROM retail.sales_fact_anonymized LIMIT 1;
SELECT * FROM retail.customer_analytics LIMIT 1;

DO $$
DECLARE
    protected_table text;
BEGIN
    FOREACH protected_table IN ARRAY ARRAY['customers', 'invoices', 'returns', 'sales_fact', 'audit_log']
    LOOP
        BEGIN
            EXECUTE format('SELECT * FROM retail.%I LIMIT 1', protected_table);
            RAISE EXCEPTION 'Аналитик прочитал защищенную таблицу %', protected_table;
        EXCEPTION WHEN insufficient_privilege THEN NULL;
        END;
    END LOOP;
    BEGIN
        PERFORM source_row FROM retail.invoice_items LIMIT 1;
        RAISE EXCEPTION 'Аналитик прочитал исходную координату строки';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM retail.customer_return_risk(2147483645);
        RAISE EXCEPTION 'Аналитик вызвал функцию по исходному идентификатору';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;

SET LOCAL ROLE db_admin;
DELETE FROM retail.invoice_items WHERE invoice_no IN ('__ADMIN_TEST_SALE', '__ADMIN_TEST_RETURN');
DELETE FROM retail.customers WHERE customer_id = 2147483646;

DO $$
BEGIN
    IF EXISTS (SELECT FROM retail.sales_fact WHERE invoice_no = '__ADMIN_TEST_SALE')
       OR EXISTS (SELECT FROM retail.returns WHERE invoice_no = '__ADMIN_TEST_RETURN') THEN
        RAISE EXCEPTION 'При удалении позиции остались производные строки';
    END IF;

    IF NOT EXISTS (
        SELECT FROM retail.audit_log
        WHERE table_name = 'invoice_items' AND operation = 'INSERT'
          AND new_data->>'invoice_no' = '__ADMIN_TEST_RETURN'
          AND (new_data->>'quantity')::integer = -1 AND old_data IS NULL
          AND changed_by = 'sales_operator' AND session_user_name = session_user
    ) OR NOT EXISTS (
        SELECT FROM retail.audit_log
        WHERE table_name = 'invoice_items' AND operation = 'UPDATE'
          AND new_data->>'invoice_no' = '__ADMIN_TEST_RETURN'
          AND (old_data->>'quantity')::integer = -1 AND (new_data->>'quantity')::integer = -4
          AND changed_by = 'sales_operator' AND session_user_name = session_user
    ) OR NOT EXISTS (
        SELECT FROM retail.audit_log
        WHERE table_name = 'invoice_items' AND operation = 'DELETE'
          AND old_data->>'invoice_no' = '__ADMIN_TEST_RETURN' AND new_data IS NULL
          AND changed_by = 'db_admin' AND session_user_name = session_user
    ) THEN
        RAISE EXCEPTION 'Неверный аудит INSERT, UPDATE или DELETE, роли или JSONB';
    END IF;

    IF NOT EXISTS (
        SELECT FROM retail.audit_log
        WHERE table_name = 'sales_fact' AND operation = 'INSERT'
          AND new_data->>'invoice_no' = '__ADMIN_TEST_SALE' AND changed_by = 'sales_operator'
    ) OR NOT EXISTS (
        SELECT FROM retail.audit_log
        WHERE table_name = 'returns' AND operation = 'DELETE'
          AND old_data->>'invoice_no' = '__ADMIN_TEST_RETURN' AND changed_by = 'db_admin'
    ) THEN
        RAISE EXCEPTION 'Не зафиксированы события синхронизации/каскада';
    END IF;

    IF NOT EXISTS (
        SELECT FROM retail.audit_log
        WHERE table_name = 'returns' AND operation = 'UPDATE'
          AND new_data->>'invoice_no' = '__ADMIN_TEST_RETURN'
          AND (new_data->>'return_reason_changed')::boolean
          AND NOT (old_data ? 'return_reason' OR new_data ? 'return_reason')
    ) OR NOT EXISTS (
        SELECT FROM retail.audit_log
        WHERE table_name = 'customers' AND operation = 'DELETE' AND record_id = '2147483646'
          AND NOT (old_data ? 'customer_name' OR old_data ? 'email')
    ) THEN
        RAISE EXCEPTION 'Политика минимизации JSONB журнала нарушена';
    END IF;
END;
$$;

ROLLBACK;
\echo 'Административные проверки прошли. Тестовые строки и журнал откатились.'
