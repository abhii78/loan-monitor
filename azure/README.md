# Incremental Loan Snapshot Pipeline

Azure Data Factory ingests synthetic loan snapshots from Azure Blob Storage into Azure SQL Database. The business question is the same as the local project: how much outstanding balance does each branch carry on loans at least 30 days overdue?

## How a delivery travels

1. `ScanInbox` lists the direct children of `snapshots/incoming/`, filters for CSV files and calls `LoadSnapshot` once per file. Run the scanner on demand or attach an ADF schedule trigger.
2. `OpenBatch` checks the file name against the SQL audit table. A completed delivery is skipped. A fresh attempt gets its own ADF run ID.
3. Copy Activity loads raw strings into `loan.Stage` with that run ID. A stored procedure validates dates, identifiers and amounts. It logs rejected rows, including ambiguous duplicate keys.
4. One SQL transaction updates or inserts accepted rows by loan ID and reporting date, records counts and clears staging. Copy or apply errors mark the attempt failed and fail the pipeline. An interrupted attempt is marked failed on the next run for that file.

### Delivery contract

Use immutable file names of at most 256 UTF-16 code units, and the five named columns in [day1.csv](../data/day1.csv). Keep money in integer paise. The scanner checks names each run, so a scan costs more activity executions as the inbox grows. Archive completed files outside the inbox when appropriate. For corrections use a new file name and run it after the original completes. When several files can update the same key, invoke the child pipeline in the intended order. Blob listing order is not a business version. The child pipeline runs one batch at a time. Recovery starts a fresh pipeline run from the beginning.

## Deploy to your own Azure environment

Use a dedicated demo database, an existing Data Factory with its system-assigned identity enabled, and a general-purpose v2 storage account. The default Azure integration runtime needs network access to both endpoints. Configure connectivity for your environment. Azure SQL, storage and ADF executions can incur charges.

1. Create the `snapshots` blob container. As a database administrator, run [schema.sql](schema.sql) in the target Azure SQL database using SSMS or sqlcmd. The script uses `GO` batch separators.
2. Grant the factory identity **Storage Blob Data Reader** on the container. As a Microsoft Entra administrator or delegated principal in the target database, substitute the factory identity name and run:

   ```sql
   CREATE USER [your-factory-name] FROM EXTERNAL PROVIDER;
   GRANT EXECUTE ON SCHEMA::loan TO [your-factory-name];
   GRANT INSERT, SELECT ON OBJECT::loan.Stage TO [your-factory-name];
   GRANT VIEW DEFINITION ON OBJECT::loan.Stage TO [your-factory-name];
   ```

3. From the repository root in Bash or Azure Cloud Shell, replace the example values and deploy the linked services, datasets and pipelines into the existing factory:

   ```bash
   rg_name="your-resource-group"
   factory="your-factory-name"
   account="yourstorageaccount"
   az deployment group create --resource-group "$rg_name" --template-file azure/factory.json \
     --parameters factory="$factory" storage="$account" \
       sqlServer="your-server.database.windows.net" database="your-database"
   ```

4. Upload the two synthetic files using an identity with blob write access. Run the scanner once both uploads finish:

   ```bash
   for file in day1.csv day2.csv; do
     az storage blob upload --auth-mode login --account-name "$account" \
       --container-name snapshots --name "incoming/$file" --file "data/$file"
   done
   az datafactory pipeline create-run --resource-group "$rg_name" \
     --factory-name "$factory" --name ScanInbox
   ```

   Follow the run ID in ADF Studio under **Monitor → Pipeline runs**. A schedule is optional and can be configured after the first successful run.

## Verify the result

Run these queries in the demo database:

```sql
SELECT file_name,status,accepted,rejected,detail FROM loan.Batch ORDER BY started_at;
SELECT loan_id,days_overdue,reason FROM loan.Reject;
SELECT as_of,branch,loans,overdue_paise FROM loan.DailyExposure ORDER BY as_of,branch;
```

| Delivery | Accepted | Rejected | Expected result |
| --- | ---: | ---: | --- |
| day1.csv | 2 | 0 | Noida has 15,000,000 overdue paise |
| day2.csv | 2 | 1 | Delhi has 19,800,000 overdue paise (₹198,000). L003 has negative overdue days |

Run the scanner again. Expect two skipped attempts and four total snapshot rows. To demonstrate recovery, invoke **LoadSnapshot** with `file = retry-demo.csv` before that blob exists. Expect a failed copy and a failed audit row. Upload a copy of day1.csv under that name and start a fresh LoadSnapshot run. Expect a completed attempt, two accepted updates and still four snapshots. See [smoke.sql](smoke.sql) for an isolated SQL test of these state transitions.

The deployment template targets the public Azure cloud. No subscription details or customer records are included. Stop any schedule and remove dedicated demo resources when finished.
