"""Measure the exact coursework queries before/after secondary index creation."""
import argparse
import json
import os
import re
from pathlib import Path
from statistics import median

import psycopg

ROOT = Path(__file__).resolve().parents[1]
SELECTED = (1, 2, 3, 5, 7)


def queries():
    chunks = re.split(r"^-- Q(\d+) [^\n]*\n", (ROOT / "sql/queries.sql").read_text(), flags=re.M)
    return {int(i): text.strip().rstrip(";") for i, text in zip(chunks[1::2], chunks[2::2])}


def walk(node):
    yield node
    for child in node.get("Plans", []):
        yield from walk(child)


def measure(conn, sql, folder):
    folder.mkdir(parents=True, exist_ok=True)
    conn.execute("SET ROLE retail_analyst")
    try:
        summary = {}
        for number in SELECTED:
            statement = "EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " + sql[number]
            # Evict only the relations of this coursework, in an isolated test database.
            conn.execute("RESET ROLE")
            removed, skipped = conn.execute("""SELECT coalesce(sum(e.buffers_evicted),0),
                coalesce(sum(e.buffers_skipped),0) FROM pg_class c
                CROSS JOIN LATERAL public.pg_buffercache_evict_relation(c.oid::regclass) e
                WHERE c.relnamespace='retail'::regnamespace AND c.relkind IN ('r','i','m')""").fetchone()
            if skipped:
                raise RuntimeError("Буферы закреплены параллельной сессией. Повторите на изолированной БД.")
            conn.execute("SET ROLE retail_analyst")
            first = conn.execute(statement).fetchone()[0][0]
            (folder / f"Q{number}-initial.json").write_text(json.dumps(first, indent=2)+"\n")
            conn.execute(statement).fetchone()  # Identical warm-up in both phases.
            runs = [conn.execute(statement).fetchone()[0][0] for _ in range(3)]
            runtime = median(r["Execution Time"] for r in runs)
            plan = next(r for r in runs if r["Execution Time"] == runtime)
            root = plan["Plan"]
            summary[number] = dict(initial_ms=first["Execution Time"], initial_reads=first["Plan"]["Shared Read Blocks"],
                                   evicted=int(removed), ms=runtime, hits=root["Shared Hit Blocks"],
                                   reads=root["Shared Read Blocks"],
                                   temp_read=root.get("Temp Read Blocks", 0),
                                   temp_written=root.get("Temp Written Blocks", 0),
                                   scans=sorted({n["Node Type"] for n in walk(root) if "Scan" in n["Node Type"]}),
                                   indexes=sorted({n["Index Name"] for n in walk(root) if "Index Name" in n}),
                                   rows=root["Actual Rows"])
            (folder / f"Q{number}.json").write_text(json.dumps(runs, indent=2)+"\n")
        return summary
    finally:
        conn.execute("RESET ROLE")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    folder = parser.parse_args().folder
    indexes = (ROOT / "sql/indexes.sql").read_text()
    with psycopg.connect(os.getenv("DATABASE_URL", ""), autocommit=True) as conn:
        for index in re.findall(r"^CREATE (?:UNIQUE )?INDEX (\w+)", indexes, re.M):
            if conn.execute("SELECT to_regclass(%s)", ("retail."+index,)).fetchone()[0]:
                raise SystemExit("Для измерения «до» нужна отдельная БД без проектных индексов.")
        conn.execute("SET max_parallel_workers_per_gather=0")
        conn.execute("SET jit=off")
        conn.execute("SET work_mem='96MB'")
        conn.execute("SET TIME ZONE 'Europe/London'")
        tables = conn.execute("""SELECT oid::regclass::text FROM pg_class WHERE
            relnamespace = 'retail'::regnamespace AND relkind IN ('r','m') ORDER BY oid""").fetchall()
        from psycopg import sql as psql
        for (table,) in tables:
            conn.execute(psql.SQL("VACUUM (ANALYZE) {}").format(psql.Identifier(*table.split("."))))
        sql = queries()
        summary = {"server": conn.execute("SELECT version()").fetchone()[0],
                   "settings": {"jit":"off","max_parallel_workers_per_gather":0,"work_mem":"96MB",
                                "shared_buffers":conn.execute("SHOW shared_buffers").fetchone()[0]},
                   "before": measure(conn, sql, folder / "before")}
        with conn.transaction():
            conn.execute(indexes)
        summary["after"] = measure(conn, sql, folder / "after")
        (folder / "summary.json").write_text(json.dumps(summary, indent=2)+"\n")


if __name__ == "__main__":
    main()
