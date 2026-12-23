# Runbook

What to do when something breaks. First sign in as in [SETUP.md](SETUP.md#1-aws-account), step 4. Run commands in Git Bash from this folder.

To see what the app is saying:

```
MSYS_NO_PATHCONV=1 aws logs tail /storeops/production/web --since 30m --region us-east-1
```

## Alerts

### Site down

The site can't be reached from outside AWS.

1. Open the address. If it works, check whether the alarm has already cleared.
2. If a "no healthy containers" alert came too, go to [that entry](#no-healthy-containers).
3. If a release just ran, [go back to the previous version](#go-back-to-an-earlier-version).
4. Check [AWS's status page](https://health.aws.amazon.com/health/status).

### No healthy containers

1. Read the logs. A missing setting or a database problem is named there.
2. In the ECS console, open the `web` service and read Events. It says why containers stopped.
3. "Out of memory" means raising `memory` in `terraform/platform/services.tf`.

### Errors

The app is answering with server errors.

1. Read the logs for the first error.
2. If it began with a release, [go back](#go-back-to-an-earlier-version).

### Slow

1. On the CloudWatch dashboard `storeops-production`, compare response time with the database graphs.
2. Queries over one second are in the log group `/aws/rds/instance/storeops-production/postgresql`.
3. If the containers are the limit, raise `web_tasks` in `production.tfvars`.

### Database

- **Storage:** it grows by itself up to 100 GB. If the alert stays, look for a table that is growing without reason.
- **Processor:** find the slow query first. A larger `db_instance_class` is the quick fix, with a few minutes of downtime.
- **Connections:** each container uses up to 10. Too many usually means a query is stuck.

### Release failed

Traffic is on the old version, so visitors are fine. The failed GitHub run shows the reason. If a migration failed, its log is in that output, and the database is as it was before that migration.

Fix it and release again. Until then, Terraform still expects the failed version, so [go back to the last good one](#go-back-to-an-earlier-version) to bring the two into line.

### Backup failed

One missed day is covered by point-in-time recovery. Read the reason in the AWS Backup console under Jobs, then start a backup by hand from there.

### Drill failed

Treat this as "we may not be able to restore". The failed run in GitHub shows which check failed. Fix it the same day, then run the drill again.

## Tasks

### Go back to an earlier version

Find the run of the version you want in Part 1's Actions, and choose "Re-run all jobs". It reuses the image it built then.

If that version is older than a migration, check that it still works with the current database.

### Restore the production data

Use this when data was deleted or damaged. The site is down during steps 3 and 4. The damaged database is kept, so nothing here is final.

1. Make a snapshot to restore from. Choose one:
   - **A moment in the last 7 days.** Create a copy as it was then, look at it, and snapshot it:

     ```
     aws rds restore-db-instance-to-point-in-time --region us-east-1 \
       --source-db-instance-identifier storeops-production \
       --target-db-instance-identifier storeops-recovery \
       --db-subnet-group-name storeops-production --restore-time 2027-01-31T14:05:00Z
     aws rds wait db-instance-available --region us-east-1 --db-instance-identifier storeops-recovery
     aws rds create-db-snapshot --region us-east-1 \
       --db-instance-identifier storeops-recovery --db-snapshot-identifier storeops-recovery
     aws rds wait db-snapshot-available --region us-east-1 --db-snapshot-identifier storeops-recovery
     ```

   - **A daily backup, up to 35 days old.** Copy its ARN from the `storeops` vault in the AWS Backup console.
2. If the database still exists, move it aside:

   ```
   aws rds modify-db-instance --region us-east-1 --apply-immediately \
     --db-instance-identifier storeops-production --new-db-instance-identifier storeops-production-old
   ```

3. Make Terraform forget it: `bash scripts/tf.sh production state rm aws_db_instance.main`
4. Create the new one, using the snapshot's name or ARN:

   ```
   bash scripts/tf.sh production apply -var=restore_snapshot=storeops-recovery
   bash scripts/verify.sh production
   ```

5. When you are sure, delete `storeops-production-old` and `storeops-recovery` in the RDS console. They cost money until then.

### Pause everything to save money

1. Keep the data:

   ```
   aws rds create-db-snapshot --region us-east-1 \
     --db-instance-identifier storeops-production --db-snapshot-identifier storeops-paused
   aws rds wait db-snapshot-available --region us-east-1 --db-snapshot-identifier storeops-paused
   ```

2. **Only after the snapshot is available**, turn off the protection and destroy:

   ```
   bash scripts/tf.sh production apply -var=protect=false
   bash scripts/tf.sh production destroy -var=protect=false
   ```

3. Disable the "Restore drill" workflow in GitHub.

To return: `bash scripts/tf.sh production apply -var=restore_snapshot=storeops-paused`, then enable the drill. The address will be new, so update Stripe's webhook. Backups, images and the last version survive a pause.

### Replace every password

Raise `secrets_version` by one in `production.tfvars` and merge. New passwords are made and the app restarts with them. Everyone is signed out, and requests may fail for a few minutes while old containers finish.

Stripe and mail settings are separate: repeat [SETUP.md, step 5 or 6](SETUP.md#5-billing-in-stripe-test-mode-optional), then raise `secrets_version` so the app picks them up.

### Terraform says the state is locked

Another run is using it. Look for one in GitHub first. If a run died, use the ID from the message: `terraform -chdir=terraform/platform force-unlock ID`.
