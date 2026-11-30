# Technical questions (optional part): Q1, Q3, Q5

## Q1: External hostnames fail from pod-A, in-cluster `*.svc.cluster.local` works (not DNS)

If DNS is ruled out, names resolve fine, so the failure is **on the network path
from the pod to addresses outside the cluster**. In-cluster calls never leave
the cluster or the VPC; external calls need egress rules, SNAT, a route to a
NAT or internet gateway, and a way for replies to come back. The usual causes,
in the order I would check them:

1. **Egress NetworkPolicy.** A `default-deny` policy that allows only cluster
   traffic (kube-dns, other namespaces) drops everything else. Classic: an
   allow-DNS rule was added, so names resolve, but nobody allowed `443` to
   `0.0.0.0/0`. Our checkout namespace has exactly this shape and allows 443
   explicitly (`gitops/apps/checkout/base/networkpolicy.yaml`).
2. **No route out of the subnet.** The node or pod subnet's route table has no
   `0.0.0.0/0 → NAT gateway` (route missing, NAT deleted or in a failed AZ,
   subnet associated with the wrong route table). In-VPC traffic uses the
   `local` route, so it keeps working.
3. **SNAT disabled.** With the VPC CNI, pod IPs are SNAT-ed to the node's IP for
   traffic leaving the VPC. If `AWS_VPC_K8S_CNI_EXTERNALSNAT=true` (meant for
   setups where something else does NAT) and nothing does, packets leave with
   the pod IP and replies never find their way back. The same happens with
   custom networking (pods on a secondary CIDR) when that CIDR has no route to NAT.
4. **Security groups / NACLs.** Security groups for pods, or a node SG with
   egress limited to the VPC CIDR. Or a **NACL**: NACLs are stateless, so the
   return traffic on ephemeral ports 1024–65535 must be allowed inbound
   explicitly. Outbound works, replies are dropped.
5. **Mandatory egress proxy / firewall.** Corporate egress through an HTTP proxy
   or AWS Network Firewall: pod-A lacks `HTTPS_PROXY` / `NO_PROXY`, or the
   firewall's domain allowlist does not include the target.

**How to prove which one:**

```bash
kubectl exec pod-a -- curl -sv --max-time 5 https://1.1.1.1       # by IP: takes DNS out of the picture
kubectl exec pod-b-other-ns -- curl -sv --max-time 5 https://1.1.1.1  # same node, other namespace: NetworkPolicy?
kubectl get networkpolicy -A                                       # anything selecting pod-A with Egress?
aws ec2 describe-route-tables --filters Name=association.subnet-id,Values=<subnet>   # 0.0.0.0/0 -> nat-...?
kubectl -n kube-system get ds aws-node -o yaml | grep -A1 EXTERNALSNAT
```

VPC flow logs show `REJECT` (SG/NACL) versus no record at all (routing).
VPC Reachability Analyzer explains the exact hop that blocks.

## Q3: Prod rollback after a migration added a NOT NULL column

The failure: release N ran `ALTER TABLE orders ADD COLUMN tax_region text NOT NULL`
(perhaps with a default for existing rows). Version N-1 does not know the
column, so its `INSERT INTO orders (...)` without `tax_region` violates the
constraint. Rolling back only the image takes checkout down.

**Design rule: every migration must be compatible with the previous version of
the code (expand/contract, also called parallel change).** Rollback then only
ever moves the image, never the schema.

| Release | Schema change (expand / contract) | Code |
|---|---|---|
| N | **Expand:** `ADD COLUMN tax_region text NULL` (metadata-only, instant) | Writes `tax_region`, tolerates NULL on read |
| N (job) | Backfill existing rows in batches (`UPDATE … WHERE id BETWEEN …`, throttled) | — |
| N+1 | Enforce, still compatible: `ADD CONSTRAINT tax_region_nn CHECK (tax_region IS NOT NULL) NOT VALID`, then `VALIDATE CONSTRAINT` (no long lock) | Requires the value |
| N+2 | **Contract:** `ALTER COLUMN tax_region SET NOT NULL` (PostgreSQL 12+ reuses the validated CHECK, so no table scan), drop the CHECK | — |

Contract runs only once N+1 has been stable long enough that we would never
roll back past it. If NOT NULL is needed from day one, use
`ADD COLUMN … NOT NULL DEFAULT 'unknown'`. PostgreSQL 11+ stores a constant
default without rewriting the table, and old code's INSERTs get the default.
That is safe as long as the default is a meaningful value.

**On EKS with this pipeline:**

* Migrations run as a separate, versioned step: an Argo CD `PreSync` hook Job
  using the **same image digest** as the release (a `migrate` subcommand), so
  schema and code are promoted together through staging → prod and the same
  approvals and gates.
* CI lints migrations (Atlas / squawk) and **fails on non-expand changes**
  (`SET NOT NULL` without a prior validated CHECK, `DROP COLUMN`, a type change)
  unless the PR is marked as a contract step.
* Rollback stays one command (`scripts/rollback.sh prod`): it reverts the image
  digest only. Down-migrations are never run in prod: they delete data that
  version N wrote.
* Behaviour changes that depend on the new column ship behind a feature flag,
  so "turn it off" doesn't even need a rollback.

**If it already happened** (NOT NULL without a default is live and N is broken):
roll the **schema forward** into a compatible state, then roll back the code:

```sql
ALTER TABLE orders ALTER COLUMN tax_region DROP NOT NULL;      -- instant, metadata only
-- or, if consumers rely on a value:  ALTER TABLE orders ALTER COLUMN tax_region SET DEFAULT 'unknown';
```

```bash
scripts/rollback.sh prod && git push origin HEAD:main            # N-1 is live again, inserts work
```

Rows written by N keep their `tax_region`. Nothing is lost, and N can be
re-released after the fix.

## Q5: Why run Cluster Autoscaler if you have Karpenter? When is Karpenter a bad fit?

Not on the same nodes: two autoscalers acting on the same pending pods fight
each other (both add capacity, then one scales in what the other added). They
coexist only when each owns **different node groups**, and that happens for real reasons:

* **Capacity that must stay in an ASG / managed node group:** the nodes Karpenter
  itself runs on, GPU groups pinned to a specific AMI and launch template,
  groups using ASG-only features (warm pools, lifecycle hooks, instance refresh
  driven by another team's tooling). If those groups need autoscaling, Cluster
  Autoscaler does it.
* **Portability:** Cluster Autoscaler supports essentially every cloud and
  on-prem provider. Karpenter is mature on AWS and Azure (NAP). A platform team
  running one autoscaling model across clouds may standardise on CA.
* **Migration:** running CA on the old node groups while workloads move to
  Karpenter NodePools one by one.

In this repository the platform node group is **fixed-size** (3 nodes prod, 2
staging), so neither autoscaler touches it, and Karpenter owns all workload
capacity. No Cluster Autoscaler is needed.

**When Karpenter is not a good fit:**

* **Small, static clusters.** If the node count rarely changes, Karpenter is one
  more critical controller to run and upgrade, for little gain.
* **Strict instance governance.** If procurement or licensing allows only fixed
  instance types or Reserved Instances, NodePool constraints can encode that,
  but most of Karpenter's value (diversity, consolidation) disappears.
* **Disruption-sensitive workloads.** Consolidation and `expireAfter` replace
  nodes by design. Long batch jobs, stateful sets with local disks, or
  singleton workloads need `karpenter.sh/do-not-disrupt`, tight disruption
  budgets or a separate static pool. Otherwise the cost savings come back as interruptions.
* **Fargate-only or non-supported clouds:** nothing to provision.
* **Teams without the guardrails.** A NodePool without `limits` and with broad
  requirements will buy whatever the pending pods ask for. Karpenter needs
  limits, budgets and cost alerts, as in `gitops/platform/config` and COST_NOTES.md.
