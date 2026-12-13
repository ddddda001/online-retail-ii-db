"""Atomic initial load of the two historical Online Retail II sheets."""
import hashlib
from collections import Counter
from datetime import datetime
from decimal import Decimal
from pathlib import Path

from openpyxl import load_workbook
from psycopg.types.json import Jsonb

ROOT = Path(__file__).resolve().parents[1]
SHEETS = ("Year 2009-2010", "Year 2010-2011")
HEADER = ("Invoice", "StockCode", "Description", "Quantity", "InvoiceDate",
          "Price", "Customer ID", "Country")


def identifier(value):
    if isinstance(value, float) and value.is_integer():
        value = int(value)
    return None if value is None else str(value)


def integer(value):
    number = Decimal(str(value))
    if number != number.to_integral_value():
        raise ValueError(f"нецелое значение {value}")
    return int(number)


def copy_book(cur, stream):
    book = load_workbook(stream, read_only=True, data_only=True)
    counts = Counter()
    amount = Decimal(0)
    try:
        if tuple(book.sheetnames) != SHEETS:
            raise ValueError(f"Неподдерживаемые листы {book.sheetnames}")
        with cur.copy("COPY source_rows FROM STDIN") as copy:
            for index, name in enumerate(SHEETS, start=1):
                rows = book[name].values
                if tuple(next(rows)) != HEADER:
                    raise ValueError(f"Неверный заголовок листа {name}")
                for row_no, row in enumerate(rows, start=2):
                    invoice, sku, description, qty, date, price, buyer, country = row
                    try:
                        qty = integer(qty)
                        price = Decimal(str(price))
                        buyer = integer(buyer) if buyer is not None else None
                        if not invoice or not sku or not qty or not isinstance(date, datetime):
                            raise ValueError("пустой ключ, нулевое количество или неверная дата")
                        if not price.is_finite() or price != price.quantize(Decimal("0.0001")):
                            raise ValueError(f"неподдерживаемая точность цены {price}")
                    except (ArithmeticError, ValueError, TypeError) as exc:
                        raise ValueError(f"{name}!{row_no}: {exc}") from exc
                    copy.write_row((index, row_no, identifier(invoice), identifier(sku),
                                    description, qty, date, price, buyer, country))
                    counts[name] += 1
                    amount += price * qty
    finally:
        book.close()
    return dict(counts), amount


def import_workbook(conn, path):
    with path.open("rb") as stream, conn.transaction(), conn.cursor() as cur:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
        stream.seek(0)
        cur.execute("SELECT pg_advisory_xact_lock(486197113)")
        cur.execute("""CREATE TABLE IF NOT EXISTS retail.import_run (
            singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
            sha256 text NOT NULL, summary jsonb NOT NULL,
            loaded_at timestamptz NOT NULL DEFAULT now())""")
        cur.execute("SELECT sha256, summary FROM retail.import_run")
        previous = cur.fetchone()
        if previous:
            if previous[0] != digest:
                raise ValueError("В этой БД уже загружена другая версия книги. Используйте пустую БД.")
            return {"status": "already_loaded", **previous[1]}
        cur.execute("SELECT EXISTS (SELECT FROM retail.invoice_items) OR EXISTS (SELECT FROM retail.invoices)")
        if cur.fetchone()[0]:
            raise ValueError("Первичная загрузка требует пустых таблиц документов.")
        cur.execute("""CREATE TEMP TABLE source_rows (
            sheet smallint, row_no integer, invoice text, sku text, description text,
            qty integer, local_date timestamp, price numeric, buyer integer, country text
        ) ON COMMIT DROP""")
        counts, raw_amount = copy_book(cur, stream)
        cur.execute((ROOT / "sql/import.sql").read_text())
        cur.execute("""SELECT count(*), sum(qty * price),
            count(*) FILTER (WHERE buyer IS NULL),
            count(*) FILTER (WHERE description IS NULL) FROM kept""")
        kept, kept_amount, no_customer, no_description = cur.fetchone()
        cur.execute("""SELECT (SELECT count(*) FROM retail.invoice_items),
             (SELECT sum(line_total) FROM retail.invoice_items),
             (SELECT count(*) FROM retail.sales_fact), (SELECT sum(total_amount) FROM retail.sales_fact),
             (SELECT count(*) FROM retail.returns),
             (SELECT sum(i.line_total) FROM retail.returns r JOIN retail.invoice_items i USING(invoice_item_id)),
             (SELECT count(*) FROM overlap), (SELECT coalesce(sum(qty*price),0) FROM overlap)""")
        items, db_amount, sales, gross, returns, return_amount, excluded, excluded_amount = cur.fetchone()
        if (kept != items or kept_amount != db_amount or kept + excluded != sum(counts.values())
                or db_amount + excluded_amount != raw_amount):
            raise RuntimeError("Не сошлась сверка количества строк или сумм. Загрузка отменена.")
        summary = dict(sha256=digest, source_rows=counts, source_amount=str(raw_amount),
                       overlap_rows=excluded, overlap_amount=str(excluded_amount), items=items,
                       items_amount=str(db_amount), anonymous_lines=no_customer,
                       missing_description=no_description, sales=sales, gross=str(gross),
                       returns=returns, returns_signed=str(return_amount), other_lines=items-sales-returns)
        cur.execute("INSERT INTO retail.import_run(sha256, summary) VALUES (%s,%s)", (digest, Jsonb(summary)))
        return {"status":"loaded", **summary}
