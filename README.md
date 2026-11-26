# Daily loan exposure monitor

Which branches carry outstanding balances on loans at least 30 days overdue? This batch pipeline loads synthetic daily loan snapshots from CSV into SQLite and produces a branch report. The 30-day threshold is a demo rule. Monetary amounts use integer paise so ingestion preserves exact values.

## Run locally

From this directory with Python 3.10 or newer:

```sh
python pipeline.py data/day1.csv data/day2.csv
```

The first file supplies two valid snapshots. In the second, L001 reaches 30 days overdue, L002 becomes current, and L003 has negative overdue days. The November 19 report therefore shows INR 198,000.00 for Delhi and INR 0.00 for Noida. The loan count includes every accepted snapshot for the branch that day.

## Follow a record

1. Read the CSV and calculate its SHA-256 digest. A committed digest skips repeat delivery.
2. Parse identifiers, dates and integer measures. Store invalid records with their source line and rejection reason.
3. Upsert each valid record by loan and reporting date. Later accepted records for the same key replace earlier values. Supply corrections in arrival order.
4. Commit the file audit, rejects and snapshots together. A bad header or malformed CSV aborts that file. Previously committed files remain available.
5. Aggregate snapshots in the daily_exposure SQL view. Each date represents the records supplied for that date. Missing loans are not carried forward.

## Explore the warehouse

Open loans.db in a SQLite client. Find loans that crossed the threshold between consecutive observations:

```sql
WITH history AS (
    SELECT loan_id, as_of, days_overdue,
           LAG(days_overdue) OVER (PARTITION BY loan_id ORDER BY as_of) AS prior_days
    FROM snapshots
)
SELECT * FROM history WHERE prior_days < 30 AND days_overdue >= 30;
```

Run the same inputs again to see the duplicate-file check. Inspect rejects for invalid rows and batches for counts by delivery. To experiment with a correction, copy day2.csv, change a balance and load the copy. This local demo reads one file into memory at a time.

## Azure Data Factory project

[Incremental Loan Snapshot Pipeline](azure/README.md) extends this example with Blob Storage, Azure SQL, file-level load auditing and retryable batches. The project guide includes deployment steps and a recovery exercise using the same synthetic files.
