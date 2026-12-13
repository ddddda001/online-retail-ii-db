"""Integration checks of Python access, transaction rollback, and complete CSV."""
import csv
from datetime import datetime
from decimal import Decimal
import os
from pathlib import Path
import subprocess
import sys
import tempfile

import psycopg

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "python"))
from db_access import set_registration


def csv_matches(text, value):
    if value is None:
        return text == ""
    if isinstance(value, Decimal):
        return Decimal(text) == value
    if isinstance(value, datetime):
        return datetime.fromisoformat(text) == value
    return text == str(value)


def main():
    with psycopg.connect(os.getenv("DATABASE_URL", ""), autocommit=True) as conn:
        conn.execute("SET TIME ZONE 'Europe/London'")
        conn.execute("SET ROLE sales_operator")
        customer = conn.execute("SELECT max(customer_id)+1 FROM retail.customers").fetchone()[0]
        try:
            with conn.transaction():
                set_registration(conn, customer, "2012-01-02")
                set_registration(conn, customer, "2012-01-03")
                date = conn.execute("SELECT registration_date FROM retail.customers WHERE customer_id=%s",
                                    (customer,)).fetchone()[0]
                assert date.isoformat() == "2012-01-03"
                set_registration(conn, -1, "2012-01-02")
        except psycopg.errors.CheckViolation:
            pass
        else:
            raise AssertionError("Требовался отказ CHECK")
        assert conn.execute("SELECT 1 FROM retail.customers WHERE customer_id=%s", (customer,)).fetchone() is None
        print("PASS: operator insert, upsert, parameterized read and transaction rollback")
        conn.execute("RESET ROLE")
        conn.execute("SET ROLE retail_analyst")
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory, "export.csv")
            env = dict(os.environ, PGOPTIONS="-c role=retail_analyst")
            subprocess.run([sys.executable, str(ROOT/"python/db_access.py"), "export", str(target)],
                           env=env, check=True)
            with target.open(newline="") as stream:
                data = csv.reader(stream)
                cur = conn.execute("SELECT * FROM retail.customer_analytics ORDER BY customer_hash")
                assert next(data) == [c.name for c in cur.description]
                count = 0
                for fields, row in zip(data, cur, strict=True):
                    assert all(csv_matches(t, v) for t,v in zip(fields, row, strict=True)), f"CSV row {count+2}"
                    count += 1
        print(f"PASS: CSV header, all {count} rows and every field match the materialized view")


if __name__ == "__main__":
    main()
