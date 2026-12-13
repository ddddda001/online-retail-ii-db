BEGIN;

CREATE SCHEMA retail;
REVOKE ALL ON SCHEMA retail FROM PUBLIC;

CREATE TABLE retail.countries (
    country_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    country_name varchar(100) NOT NULL UNIQUE CHECK (btrim(country_name) <> ''),
    country_code char(2) UNIQUE CHECK (country_code ~ '^[A-Z]{2}$'),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE retail.product_categories (
    category_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    category_name varchar(100) NOT NULL UNIQUE CHECK (btrim(category_name) <> ''),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE retail.customers (
    customer_id integer PRIMARY KEY CHECK (customer_id > 0),
    customer_name bytea,
    email bytea,
    country_id integer REFERENCES retail.countries,
    registration_date date,
    customer_hash uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE retail.products (
    stock_code varchar(20) PRIMARY KEY CHECK (btrim(stock_code) <> ''),
    product_name varchar(255) CHECK (btrim(product_name) <> ''),
    category_id integer REFERENCES retail.product_categories,
    unit_price numeric(10, 4) NOT NULL CHECK (unit_price >= 0 AND unit_price <> 'NaN'::numeric),
    is_active boolean NOT NULL DEFAULT true,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE retail.invoices (
    invoice_no text PRIMARY KEY CHECK (btrim(invoice_no) <> ''),
    source_invoice_no text NOT NULL DEFAULT '',
    customer_id integer REFERENCES retail.customers,
    invoice_date timestamptz NOT NULL,
    country_id integer REFERENCES retail.countries,
    invoice_status varchar(20) NOT NULL DEFAULT 'PENDING'
        CHECK (invoice_status IN ('COMPLETED', 'CANCELLED', 'PENDING', 'ADJUSTMENT')),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE retail.invoice_items (
    invoice_item_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    invoice_no text NOT NULL REFERENCES retail.invoices,
    stock_code varchar(20) NOT NULL REFERENCES retail.products,
    quantity integer NOT NULL CHECK (quantity <> 0),
    unit_price numeric(10, 4) NOT NULL,
    line_total numeric(21, 4) GENERATED ALWAYS AS (quantity * unit_price) STORED NOT NULL,
    source_sheet text,
    source_row integer,
    source_invoice_date timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (source_sheet, source_row),
    CHECK ((source_sheet IS NULL) = (source_row IS NULL)),
    CHECK (btrim(source_sheet) <> '' AND source_row >= 2)
);

CREATE TABLE retail.returns (
    return_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    invoice_item_id bigint NOT NULL UNIQUE REFERENCES retail.invoice_items ON DELETE CASCADE,
    invoice_no text NOT NULL REFERENCES retail.invoices,
    stock_code varchar(20) NOT NULL REFERENCES retail.products,
    customer_id integer REFERENCES retail.customers,
    return_date timestamptz NOT NULL,
    quantity bigint NOT NULL CHECK (quantity > 0),
    return_reason varchar(255),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE retail.sales_fact (
    sale_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    invoice_item_id bigint NOT NULL UNIQUE REFERENCES retail.invoice_items ON DELETE CASCADE,
    invoice_no text NOT NULL REFERENCES retail.invoices,
    stock_code varchar(20) NOT NULL REFERENCES retail.products,
    customer_id integer REFERENCES retail.customers,
    country_id integer REFERENCES retail.countries,
    sale_date timestamptz NOT NULL,
    quantity integer NOT NULL CHECK (quantity > 0),
    unit_price numeric(10, 4) NOT NULL CHECK (unit_price >= 0 AND unit_price <> 'NaN'::numeric),
    total_amount numeric(21, 4) GENERATED ALWAYS AS (quantity * unit_price) STORED NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE retail.audit_log (
    audit_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    table_name varchar(100) NOT NULL,
    record_id text NOT NULL,
    operation varchar(10) NOT NULL CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE')),
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    changed_by name NOT NULL DEFAULT current_user,
    session_user_name name NOT NULL DEFAULT session_user,
    old_data jsonb,
    new_data jsonb,
    CHECK (
        (operation = 'INSERT' AND old_data IS NULL AND new_data IS NOT NULL)
        OR (operation = 'UPDATE' AND old_data IS NOT NULL AND new_data IS NOT NULL)
        OR (operation = 'DELETE' AND old_data IS NOT NULL AND new_data IS NULL)
    )
);

COMMIT;
