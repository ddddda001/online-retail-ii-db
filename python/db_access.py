"""CLI for the Online Retail II coursework. Connection follows libpq defaults."""
import argparse
import json
import os
from pathlib import Path

import pandas as pd
import psycopg

from import_workbook import import_workbook


def set_registration(conn, customer_id, date):
    with conn.transaction():
        conn.execute("""INSERT INTO retail.customers(customer_id, registration_date)
            VALUES (%s, %s) ON CONFLICT(customer_id) DO UPDATE
            SET registration_date = EXCLUDED.registration_date""", (customer_id, date))


def main():
    parser = argparse.ArgumentParser(description="Доступ к БД Online Retail II")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("load").add_argument("workbook", type=Path)
    commands.add_parser("customer").add_argument("id", type=int)
    update = commands.add_parser("set-registration")
    update.add_argument("id", type=int)
    update.add_argument("date", help="YYYY-MM-DD")
    commands.add_parser("export").add_argument("csv", type=Path)
    commands.add_parser("check")
    args = parser.parse_args()
    with psycopg.connect(os.getenv("DATABASE_URL", ""), autocommit=True) as conn:
        conn.execute("SET TIME ZONE 'Europe/London'")
        if args.command == "load":
            print(json.dumps(import_workbook(conn, args.workbook), ensure_ascii=False, indent=2))
        elif args.command == "customer":
            result = conn.execute("""SELECT customer_id, country_id, registration_date
                FROM retail.customers WHERE customer_id = %s""", (args.id,)).fetchone()
            print(json.dumps(result, default=str))
        elif args.command == "set-registration":
            set_registration(conn, args.id, args.date)
        elif args.command == "export":
            with conn.execute("SELECT * FROM retail.customer_analytics ORDER BY customer_hash") as cur:
                frame = pd.DataFrame.from_records(cur.fetchall(), columns=[c.name for c in cur.description])
            args.csv.parent.mkdir(parents=True, exist_ok=True)
            frame.to_csv(args.csv, index=False)
            print(f"{len(frame)} строк")
        else:
            cur = conn.execute("""SELECT (SELECT count(*) FROM retail.invoice_items) AS items,
                (SELECT count(*) FROM retail.sales_fact) AS sales,
                (SELECT count(*) FROM retail.returns) AS returns,
                (SELECT count(*) FROM retail.invoices WHERE customer_id IS NULL) AS unknown_customer_invoices,
                (SELECT count(*) FROM retail.products WHERE product_name IS NULL) AS unnamed_products,
                (SELECT count(*) FROM (SELECT source_sheet,source_row FROM retail.invoice_items
                   WHERE source_sheet IS NOT NULL GROUP BY 1,2 HAVING count(*)>1) d) AS duplicate_coordinates""")
            print(json.dumps(dict(zip([c.name for c in cur.description], cur.fetchone())), indent=2))


if __name__ == "__main__":
    try:
        main()
    except (psycopg.Error, ValueError, OSError) as exc:
        raise SystemExit(f"Операция не выполнена: {exc}") from exc
