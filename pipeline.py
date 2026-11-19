"""Load daily loan snapshots and print the branch exposure report."""
import argparse
import csv
import hashlib
import io
import json
import sqlite3
from datetime import date
from pathlib import Path

FIELDS = ["loan_id", "as_of", "branch", "days_overdue", "balance_paise"]


def parse_row(row):
    if len(row) != len(FIELDS):
        raise ValueError("expected five columns")
    loan, day, branch, overdue, balance = (v.strip() for v in row)
    if not loan or not branch:
        raise ValueError("missing loan or branch")
    day = date.fromisoformat(day).isoformat()
    overdue, balance = int(overdue), int(balance)
    if not all(0 <= v <= 2**63 - 1 for v in (overdue, balance)):
        raise ValueError("overdue days or balance outside supported range")
    return loan, day, branch, overdue, balance


def load(db, path):
    payload = path.read_bytes()
    digest = hashlib.sha256(payload).hexdigest()
    with db:
        db.execute("BEGIN IMMEDIATE")
        if db.execute("SELECT 1 FROM batches WHERE digest=?", (digest,)).fetchone():
            return "already loaded"
        rows = csv.reader(io.StringIO(payload.decode("utf-8-sig"), newline=""), strict=True)
        if next(rows, []) != FIELDS:
            raise ValueError(f"{path}: unexpected header")
        accepted = rejected = 0
        for row in rows:
            try:
                snapshot = parse_row(row)
            except ValueError as error:
                db.execute("INSERT INTO rejects VALUES (?,?,?,?)",
                           (digest, rows.line_num, str(error), json.dumps(row)))
                rejected += 1
                continue
            db.execute("""INSERT INTO snapshots VALUES (?,?,?,?,?)
                          ON CONFLICT(loan_id, as_of) DO UPDATE SET
                          branch=excluded.branch, days_overdue=excluded.days_overdue,
                          balance_paise=excluded.balance_paise""", snapshot)
            accepted += 1
        db.execute("INSERT INTO batches VALUES (?,?,?,?)",
                   (digest, path.name, accepted, rejected))
    return f"{accepted} accepted, {rejected} rejected"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", type=Path, nargs="+")
    parser.add_argument("--db", default="loans.db")
    args = parser.parse_args()
    db = sqlite3.connect(args.db)
    try:
        db.executescript(Path(__file__).with_name("model.sql").read_text())
        for path in args.files:
            print(path.name, load(db, path))
        for day, branch, count, paise in db.execute(
            "SELECT * FROM daily_exposure ORDER BY as_of, branch"
        ):
            print(day, branch, count, f"INR {paise // 100:,}.{paise % 100:02}")
    finally:
        db.close()


if __name__ == "__main__":
    main()
