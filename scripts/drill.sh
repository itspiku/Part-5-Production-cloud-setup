#!/usr/bin/env bash
# Restores the latest production backup into the drill environment, checks it, and adds the result
# to docs/DRILLS.md. The caller destroys the environment afterwards.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

vault=storeops
read -r backup created < <(aws backup list-recovery-points-by-backup-vault --backup-vault-name "$vault" --by-resource-type RDS \
  --query "sort_by(RecoveryPoints[?Status=='COMPLETED'], &CreationDate)[-1].[RecoveryPointArn, CreationDate]" --output text)
[[ -n ${backup:-} && $backup != None ]] || die "The backup vault is empty"

started=$(date +%s)
age_hours=$(((started - $(date -d "$created" +%s)) / 3600))
echo "Restoring $backup, made $age_hours hours ago"
# Backups are daily. An old one means they have stopped.
((age_hours <= 26)) || die "The newest backup is $age_hours hours old, so daily backups have stopped"

digest=$(released production)
[[ -n $digest ]] || die "Production has no release yet"

# Applying also runs the migration task, which fails if a migration is missing or was altered, or
# if the store login could get around store isolation.
WEB_DIGEST=$digest bash "$root/scripts/tf.sh" drill apply -auto-approve -var="restore_snapshot=$backup"
bash "$root/scripts/verify.sh" drill

minutes=$((($(date +%s) - started + 59) / 60))
printf '| %s | %s hours | %s minutes | %s |\n' "$(date -u '+%Y-%m-%d %H:%M')" "$age_hours" "$minutes" "${digest:7:12}" >>"$root/docs/DRILLS.md"
aws cloudwatch put-metric-data --namespace Storeops --metric-data \
  "MetricName=RestoreDrillSucceeded,Value=1,Unit=Count" "MetricName=RestoreMinutes,Value=$minutes,Unit=Count"
echo "Restored and checked in $minutes minutes"
