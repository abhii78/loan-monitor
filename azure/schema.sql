IF SCHEMA_ID('loan') IS NULL EXEC ('CREATE SCHEMA loan AUTHORIZATION dbo');
GO
IF OBJECT_ID('loan.Batch') IS NULL
CREATE TABLE loan.Batch (
    run_id uniqueidentifier PRIMARY KEY,
    file_name nvarchar(256) COLLATE Latin1_General_100_BIN2 NOT NULL,
    status varchar(12) NOT NULL,
    started_at datetime2 NOT NULL DEFAULT SYSUTCDATETIME(),
    ended_at datetime2 NULL,
    accepted int NULL, rejected int NULL, detail nvarchar(2048) NULL
);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID('loan.Batch') AND name='OneCompletedFile')
CREATE UNIQUE INDEX OneCompletedFile ON loan.Batch(file_name) WHERE status='Completed';
IF OBJECT_ID('loan.Stage') IS NULL
CREATE TABLE loan.Stage (
    run_id uniqueidentifier NOT NULL REFERENCES loan.Batch(run_id),
    loan_id nvarchar(max), as_of nvarchar(max), branch nvarchar(max),
    days_overdue nvarchar(max), balance_paise nvarchar(max),
    INDEX ix_stage_run NONCLUSTERED (run_id)
);
IF OBJECT_ID('loan.Reject') IS NULL
CREATE TABLE loan.Reject (
    run_id uniqueidentifier NOT NULL REFERENCES loan.Batch(run_id),
    loan_id nvarchar(max), as_of nvarchar(max), branch nvarchar(max),
    days_overdue nvarchar(max), balance_paise nvarchar(max), reason varchar(80) NOT NULL
);
IF OBJECT_ID('loan.Snapshot') IS NULL
CREATE TABLE loan.Snapshot (
    loan_id nvarchar(64) NOT NULL, as_of date NOT NULL, branch nvarchar(100) NOT NULL,
    days_overdue int NOT NULL CHECK (days_overdue>=0),
    balance_paise bigint NOT NULL CHECK (balance_paise>=0),
    run_id uniqueidentifier NOT NULL REFERENCES loan.Batch(run_id),
    PRIMARY KEY (loan_id,as_of)
);
GO
CREATE OR ALTER PROCEDURE loan.OpenBatch @run_id uniqueidentifier, @file_name nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @file_name IS NULL OR DATALENGTH(@file_name) NOT BETWEEN 2 AND 512
        THROW 50001,'File name must contain 1 to 256 characters.',1;
    BEGIN TRAN;
    -- The LoadSnapshot pipeline serializes all file loads.
    UPDATE loan.Batch SET status='Failed', ended_at=SYSUTCDATETIME(),
        detail='Previous run stopped before completion.'
    WHERE file_name=@file_name AND status='Loading';
    DELETE s FROM loan.Stage s JOIN loan.Batch b ON b.run_id=s.run_id
    WHERE b.file_name=@file_name AND b.status='Failed';
    DECLARE @load int=1;
    IF EXISTS (SELECT 1 FROM loan.Batch WHERE file_name=@file_name AND status='Completed')
        SET @load=0;
    INSERT loan.Batch(run_id,file_name,status,ended_at)
    VALUES (@run_id,@file_name,IIF(@load=1,'Loading','Skipped'),IIF(@load=0,SYSUTCDATETIME(),NULL));
    COMMIT;
    SELECT @load AS should_load;
END;
GO
CREATE OR ALTER PROCEDURE loan.FailBatch @run_id uniqueidentifier, @detail nvarchar(max)
AS
BEGIN
    SET XACT_ABORT ON;
    BEGIN TRAN;
    DELETE FROM loan.Stage WHERE run_id=@run_id;
    UPDATE loan.Batch SET status='Failed',ended_at=SYSUTCDATETIME(),detail=LEFT(@detail,2048)
    WHERE run_id=@run_id AND status='Loading';
    COMMIT;
END;
GO
CREATE OR ALTER PROCEDURE loan.ApplyBatch @run_id uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRAN;
    IF NOT EXISTS (SELECT 1 FROM loan.Batch WITH (UPDLOCK,HOLDLOCK)
                   WHERE run_id=@run_id AND status='Loading')
        THROW 50002,'Expected an open batch.',1;

    SELECT s.*, v.report_date,v.days,v.paise,
        CASE WHEN NULLIF(TRIM(loan_id),'') IS NULL OR DATALENGTH(TRIM(loan_id))>128 THEN 'Invalid loan ID'
             WHEN report_date IS NULL OR CONVERT(char(10),report_date,23)<>as_of THEN 'Expected ISO date'
             WHEN NULLIF(TRIM(branch),'') IS NULL OR DATALENGTH(TRIM(branch))>200 THEN 'Invalid branch'
             WHEN days IS NULL OR days<0 THEN 'Invalid overdue days'
             WHEN paise IS NULL OR paise<0 THEN 'Invalid balance'
        END AS reason
    INTO #parsed
    FROM loan.Stage s
    CROSS APPLY (VALUES(TRY_CONVERT(date,NULLIF(TRIM(as_of),''),23),
                        TRY_CONVERT(int,NULLIF(TRIM(days_overdue),'')),
                        TRY_CONVERT(bigint,NULLIF(TRIM(balance_paise),'')))) v(report_date,days,paise)
    WHERE run_id=@run_id;

    -- Reject every valid candidate for an ambiguous key within one delivery.
    WITH duplicates AS (
        SELECT TRIM(loan_id) id,report_date FROM #parsed WHERE reason IS NULL
        GROUP BY TRIM(loan_id),report_date HAVING COUNT(*)>1
    )
    UPDATE p SET reason='Duplicate key'
    FROM #parsed p JOIN duplicates d ON TRIM(p.loan_id)=d.id AND p.report_date=d.report_date
    WHERE p.reason IS NULL;

    INSERT loan.Reject(run_id,loan_id,as_of,branch,days_overdue,balance_paise,reason)
    SELECT run_id,loan_id,as_of,branch,days_overdue,balance_paise,reason FROM #parsed WHERE reason IS NOT NULL;
    DECLARE @rejected int=@@ROWCOUNT;
    UPDATE t SET branch=TRIM(p.branch), days_overdue=p.days,balance_paise=p.paise,run_id=@run_id
    FROM loan.Snapshot t JOIN #parsed p ON t.loan_id=TRIM(p.loan_id) AND t.as_of=p.report_date
    WHERE p.reason IS NULL;
    DECLARE @accepted int=@@ROWCOUNT;
    INSERT loan.Snapshot(loan_id,as_of,branch,days_overdue,balance_paise,run_id)
    SELECT TRIM(p.loan_id),report_date,TRIM(branch),days,paise,@run_id FROM #parsed p
    WHERE reason IS NULL AND NOT EXISTS (
        SELECT 1 FROM loan.Snapshot t WITH (UPDLOCK,HOLDLOCK)
        WHERE t.loan_id=TRIM(p.loan_id) AND t.as_of=p.report_date
    );
    SET @accepted+=@@ROWCOUNT;
    DELETE FROM loan.Stage WHERE run_id=@run_id;
    UPDATE loan.Batch SET status='Completed',ended_at=SYSUTCDATETIME(),accepted=@accepted,rejected=@rejected
    WHERE run_id=@run_id;
    COMMIT;
END;
GO
CREATE OR ALTER VIEW loan.DailyExposure AS
SELECT as_of,branch,COUNT_BIG(*) AS loans,
       SUM(CASE WHEN days_overdue>=30 THEN CAST(balance_paise AS decimal(38,0)) ELSE 0 END) AS overdue_paise
FROM loan.Snapshot GROUP BY as_of,branch;
GO
