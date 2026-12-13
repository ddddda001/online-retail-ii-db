"""Recalculate the seven SQL reports from the original XLSX snapshot.

Run after a clean import and materialized-view refresh, using the owner connection:
    python tests/verify_analytics.py /path/to/online_retail_II.xlsx
DATABASE_URL or standard libpq variables select PostgreSQL. Only counts are printed.
"""
import argparse
import os
import re
from collections import Counter, defaultdict
from datetime import date
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path
from zoneinfo import ZoneInfo

import psycopg
from openpyxl import load_workbook


ROOT = Path(__file__).resolve().parents[1]
LONDON = ZoneInfo("Europe/London")


def round_money(value):
    return value.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)


def next_month(month):
    if month.month == 12:
        return date(month.year + 1, 1, 1)
    return date(month.year, month.month + 1, 1)


def workbook_rows(path):
    # Subtract the first sheet's multiset from the second. Repeated positions
    # inside a single sheet remain separate observations.
    first_sheet = Counter()
    book = load_workbook(path, read_only=True, data_only=True)
    try:
        if book.sheetnames != ["Year 2009-2010", "Year 2010-2011"]:
            raise ValueError("Ожидались два годовых листа Online Retail II")
        for sheet_no, sheet in enumerate(book, 1):
            for row_no, row in enumerate(sheet.iter_rows(min_row=2, values_only=True), 2):
                invoice, sku, descr, qty, issued, price, buyer, country = row
                description = None if descr is None else str(descr)
                item = (str(invoice), str(sku), description, int(qty), issued,
                        Decimal(str(price)), buyer, country)
                if sheet_no == 1:
                    first_sheet[item] += 1
                elif first_sheet[item]:
                    first_sheet[item] -= 1
                    continue
                yield (issued, sheet_no, row_no), item
    finally:
        book.close()


def expected_reports(path, aliases):
    names = {}
    buyers = set()
    latest_country = {}
    country_sales = Counter()
    country_orders = defaultdict(set)
    sku_month = defaultdict(dict)
    months = Counter()
    return_lines = Counter()
    return_units = Counter()
    buyer_return_lines = Counter()
    buyer_return_units = Counter()
    buyer_skus = defaultdict(set)
    # Aggregate early: only invoice/timestamp groups are retained for client reports.
    invoice_totals = Counter()
    item_count = sale_count = 0
    gross = Decimal(0)
    last_sale = None
    for position, row in workbook_rows(path):
        invoice, sku, descr, qty, issued, price, buyer, country = row
        item_count += 1
        if buyer is not None:
            buyers.add(buyer)
            if country and (buyer not in latest_country or position > latest_country[buyer][0]):
                latest_country[buyer] = (position, country)
        if descr and descr.strip() and (sku not in names or position > names[sku][0]):
            names[sku] = (position, descr.strip())
        if invoice.startswith("C") and qty < 0 and price >= 0:
            return_lines[sku] += 1
            return_units[sku] -= qty
            if buyer is not None:
                buyer_return_lines[buyer] += 1
                buyer_return_units[buyer] -= qty
        if invoice.startswith(("A", "C")) or qty <= 0 or price < 0:
            continue
        sale_count += 1
        amount = qty * price
        gross += amount
        month = issued.date().replace(day=1)
        country_sales[country] += amount
        country_orders[country].add(invoice)
        series = sku_month[sku]
        series[month] = series.get(month, 0) + amount
        months[month] += amount
        last_sale = max(last_sale, issued) if last_sale else issued
        if buyer is not None:
            invoice_totals[buyer, invoice, issued] += amount
            buyer_skus[buyer].add(sku)

    source_controls = (item_count, sale_count, sum(return_lines.values()), gross)
    if source_controls != (1044848, 1022284, 19164, Decimal("20522679.858")):
        raise ValueError("Контрольные числа исходного снимка Online Retail II расходятся")
    if buyers != aliases.keys():
        raise ValueError("Набор клиентов в БД отличается от исходного снимка")

    cutoff = last_sale.replace(year=last_sale.year - 1)
    yearly = Counter()
    yearly_orders = defaultdict(set)
    orders = defaultdict(set)
    monthly_by_buyer = defaultdict(Counter)
    first, last = {}, {}
    for (buyer, invoice, issued), amount in invoice_totals.items():
        if issued > cutoff:
            yearly[buyer] += amount
            yearly_orders[buyer].add(invoice)
        orders[buyer].add(invoice)
        monthly_by_buyer[buyer][issued.date().replace(day=1)] += amount
        first[buyer] = min(first.get(buyer, issued), issued)
        last[buyer] = max(last.get(buyer, issued), issued)

    top = sorted(yearly, key=lambda b: (-yearly[b], aliases[b]))[:5]
    # The historical source has no open invoices.
    q1 = [(aliases[b], yearly[b], len(yearly_orders[b]), 0) for b in top]
    q2 = []
    for sku, active in sku_month.items():
        total = sum(active.values())
        for month, revenue in active.items():
            # Cross-multiply to avoid classifying a month using a rounded average.
            if revenue * len(active) * 5 < total * 4:
                avg = total / len(active)
                pct = round_money(100 * revenue * len(active) / total)
                q2.append((sku, names.get(sku, (None, None))[1], month,
                           revenue, round_money(avg), pct))
    q3 = [(country, len(country_orders[country]), amount,
           round_money(amount / len(country_orders[country])))
          for country, amount in country_sales.items()]
    q4 = []
    month, previous = min(months), None
    while month <= max(months):
        revenue = months.get(month, Decimal(0))
        change = round_money(100 * (revenue - previous) / previous) if previous else None
        q4.append((month, revenue, previous, change))
        month, previous = next_month(month), revenue
    top_skus = sorted(return_lines, key=lambda s: (-return_lines[s], -return_units[s], s))[:10]
    q5 = [(s, names.get(s, (None, None))[1], return_lines[s], return_units[s]) for s in top_skus]

    q6, cohort_size, cohort_money = [], Counter(), Counter()
    mart = []
    for buyer in buyers:
        active = monthly_by_buyer[buyer]
        frequency = len(orders[buyer])
        money = sum(active.values(), Decimal(0))
        if active:
            days = (last_sale.date() - last[buyer].date()).days
            rules = [(90, 10, 10000, "CHAMPION"), (180, 5, 5000, "LOYAL"),
                     (180, 1, 1000, "POTENTIAL")]
            segment = next((name for age, count, value, name in rules
                            if days <= age and frequency >= count and money >= value), "AT_RISK")
            q6.append((aliases[buyer], last[buyer].replace(tzinfo=LONDON), days,
                       frequency, money, segment))
            cohort = min(active)
            for month, value in active.items():
                cohort_size[cohort, month] += 1
                cohort_money[cohort, month] += value
        tier = "HIGH_VALUE" if money >= 10000 else "MEDIUM_VALUE" if money >= 1000 else "LOW_VALUE"
        mart.append((aliases[buyer], latest_country.get(buyer, (None, None))[1], frequency, money,
                     round_money(money / frequency) if frequency else None,
                     first[buyer].replace(tzinfo=LONDON) if active else None,
                     last[buyer].replace(tzinfo=LONDON) if active else None,
                     len(buyer_skus[buyer]), buyer_return_lines[buyer], buyer_return_units[buyer], tier))
    q7 = [(cohort, month, size, cohort_money[cohort, month])
          for (cohort, month), size in sorted(cohort_size.items())]
    return {1: q1, 2: q2, 3: q3, 4: q4, 5: q5, 6: q6, 7: q7}, mart


def compare(label, actual, expected, ordered=False):
    missing = Counter(expected) - Counter(actual)
    unexpected = Counter(actual) - Counter(expected)
    if missing or unexpected or (ordered and actual != expected):
        raise AssertionError(f"{label}: пропущено {missing.total()}, лишних {unexpected.total()}, "
                             f"порядок совпал: {actual == expected}")
    print(f"{label}: сверено строк {len(actual)}")


def check_order(number, rows):
    # Text collation for tied stock codes and country names belongs to PostgreSQL.
    column, descending = {2: (3, False), 3: (2, True), 6: (4, True)}[number]
    values = [row[column] for row in rows]
    if values != sorted(values, reverse=descending):
        raise AssertionError(f"Q{number}: нарушен порядок по основному показателю")


def main():
    parser = argparse.ArgumentParser(description="Сверка отчетов с исходной книгой")
    parser.add_argument("workbook", type=Path, nargs="?", default=ROOT.parent / "online_retail_II.xlsx")
    args = parser.parse_args()
    statements = re.split(r"^-- Q(\d+) [^\n]*\n", (ROOT / "sql/queries.sql").read_text(),
                          flags=re.MULTILINE)
    queries = {int(n): sql for n, sql in zip(statements[1::2], statements[2::2])}
    if list(queries) != list(range(1, 8)):
        raise ValueError("В queries.sql ожидались Q1–Q7")
    with psycopg.connect(os.getenv("DATABASE_URL", "")) as conn:
        conn.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")
        # Private mapping is only needed to compare independent client aggregates;
        # the queries themselves run under the actual reporting role.
        aliases = dict(conn.execute("SELECT customer_id, customer_hash FROM retail.customers"))
        expected, mart = expected_reports(args.workbook, aliases)
        conn.execute("SET LOCAL ROLE retail_analyst")
        for n, sql in queries.items():
            actual = conn.execute(sql).fetchall()
            if n in (2, 3, 6):
                check_order(n, actual)
            compare(f"Q{n}", actual, expected[n], ordered=n in (1, 4, 5, 7))
        actual = conn.execute("""SELECT customer_hash, c.country_name, total_orders, total_revenue, average_order_value,
            first_purchase_date, last_purchase_date, unique_products_purchased, returned_lines,
            returned_units, customer_segment FROM retail.customer_analytics
            LEFT JOIN retail.countries c USING(country_id)""").fetchall()
        compare("Витрина", actual, mart)


if __name__ == "__main__":
    main()
