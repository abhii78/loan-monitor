CREATE TABLE IF NOT EXISTS snapshots (
    loan_id TEXT NOT NULL, as_of TEXT NOT NULL, branch TEXT NOT NULL,
    days_overdue INTEGER NOT NULL CHECK(days_overdue >= 0),
    balance_paise INTEGER NOT NULL CHECK(balance_paise >= 0),
    PRIMARY KEY (loan_id, as_of)
);
CREATE TABLE IF NOT EXISTS rejects (
    batch TEXT, line INTEGER, reason TEXT, raw_row TEXT,
    PRIMARY KEY (batch, line)
);
CREATE TABLE IF NOT EXISTS batches (
    digest TEXT PRIMARY KEY, filename TEXT, accepted INTEGER, rejected INTEGER
);
CREATE VIEW IF NOT EXISTS daily_exposure AS
SELECT as_of, branch, COUNT(*) AS loans,
       SUM(CASE WHEN days_overdue >= 30 THEN balance_paise ELSE 0 END) AS overdue_paise
FROM snapshots GROUP BY as_of, branch;
