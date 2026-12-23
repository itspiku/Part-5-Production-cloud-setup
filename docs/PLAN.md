# Part 5: Production cloud setup plan

Status: steps 1 to 3 of the build order were done on 2026-12-23 and tested without AWS. Nothing has run on AWS yet.

Changed while building:

- **Drills run twice a week.** CloudWatch can look back 7 days at most, so a weekly drill that started late would raise false alarms.
- **The demo reset runs its own script** in a container and doesn't call the website.
- **Email was added** to the store app, so Part 5 can pass its settings and open the encrypted mail port. It is off by default.
- **Parts 2 and 4 moved to open AI models** that run on a graphics card, so [hosting them](#hosting-the-ai-parts) now needs a decision.
- **Terraform makes each release itself.** It runs the migration, then switches the version, so a rebuild and a release are the same command.

## Goal

Run the whole platform on AWS, with everything defined in code.

Part 5 is done when:

1. A new environment can be built from nothing by following the runbook.
2. A production backup has been restored and checked, with the time it took and the data lost written down.
3. Merging to `main` in an app repository reaches staging by itself, and production after one approval.
4. A deliberately broken release rolls itself back, and a deliberate outage sends an alert.

Points 1 and 2 are the original goal. Points 3 and 4 prove that the pipeline and alerts work, not only that they exist.

## What has to be hosted

| Part | State on 2026-12-23 | On AWS |
|---|---|---|
| 1. Store SaaS | Built | Web service, first to go live |
| 2. AI agent | Built, still changing | Web service, after the gaps below are closed |
| 3. Evaluations | Built, still changing | Not hosted. Runs in the release pipeline and blocks a bad agent release |
| 4. Invoice reader | Built, still changing | Website and worker, sharing the database server. Its queue runs in PostgreSQL |

## Design

```mermaid
flowchart LR
  U[Visitor] -->|HTTPS| CF[CloudFront]
  CF -->|private VPC origin| ALB[Internal load balancer]
  subgraph VPC
    ALB --> W[Store app<br/>Fargate]
    ALB --> A[AI agent<br/>Fargate]
    W --> DB[("PostgreSQL 17<br/>RDS, no internet route")]
    A --> DB
  end
  A -->|store API| CF
  DB --> B[Backup vault]
  B -->|drill twice a week| D[Temporary copy<br/>checked, then destroyed]
```

| Need | Choice | Reason |
|---|---|---|
| Containers | ECS on Fargate, ARM | No servers to patch. App Runner closed to new customers in April 2026. Kubernetes is too much for two services |
| Entry | CloudFront to an internal load balancer | The load balancer has no public address. HTTPS works on the free `cloudfront.net` name, so no domain is needed to start |
| Database | One RDS PostgreSQL 17 server, one database per app | Same major version as Part 1. Supports `pgvector` for Part 2 |
| Secrets | SSM Parameter Store, plus an RDS-managed owner password | Standard parameters are free. Terraform's write-only values keep secrets out of its state file |
| Terraform state | S3 with its built-in lock file | DynamoDB locking is deprecated |
| GitHub access to AWS | Short-lived OIDC logins, one role per environment | No AWS keys stored in GitHub |
| Releases | ECS blue/green | The new version must pass health checks before it gets traffic. The old one stays up briefly for a fast rollback |
| Alerts | CloudWatch alarms and dashboard, email through SNS | No extra service to run |

### Choices that trade something away

- **Containers get public addresses, but accept traffic only from the load balancer.** They need outbound access to Stripe and a mail service. A NAT gateway would hide them for about $33 a month more. The database stays fully private.
- **One database server in one zone.** If that zone fails, the site is down until AWS recovers it or we restore. Multi-AZ is one setting, for about $14 a month more.
- **One AWS account.** Separate accounts isolate staging from production better, but joining an AWS Organization stops a new account earning more free credits. Each environment has its own network, state file, secrets and roles, so it can move later.
- **HTTP between CloudFront and the load balancer.** This stays on the private path. Encrypting it needs a domain and certificate, so it comes with the custom domain.

## Environments

| | Production | Staging | Drill |
|---|---|---|---|
| Lives | Always | Built on the first deploy, destroyed at night | Built twice a week, then destroyed |
| Data | Real, backed up | Demo stores | Restored from the latest production backup |
| Purpose | Users | Test each release | Prove rebuild and restore |

All three use the same Terraform module with different settings. Destroying staging every night saves most of its cost and also tests the rebuild constantly. The first deploy of a day is slower as a result.

## Release path

1. An app's own tests pass on `main`.
2. The image is built once, scanned, and stored under a tag that can't be overwritten.
3. A one-off task applies database migrations to staging, using the owner login. The app never receives that login.
4. Staging gets the new version, then checks run: health, demo login, and store A opening store B's address.
5. For the agent, Part 3's evaluation gate must also pass.
6. You approve in GitHub. Production gets **the same image**, never a rebuild.
7. Alarms during the release return traffic to the old version.

Migrations must work with both the old and new app version, because both run for a few minutes. Removing a column takes two releases.

The release workflow lives in this repository and each app repository calls it, so no cross-repository token is needed.

## Backups and the restore drill

- Point-in-time recovery for 7 days.
- A daily copy in a separate vault for 35 days. It survives deletion of the database.
- Twice a week, the drill builds an environment from the latest copy and checks:
  - all migrations are present and unchanged
  - the store login still can't bypass isolation
  - the demo stores have their orders, and a person can sign in
- It records the restore time and the age of the backup in `docs/DRILLS.md`, then destroys the environment.
- An alarm fires if a drill fails **or doesn't run**.

Targets, to be replaced by measured numbers: back within 1 hour, losing at most 5 minutes of data for a database fault, or 24 hours if the database itself is deleted.

## Alerts

| Alert | Why |
|---|---|
| Site unreachable from outside | The one that matters most |
| Error rate or slow responses | Broken release or overload |
| No healthy containers | Crash loop |
| Database storage, connections or CPU | Fails slowly, then suddenly |
| Backup or drill failed or missing | Otherwise found only when it's needed |
| Spending forecast | Protects your card |

Each alert links to a short runbook entry that says what to do.

## Problems found in the existing apps

These come from reading and testing the code. The Part 1 fixes are made. The others are not.

| Where | Problem | Fix |
|---|---|---|
| Part 1 tests | **Failing database tests reported success**, including the store isolation tests, because a package replaced the exit code. CI would have released broken code | Keep the real exit code, with a test that checks it |
| Part 1 demo login | The demo password was set only when the stores were first made, so a restored backup with new passwords broke the demo until the nightly reset | The migration updates it |
| Part 1 login | Behind CloudFront and a load balancer, `x-forwarded-for` holds several addresses. Better Auth then trusts none and puts **every visitor in one shared limit of 10 sign-ins a minute**, so one person could lock everyone out | CloudFront sets a clean client address header, and `auth.ts` reads that header |
| Part 1 database | `sslmode=require` checks the server certificate, and Node doesn't know Amazon's database certificate authority | Add Amazon's certificate bundle to the image |
| Part 1 demo reset | `vercel.json` cron doesn't exist on AWS. EventBridge's direct web calls time out after a few seconds | A scheduled one-off container does it |
| Part 1 packaging | No Dockerfile or standalone build | Add both. One image also holds the migrations |
| Part 1 backups | Tables use `FORCE ROW LEVEL SECURITY`, so `pg_dump` as the RDS owner may refuse to run | Use storage-level snapshots, which aren't affected |
| Part 2 startup | Only a development start command exists | Add a production one with demo mode off |
| Part 2 login | Its database role is created without a password | Set one from the secret store |
| Part 2 orders | It calls `/v1/stores/…`, which Part 1 didn't have | Part 1 now has that API. Try the two together before releasing the agent |
| Part 2 replies | Nothing is sent while the model is thinking, so CloudFront may cut a slow reply | Send a small keep-alive and raise the timeout |
| Part 2 cost | Limits are per chat, not in total | Only matters with a pay-per-use model. Then add a daily limit in the app |
| Parts 2 and 4 packaging | No Dockerfile | Add one to each |
| Part 4 login | Its database role is created without a password | Set one from the secret store, as Part 1 does |

## Cost

List prices for `us-east-1` from AWS's price files on 2026-12-23, for 730 hours.

| Production | Monthly |
|---|---|
| Load balancer | $16 |
| Database, `db.t4g.micro` with 20 GB | $14 |
| Store app, 0.25 vCPU and 0.5 GB | $7 |
| AI agent, 0.5 vCPU and 1 GB | $14 |
| Two public addresses | $7 |
| **Subtotal** | **about $59** |

- **Without the agent:** about $41.
- **Staging:** about $0.08 an hour while it exists.
- **Small extras not in the subtotal:** logs, outside uptime checks, backup storage, drills, and traffic beyond free allowances. Allow a few dollars.
- **Not included:** AI model use and tax.
- **Mumbai (`ap-south-1`)** comes to about the same total, so choose the region by where users are. The default is `us-east-1`, and it's one setting.

New AWS accounts get $100 in credits, and up to $100 more for completing activities. That covers roughly two to three months. AWS's own pages disagree on whether credits last 6 or 12 months, so check the date in the billing console.

Choose the **paid plan** at sign-up. Credits still apply. The free plan suspends the account after 6 months or when credits run out, and deletes everything 90 days later.

To pause spending, one command destroys everything except the backup vault, state and images. The runbook brings it back.

## Hosting the AI parts

Both apps now use open models. On your own computer they are free. On AWS there are three ways:

| Option | Cost | Trade-off |
|---|---|---|
| Demo without a live model | The app containers only | The agent uses scripted replies. The invoice reader shows samples it read earlier. Both already support this |
| Qwen3 on Amazon Bedrock, for the agent | Pay per use, nothing when idle | It offers the OpenAI-style interface the agent uses, but as a 32B model or larger, not the 8B one tested here. Part 3's evaluations must run again |
| Own server with a graphics card, `g4dn.xlarge` | About $384 a month if always on | Runs the same models as here. Several times the cost of everything else together |

**Recommended:** go live without a live model first, then try Bedrock for the agent. Keep reading real invoices on your own computer, which is also that part's privacy promise.

## Build order

| Step | Work | Needs AWS |
|---|---|---|
| 1 | Terraform modules, with tests that use a fake AWS | No |
| 2 | Dockerfiles and the small fixes in Part 1 | No |
| 3 | Release, nightly destroy and drill workflows; runbooks | No |
| 4 | Budget alert first, then state bucket and GitHub login | Yes |
| 5 | Staging with the store app; destroy and rebuild it | Yes |
| 6 | Production, backups, alarms | Yes |
| 7 | Prove it: broken release, forced outage, restore drill | Yes |
| 8 | AI agent and invoice reader, after choosing how to host their models | Yes |
| 9 | README with diagram, measured results and screenshots | No |

## What only you can do

1. Create the AWS account, turn on two-step login, and sign in on this computer.
2. Commit and push this repository first, then the Part 1 changes, which use its release workflow.
3. Approve production releases, and confirm the alert email subscription.
4. Enter the Stripe test keys and mail settings, if you want them.
5. Choose how to host the AI models.

## Still to confirm on real AWS

| Item | How |
|---|---|
| GitHub's new login format for jobs that use an environment. Its docs show only the branch form | Print the token's claims in a first test run |
| Whether alarms trigger rollback for blue/green. AWS pages disagree | The broken release in step 7. If not, use rolling releases, where it is documented |
| Whether 0.5 GB and 1 GB of memory are enough | Measure in staging |
| Whether ECS accepts an alarm that adds two measurements together | The first staging deploy |
| Whether the deploy permissions are complete | The first staging deploy. A missing one fails with a clear message |

## Not included

Multi-region failover, Kubernetes, a service mesh and paid monitoring tools. None is justified by this traffic.

## Sources

- [Qwen3 32B on Amazon Bedrock](https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-qwen-qwen3-32b.html) and [g4dn.xlarge price](https://www.devzero.io/instances/aws/g4dn.xlarge)
- [App Runner availability change](https://docs.aws.amazon.com/apprunner/latest/dg/apprunner-availability-change.html)
- [CloudFront VPC origins](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-vpc-origins.html)
- [CloudFront flat-rate plans](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/flat-rate-pricing-plan.html): the $0 plan excludes VPC origins, so this uses pay-as-you-go
- [ECS blue/green deployments](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/deployment-type-blue-green.html)
- [ECS alarms and rollback](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/deployment-alarm-failure.html)
- [Terraform `aws_ecs_service`](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_service)
- [Terraform S3 backend](https://developer.hashicorp.com/terraform/language/backend/s3)
- [GitHub OIDC reference](https://docs.github.com/en/actions/reference/security/oidc)
- [GitHub environments](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments): required approval is free here because the repositories are public
- [AWS free plan and credits](https://aws.amazon.com/free/faqs/)
- AWS price files, such as [Fargate in `us-east-1`](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonECS/current/us-east-1/index.csv)
