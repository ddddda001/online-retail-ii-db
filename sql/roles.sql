BEGIN;

DO $$
DECLARE
    group_role name;
BEGIN
    FOREACH group_role IN ARRAY ARRAY[
        'retail_analyst'::name, 'sales_operator'::name, 'sales_manager'::name, 'db_admin'::name
    ]
    LOOP
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = group_role) THEN
            EXECUTE format(
                'CREATE ROLE %I NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS',
                group_role
            );
        ELSIF EXISTS (
            SELECT FROM pg_roles
            WHERE rolname = group_role
              AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)
        ) THEN
            RAISE EXCEPTION 'Групповая роль % уже существует с несовместимыми атрибутами', group_role;
        END IF;
    END LOOP;
END;
$$;

REVOKE ALL ON SCHEMA retail FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA retail FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA retail FROM PUBLIC;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA retail FROM PUBLIC;

GRANT USAGE ON SCHEMA retail TO retail_analyst, sales_operator, sales_manager, db_admin;

GRANT SELECT ON retail.countries, retail.product_categories, retail.products
    TO retail_analyst, sales_operator, sales_manager, db_admin;

GRANT SELECT ON retail.customers_anonymized, retail.invoices_anonymized,
    retail.sales_fact_anonymized, retail.returns_anonymized, retail.customer_analytics
    TO retail_analyst, sales_manager, db_admin;
GRANT SELECT (invoice_no, stock_code, quantity, unit_price, line_total)
    ON retail.invoice_items TO retail_analyst;

GRANT SELECT (customer_id, country_id, registration_date) ON retail.customers
    TO sales_operator, sales_manager;
GRANT INSERT (customer_id, country_id, registration_date) ON retail.customers
    TO sales_operator;
GRANT UPDATE (country_id, registration_date) ON retail.customers
    TO sales_operator, sales_manager;

GRANT SELECT ON retail.invoices, retail.invoice_items, retail.returns
    TO sales_operator, sales_manager;
GRANT INSERT (invoice_no, customer_id, invoice_date, country_id, invoice_status)
    ON retail.invoices TO sales_operator;
GRANT UPDATE (customer_id, invoice_date, country_id, invoice_status)
    ON retail.invoices TO sales_operator, sales_manager;
GRANT INSERT (invoice_no, stock_code, quantity, unit_price)
    ON retail.invoice_items TO sales_operator;
GRANT UPDATE (stock_code, quantity, unit_price) ON retail.invoice_items TO sales_operator;
GRANT UPDATE (return_reason) ON retail.returns TO sales_operator;

GRANT SELECT ON retail.sales_fact TO sales_manager;
GRANT INSERT (stock_code, product_name, category_id, unit_price, is_active)
    ON retail.products TO sales_manager;
GRANT UPDATE (product_name, category_id, unit_price, is_active)
    ON retail.products TO sales_manager;

GRANT SELECT, INSERT, UPDATE, DELETE ON retail.countries, retail.product_categories,
    retail.customers, retail.products, retail.invoices, retail.invoice_items TO db_admin;
GRANT SELECT ON retail.sales_fact, retail.returns, retail.audit_log TO db_admin;
GRANT UPDATE (return_reason) ON retail.returns TO db_admin;
GRANT MAINTAIN ON ALL TABLES IN SCHEMA retail TO db_admin;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA retail TO db_admin;

GRANT EXECUTE ON FUNCTION retail.customer_return_risk(integer) TO sales_manager, db_admin;
-- Invoker rights let the manager compute risk without exposing the customer contacts.
GRANT pg_read_all_stats TO db_admin WITH INHERIT TRUE, SET FALSE;

COMMIT;
