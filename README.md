# Storeops cloud setup

Runs the Storeops platform on AWS, with everything defined in code. It is Part 5 of a five-part project; [Part 1](https://github.com/itspiku/Part-1-Store-operations-SaaS) is the app it runs.

> **Status:** built and tested without AWS. It has not been applied to a real account yet. Measured restore times and costs will be added here when it has.

## How it works

```mermaid
flowchart LR
  U[Visitor] -->|HTTPS| CF[CloudFront]
  CF -->|private connection| ALB[Load balancer]
  subgraph VPC
    ALB --> W[Store app<br/>Fargate]
    W --> DB[("PostgreSQL 17<br/>no internet route")]
  end
  DB -->|daily| B[Locked backup vault]
  B -->|twice a week| D[Full copy, checked<br/>then destroyed]
```

- **Nothing but CloudFront is reachable** from the internet.
- **No AWS keys in GitHub.** Workflows get a short-lived login, tied to the exact repository and environment.
- **No passwords in Terraform's state, plans or logs.** The running app never gets the database owner's password.
- **Every release is one image**, tried on staging, approved, then used unchanged in production.
- **Staging is destroyed every night** and rebuilt by the next release, so the rebuild is always tested.
- **Backups are restored twice a week** into a complete copy of the site. Results are in [DRILLS.md](docs/DRILLS.md).

## Release path

```mermaid
flowchart LR
  T[App tests pass] --> I[Build and scan image] --> S[Staging:<br/>migrate, deploy, check] --> A{You approve} --> P[Production:<br/>migrate, deploy, check]
  P -.->|errors in the first 5 minutes| R[Old version takes over]
```

## What is where

| Path | Contents |
|---|---|
| `terraform/foundation` | Applied once: GitHub access, image storage, backup vault, alerts, budget |
| `terraform/platform` | One environment. Production, staging and drill differ only in their `.tfvars` file |
| `terraform/modules/service` | One web app: address, containers, migration, release alarms |
| `scripts` | What the workflows run. You can run them too |
| [docs/SETUP.md](docs/SETUP.md) | From an empty AWS account to a live site |
| [docs/RUNBOOK.md](docs/RUNBOOK.md) | What to do for each alert, and how to restore, roll back or pause |
| [docs/PLAN.md](docs/PLAN.md) | Decisions, trade-offs, costs and sources |

## Test it without AWS

```
terraform -chdir=terraform/platform init -backend=false
terraform -chdir=terraform/platform test
node --test tests/*.test.mjs
```

The same works for `terraform/foundation`. The tests check, for example, that production is hard to delete, that staging can't touch it, and that a drill refuses an old backup.

## Limits

- One database server in one zone. If the zone fails, the site is down until it recovers or is restored. `multi_az = true` fixes that for about $14 a month.
- The address is a `cloudfront.net` name, which changes if production is rebuilt. A custom domain isn't set up yet.
- The AI agent and invoice reader aren't deployed yet. They use open models that need a graphics card, so [PLAN.md](docs/PLAN.md#hosting-the-ai-parts) compares the ways to host them.
