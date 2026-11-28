"""Minimal psql stand-in for machines without a working psql client (used by common.sh).

Supports the two forms the legacy jobs use:
    pysql.py -f FILE      run a SQL script (multiple statements, DO blocks, BEGIN/COMMIT)
    pysql.py -c "SQL"     run one statement, print the first column of each row (like psql -At)

Behaves like `psql -X -q -v ON_ERROR_STOP=1`: stops at the first error and exits 3 (psql's code
for a script error), 2 for connection errors. NOTICE messages go to stderr, as with psql.
Connection string: $NEON_DATABASE_URL; session timezone forced to UTC.
"""
from __future__ import annotations

import argparse
import os
import sys

import psycopg


def main() -> int:
    p = argparse.ArgumentParser()
    g = p.add_mutually_exclusive_group(required=True)
    g.add_argument("-f", dest="file")
    g.add_argument("-c", dest="command")
    args = p.parse_args()

    try:
        conn = psycopg.connect(os.environ["NEON_DATABASE_URL"], autocommit=True,
                               options="-c timezone=UTC",
                               application_name=os.environ.get("PGAPPNAME", "pysql"),
                               connect_timeout=int(os.environ.get("PGCONNECT_TIMEOUT", "20")))
    except Exception as exc:  # connection problems: psql exits 2
        print(f"pysql: connection failed: {exc.__class__.__name__}", file=sys.stderr)
        return 2

    conn.add_notice_handler(lambda d: print(f"NOTICE:  {d.message_primary}", file=sys.stderr))
    sql = open(args.file, encoding="utf-8").read() if args.file else args.command
    try:
        with conn, conn.cursor() as cur:
            # autocommit + simple-query protocol: the script's own BEGIN/COMMIT control the
            # transaction, exactly as when psql runs the file.
            cur.execute(sql.encode())
            if args.command:
                while True:
                    if cur.description:
                        for row in cur.fetchall():
                            print("" if row[0] is None else row[0])
                    if not cur.nextset():
                        break
    except psycopg.Error as exc:
        print(f"ERROR:  {exc.diag.message_primary or exc}", file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main())
