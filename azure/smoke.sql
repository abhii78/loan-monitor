-- Run after schema.sql in a dedicated demo database, in one SSMS session.
SET NOCOUNT ON;
SET XACT_ABORT ON;
BEGIN TRAN;
DECLARE @a uniqueidentifier=NEWID(), @b uniqueidentifier=NEWID(), @c uniqueidentifier=NEWID();
DECLARE @file nvarchar(256)=CONCAT(@a,'.csv'), @loan nvarchar(64)=CONVERT(nvarchar(36),@a);
EXEC loan.OpenBatch @a,@file;
INSERT loan.Stage VALUES (@a,@loan,'2026-11-19','Delhi','30','19800000');
EXEC loan.FailBatch @a,'Simulated partial copy';
IF EXISTS (SELECT 1 FROM loan.Stage WHERE run_id=@a) THROW 50100,'Stage cleanup failed',1;
EXEC loan.OpenBatch @b,@file;
INSERT loan.Stage VALUES (@b,@loan,'2026-11-19','Delhi','30','19800000'),
                         (@b,@loan,'2026-11-20','Delhi','-1','300000');
EXEC loan.ApplyBatch @b;
IF NOT EXISTS (SELECT 1 FROM loan.Batch WHERE run_id=@b AND accepted=1 AND rejected=1 AND status='Completed')
    THROW 50101,'Counts or state mismatch',1;
IF NOT EXISTS (SELECT 1 FROM loan.Reject WHERE run_id=@b AND reason='Invalid overdue days')
    THROW 50102,'Missing reject',1;
EXEC loan.OpenBatch @c,@file;
IF NOT EXISTS (SELECT 1 FROM loan.Batch WHERE run_id=@c AND status='Skipped') THROW 50103,'Replay failed',1;
DECLARE @d uniqueidentifier=NEWID(), @correction nvarchar(256)=CONCAT(@a,'-v2.csv');
EXEC loan.OpenBatch @d,@correction;
INSERT loan.Stage VALUES (@d,@loan,'2026-11-19','Delhi','31','19000000');
EXEC loan.ApplyBatch @d;
IF (SELECT COUNT(*) FROM loan.Snapshot WHERE loan_id=@loan)<>1 OR
   NOT EXISTS (SELECT 1 FROM loan.Snapshot WHERE loan_id=@loan AND run_id=@d AND balance_paise=19000000)
    THROW 50104,'Correction failed',1;
ROLLBACK;
PRINT 'Loan pipeline smoke test passed.';
