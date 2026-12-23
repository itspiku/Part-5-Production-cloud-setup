# Set up from nothing

Follow this once for a new AWS account, or to rebuild after losing everything. Run the commands in Git Bash from this folder.

## 1. AWS account

1. Create an account at [aws.amazon.com](https://aws.amazon.com) and choose the **paid plan**. Credits still apply, and the free plan deletes everything when it ends.
2. Turn on two-step login for the root user. Then create an administrator user in IAM, also with two-step login, and stop using root.
3. Install the [AWS CLI](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) and [Terraform 1.17](https://developer.hashicorp.com/terraform/install).
4. Sign in as the administrator:

   ```
   aws login
   eval "$(aws configure export-credentials --format env)"
   aws sts get-caller-identity
   ```

   The last command shows your account number. The login ends after some hours; repeat these to continue.

## 2. Foundation

This creates the budget warning, alert topics, backup vault, image storage and GitHub's access.

1. Copy `terraform/foundation/terraform.tfvars.example` to `terraform.tfvars` in the same folder and set your email.
2. Check the names and IDs in `github.auto.tfvars`. Someone using a fork must change them, and the repository name inside the workflows.
3. Run:

   ```
   bash scripts/create-state-bucket.sh
   bash scripts/tf.sh foundation plan
   bash scripts/tf.sh foundation apply
   ```

4. **Open the emails from AWS and confirm each subscription.** Alerts don't arrive until you do.

The alarm `storeops-restore-drill-missing` starts within a week and stays on until the first drill succeeds. That's expected.

## 3. GitHub

In **both** this repository and Part 1:

1. In Settings, Secrets and variables, Actions, Variables: add `AWS_ACCOUNT_ID`. It isn't a secret, and there are no secrets to add.
2. In Settings, Environments: create `staging` and `production`. In this repository, also create `drill`.
3. On **every** environment, set Deployment branches to `main` only. AWS trusts the environment's name, so this is what stops another branch from deploying.
4. On `production`, add yourself as a required reviewer.
5. In Settings, Rules: protect `main` by requiring the checks to pass. In this repository, let GitHub Actions bypass the rule so drills can record results.

Terraform's output is visible to everyone in a public repository's logs. It includes resource names and the account number, but no passwords.

## 4. First release

In Part 1, open Actions, choose the latest CI run on `main` and re-run it. It builds the image, creates staging, waits for your approval, then creates production. The first run is slow because it builds two whole environments.

The production address is in the run's summary.

## 5. Billing in Stripe test mode (optional)

Get the three values as Part 1's `docs/BILLING.md` describes, using `https://YOUR-ADDRESS/api/stripe/webhook`. Store each one, typing the value when asked so it stays out of your command history:

```
for name in STRIPE_SECRET_KEY STRIPE_WEBHOOK_SECRET STRIPE_PRO_PRICE_ID; do
  read -rsp "$name: " value; echo
  MSYS_NO_PATHCONV=1 aws ssm put-parameter --region us-east-1 --type SecureString --overwrite \
    --name "/storeops/production/web/$name" --value "$value"
done
```

Then add `stripe = true` to `terraform/platform/production.tfvars` and merge it.

## 6. Email (optional)

Turns on "Forgot your password?" and invitations by email. Any mail service that offers SMTP on port 465 works. Store the two values the same way as the Stripe keys, with these names:

- `SMTP_URL`: `smtps://USER:PASSWORD@HOST:465`. Write special characters as `%` codes, such as `%40` for `@`.
- `MAIL_FROM`: `Storeops <hello@your-domain>`

Then add `mail = true` to `terraform/platform/production.tfvars` and merge it. Ask for a reset link for your own account to check that it arrives. Staging and drills never send email.

## 7. Prove it

Do these once and note the results in the README.

| Test | How | Expect |
|---|---|---|
| Restore | Run the "Restore drill" workflow, a day after production exists | A new line in `docs/DRILLS.md` |
| Rollback | While staging is up, change `HOSTNAME` to `"127.0.0.1"` in `terraform/platform/services.tf`, which makes new containers unreachable. Run `bash scripts/tf.sh staging apply`, then undo the change | The apply fails, and the staging site keeps working on the old version |
| Alert | In the ECS console, set the production `web` service to 0 tasks | A "site down" email within minutes. Set it back to 1 |
| Rebuild | Run "Staging sleep", then release again | Staging returns with no manual steps |
