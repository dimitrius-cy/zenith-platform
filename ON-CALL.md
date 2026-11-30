# On-call runbook: checkout platform

Covers backups, disaster recovery and incident handling. Alerts link here
(`runbook_url`). Postgres is a stub in this repository (Part 2), so the backup
section describes the design we would run if it existed.

- [Severity levels](#severity-levels)
- [First 15 minutes](#first-15-minutes)
- [Rollback](#rollback)
- [Communication templates](#communication-templates)
- [Postmortem template](#postmortem-template)
- [Backups (Postgres)](#backups-postgres)
- [Disaster recovery](#disaster-recovery)

## Severity levels

| Sev | Definition | Response |
|---|---|---|
| **SEV1** | Checkout failing or unavailable for many merchants; `CheckoutErrorBudgetBurn` at 14.4×; data loss or a security breach | Page, all hands, status page within 15 min, updates every 30 min |
| **SEV2** | Degraded: elevated errors or P95 above 300 ms, one region of traffic or a few merchants affected; 6× burn | Page, incident channel, updates every hour |
| **SEV3** | No customer impact yet: cost alert, failed deploy that rolled back cleanly, one replica crash-looping | Ticket, next business day |

## First 15 minutes

Mitigate first, then find the root cause. A rollback that works in 2 minutes
beats a fix that takes 40.

**0–5 min: acknowledge and orient**

- [ ] Acknowledge the page (stops escalation). Open `#inc-<date>-checkout` and post the [initial message](#initial-internal).
- [ ] Assign roles, even if it's just you: **Incident commander** (decides,
      communicates) and **Operator** (types commands). In a SEV1, get a second person.
- [ ] Open Grafana → **Checkout - SLOs**: error ratio, P95, burn rate, *Running versions*.
- [ ] **Did something change?** This is the first question every time:
  ```bash
  git log --oneline -10 -- gitops/ app/                       # recent promotions / config changes
  gh run list --workflow ci.yml --limit 5                     # recent pipeline runs
  kubectl argo rollouts get rollout checkout -n checkout       # canary in progress? aborted?
  argocd app get checkout                                      # synced revision, health
  ```

**5–10 min: localise**

- [ ] Is it everyone or some merchants? Cloudflare analytics by hostname. A
      single custom hostname suggests a SaaS certificate or DNS problem on the merchant side.
- [ ] Is it the app or the path to it?
  ```bash
  curl -sS -o /dev/null -w '%{http_code} %{time_total}s\n' https://checkout.dimitrius.org/healthz
  kubectl get pods -n checkout -o wide                          # restarts, Pending, node spread
  kubectl get events -n checkout --sort-by=.lastTimestamp | tail -20
  kubectl logs -n checkout -l app.kubernetes.io/name=checkout --since=10m | jq -c 'select(.status>=500)' | head
  ```
  - Cloudflare 52x (521/522/525/526) = Cloudflare cannot reach or trust the
    origin: the ALB, its security group, the certificate.
  - ALB 502/503 = no healthy targets: readiness, pods, nodes.
  - App 500 = the code, config or a dependency (Postgres, S3). Check Sentry for the new issue.
- [ ] Capacity? `kubectl get nodeclaims`, Karpenter logs, NodePool limits reached, spot interruptions.

**10–15 min: mitigate**

- [ ] Started after a deploy → **[roll back](#rollback)** now. Don't debug forward.
- [ ] Not deploy-related:
  - [ ] capacity → raise HPA `minReplicas` or the NodePool `limits` (commit);
  - [ ] dependency down → raise it with the owning team / AWS Health dashboard;
  - [ ] attack or abuse → tighten the Cloudflare rate limit, or turn on "I'm Under Attack" for the zone.
- [ ] Freeze further prod deploys while the incident is open:
      `gh variable set PROD_DEPLOY_FREEZE --body true`
- [ ] Post the first status page update (SEV1/2) with the [template](#customer-facing-status-page).

## Rollback

The image digest in `gitops/apps/checkout/overlays/<env>/kustomization.yaml` is
the single source of truth for what runs. Rolling back means putting the last
known-good digest back in Git. Argo CD syncs it within about a minute, and Argo
Rollouts switches traffic back to the existing stable ReplicaSet without a new
canary, because those pods are already there.

**Automatic.** A failed CI health gate reverts its own promotion commit
(`ci.yml`, step *Roll back*). A failed canary analysis aborts the Rollout:
traffic returns to stable within seconds. You usually arrive after that has
happened. Confirm it and go to the postmortem.

**Manual: one command**

```bash
gh workflow run rollback.yml -f environment=production                          # revert the latest prod promotion
gh workflow run rollback.yml -f environment=production -f to_digest=sha256:...   # go further back
```

Without GitHub Actions (from a clone with push rights):

```bash
scripts/rollback.sh prod            # git revert of the latest deploy(prod) commit
git push origin HEAD:main
```

Find older known-good digests with `git log --oneline -- gitops/apps/checkout/overlays/prod`.
Every `deploy(prod): checkout <semver>` commit that was not reverted passed its health gate.

**Emergency, if Git or GitHub is down**

```bash
kubectl argo rollouts abort checkout -n checkout       # stop a canary, all traffic to stable
kubectl argo rollouts undo checkout -n checkout        # previous ReplicaSet
```

Argo CD self-heal will put Git's version back within a minute, so pause it
first (`argocd app set checkout --sync-policy none`) and **re-enable it after
Git is fixed**. Write down that you did this in the incident channel.

**Database migrations.** A rollback moves only the image. Migrations are
expand/contract only (docs/technical-questions.md, Q3), so version N-1 always
runs against the schema of N. Never run a "down" migration during an incident.

## Communication templates

### Initial (internal)

```
:rotating_light: SEV<1|2> — checkout <what users see: errors / slow / down>
Started: <HH:MM UTC> (alert <name>)   Impact: <all merchants | merchants X,Y | region>
IC: @<name>   Ops: @<name>   Channel: #inc-<date>-checkout
Current action: <rolling back 1.0.42 → 1.0.41 | investigating>
Next update: <HH:MM UTC> (≤30 min)
```

### Customer-facing (status page)

```
Investigating — Some checkout requests are failing
We are seeing elevated errors for checkout payments on a subset of stores since
<HH:MM> UTC. Payments that fail can be retried safely; no duplicate charges
are created. We are working on it and will update by <HH:MM> UTC.
```

```
Monitoring — A fix has been applied
We rolled back a change made at <HH:MM> UTC. Error rates are back to normal
since <HH:MM> UTC. We are monitoring and will post a final update by <HH:MM> UTC.
```

```
Resolved — Between <HH:MM> and <HH:MM> UTC, <N>% of checkout requests failed
because <one sentence, no blame>. The change was rolled back. A full review
will follow; we will publish follow-up actions within 5 business days.
```

## Postmortem template

Blameless: we ask what made the failure possible, not who did it. Due within
5 business days for SEV1/SEV2. Stored in `docs/postmortems/YYYY-MM-DD-<slug>.md`.

```markdown
# <YYYY-MM-DD> — <short title>

| | |
|---|---|
| Severity | SEV1 / SEV2 |
| Duration | <start> – <end> UTC (<minutes>), detection <minutes after start> |
| Impact | <% failed requests, merchants affected, revenue estimate, error budget consumed (% of month)> |
| Authors | <names> |

## Summary
<3 sentences: what broke, why, how it was fixed.>

## Timeline (UTC)
| Time | Event |
|---|---|
| | first bad signal (deploy, change, external event) |
| | alert fired / detected by |
| | mitigation started (e.g. rollback) |
| | customer impact ended |
| | resolved |

## Root cause and trigger
<Technical cause, and the trigger that exposed it. Use "5 whys" until you reach a system/process gap.>

## What went well / what went poorly / where we got lucky

## Action items
| Action | Type (prevent / detect / mitigate) | Owner | Ticket | Due |
|---|---|---|---|---|

## Error budget
<Budget left for the month; does it trigger the policy (feature freeze until the budget recovers)?>
```

## Backups (Postgres)

Design for the Postgres that `var.postgres` stands in for: Amazon RDS for
PostgreSQL (or Aurora PostgreSQL), Multi-AZ, encrypted with a CMK.

| What | Frequency | Retention | Why |
|---|---|---|---|
| **Point-in-time recovery** (automated backups: daily snapshot + transaction logs every 5 min) | continuous | 35 days (RDS maximum) | RPO ≈ 5 min for "someone ran a bad UPDATE" |
| **AWS Backup daily snapshot** | daily 02:00 UTC | 35 days | Restorable even if the instance is deleted |
| **AWS Backup monthly snapshot** | 1st of month | 12 months | Audit and disputes: chargebacks reference transactions months later |
| **Copy to a second region** (eu-central-1) | every daily and monthly snapshot | same as source | Region loss |
| **Copy to a separate backup account** (vault with Vault Lock, compliance mode) | daily | 35 days | Ransomware / compromised prod account cannot delete backups |

**Restore procedure (PITR, the common case):**

1. Declare the target time: the last good moment, from the incident timeline (UTC).
2. Restore to a **new** instance; never overwrite the live one:
   ```bash
   aws rds restore-db-instance-to-point-in-time \
     --source-db-instance-identifier zenith-prod-checkout \
     --target-db-instance-identifier zenith-prod-checkout-restore-<yyyymmddhhmm> \
     --restore-time <YYYY-MM-DDTHH:MM:SSZ> \
     --db-subnet-group-name zenith-prod-db --vpc-security-group-ids <db-sg> --multi-az
   aws rds wait db-instance-available --db-instance-identifier zenith-prod-checkout-restore-<...>
   ```
3. Validate: row counts and checksums of critical tables (`orders`, `payments`)
   against the incident timeline; run the smoke suite against the restored
   instance from a staging pod.
4. Choose:
   - **Repair**: copy the damaged rows back into the live DB (partial data
     loss, e.g. one bad UPDATE). No downtime.
   - **Cut over**: point the service at the restored instance (whole-DB
     corruption). Freeze deploys, update `zenith/prod/checkout/postgres` in
     Secrets Manager and `DB_ADDR` in the prod overlay (one commit), restart the
     Rollout, then verify. Writes made after the restore point must be
     reconciled from payment-provider records.
5. Keep the old instance (stopped) until the postmortem closes.

**Restore drills.** Monthly automated restore of the latest snapshot into
staging, with the smoke suite run against it. Report the restore duration:
that number *is* our RTO, not an estimate. Untested backups are a hope, not a backup.

## Disaster recovery

### Targets

| Scenario | RPO | RTO | How |
|---|---|---|---|
| Pod or node loss | 0 | seconds | Replicas, PDB, readiness, Karpenter replacement |
| **AZ loss** | 0 | minutes, automatic | Multi-AZ everywhere (below) |
| Bad deploy | 0 | ~2 min | Canary abort / Git rollback |
| Data corruption | ≤ 5 min | ~1 h | PITR restore (above) |
| **Region loss** | ≤ 15 min | ~4 h (warm standby: ~30 min) | Second region + Cloudflare origin failover |

### Multi-AZ (in place)

* VPC across 3 AZs, **NAT gateway per AZ** in prod (losing one AZ does not cut
  egress for the others), ALB across all public subnets.
* System node group one node per AZ. The checkout Rollout spreads replicas
  across zones with `whenUnsatisfiable: DoNotSchedule`, so an AZ outage can take
  at most a third of the pods; HPA and Karpenter replace them in the surviving AZs.
* RDS Multi-AZ (synchronous standby, automatic failover in 1–2 min).

### Cloudflare origin failover (region loss)

* A second cluster in eu-central-1, built from the same code
  (`envs/prod-dr`: `modules/platform` with a different region and CIDR, e.g.
  10.40.0.0/16), synced by its own Argo CD from the same Git paths. Warm standby:
  minimal Karpenter capacity, scaled up on failover.
* **Cloudflare Load Balancing** (paid add-on): pool `eu-north-1` (prod ALB) and
  pool `eu-central-1` (DR ALB), each with a health monitor on `GET /healthz`,
  expecting 200, every 30 s. When the primary pool is unhealthy, Cloudflare
  sends traffic to the secondary within one health-check interval, with no DNS
  TTL to wait out because the hostname stays on Cloudflare's anycast. SaaS
  merchant hostnames follow automatically: they point at the fallback origin,
  which becomes the load balancer.
* The database fails over with it: cross-region read replica (or Aurora Global
  Database) promoted to primary. The DB is the step that sets the RPO, and it is
  a manual decision to avoid split brain.

### Terraform state

* State lives in `zenith-tfstate-953483531335`: versioned (90 days of history),
  TLS-only, public access blocked, `prevent_destroy`. A corrupted or wrongly
  applied state is recovered by restoring the previous object version.
* Each environment has its own state key and lock. Staging problems cannot
  corrupt prod state, and an apply cannot run twice at once (S3 native lock).
* **Region loss:** the state bucket is in the failed region. Next step:
  S3 Cross-Region Replication of the state bucket to eu-central-1. The DR
  environment uses its own state in the DR region, so it can be applied while
  eu-north-1 is down.
* No secrets are in state by design (Secrets Manager values are written outside Terraform).

### Argo CD state

* **Argo CD holds no state we cannot rebuild.** The desired state of every
  cluster is Git: `gitops/clusters/<env>`. A lost cluster or a lost Argo CD is
  rebuilt with `terraform apply` + the three bootstrap commands in
  `gitops/README.md`. The root app re-creates everything in wave order, and the
  checkout service comes back at exactly the digest in Git.
* Runtime-only state that would be lost: sync history and the UI's
  session/RBAC config. Acceptable, since history is also in Git and GitHub Actions.
* GitHub is a dependency: if it is down, clusters keep running the last synced
  state (Argo CD does not delete anything when Git is unreachable). Emergency
  changes use the `kubectl` path above. Next step: a read-only mirror of the
  repository in CodeCommit or an S3 bundle for Argo CD.
