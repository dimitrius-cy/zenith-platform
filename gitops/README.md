# GitOps (Argo CD)

Everything inside the clusters is declared here and synced by Argo CD, one
Argo CD per cluster (staging cannot touch prod). Terraform stops at the cluster
boundary (no kubernetes or helm provider).

```
gitops/
├── bootstrap/                    # applied once by hand per cluster
│   ├── argocd-values.yaml        #   Helm values for Argo CD (Application health check for waves)
│   └── root-{staging,prod}.yaml  #   the root Application ("app of apps")
├── clusters/{staging,prod}/      # child Applications rendered by the root, ordered by sync wave
│   ├── 00-projects.yaml          #   wave -10  AppProjects: platform, checkout
│   ├── 1x-*.yaml                 #   wave  -5  controllers + CRDs: Argo Rollouts, AWS LB Controller,
│   │                             #             Karpenter, External Secrets, VictoriaMetrics/Grafana
│   ├── 20-platform-config.yaml   #   wave  -3  NodePool/EC2NodeClass, ClusterSecretStore, cost alert
│   ├── 30-external-dns.yaml      #   wave  -2  needs the Cloudflare token Secret from wave -3
│   └── 40-checkout.yaml          #   wave   0  the service (Rollout, canary analysis, Ingress)
├── platform/
│   ├── values/<chart>/{common,staging,prod}.yaml   # Helm values (multi-source Applications)
│   └── config/{base,overlays/<env>}                # cluster-wide custom resources
└── apps/checkout/
    ├── base/                     # Rollout, Services, AnalysisTemplate, Ingress, HPA, PDB,
    │                             # NetworkPolicy, ExternalSecret, VMServiceScrape/VMRule, dashboard
    ├── components/rollout-names/ # kustomize: rewrite generated ConfigMap names inside the Rollout
    └── overlays/{staging,prod}/  # image digest (the promotion unit), hostnames, canary steps, sizing
```

## Sync waves

A wave starts only when every resource of the previous wave is **Healthy**.
For child Applications this requires the custom health check in
`bootstrap/argocd-values.yaml`. Argo CD stopped assessing Application health
by default in v1.8, and without the check the waves would only order *apply*,
not *readiness*. The order exists because of real dependencies:

| Wave | What | Why it must come first |
|---|---|---|
| -10 | AppProjects | Applications reference them |
| -5 | Rollouts, LB Controller, Karpenter, External Secrets, VictoriaMetrics | Install the CRDs and webhooks that later waves use (Rollout, NodePool, ExternalSecret, VMRule) |
| -3 | platform-config | NodePool and EC2NodeClass (workload capacity), ClusterSecretStore, the external-dns token |
| -2 | external-dns | Its Cloudflare token Secret is created in wave -3 |
| 0 | checkout | Needs capacity (Karpenter), an ALB (LB Controller), secrets (ESO), DNS (external-dns), metrics (canary analysis) |

## Bootstrap a cluster (once, after `terraform apply`)

```bash
aws eks update-kubeconfig --name zenith-staging --region eu-north-1
helm install argocd argo/argo-cd --version 10.20.2 -n argocd --create-namespace \
  -f gitops/bootstrap/argocd-values.yaml
kubectl apply -n argocd -f gitops/bootstrap/root-staging.yaml
```

After that, nobody runs `kubectl apply`. Changes are Git commits.

## Values that come from Terraform

Every name and ARN referenced here is deterministic, set by Terraform naming
conventions: `zenith-<env>-karpenter-controller`, `zenith-<env>-alb-cloudflare-only`,
`<env>-assets-reader`, and so on. So the manifests are complete before `apply`.
`terraform output gitops_values` prints the same values for a cross-check. The
ACM certificate is discovered by hostname (Ingress `spec.tls`), so no ARN is needed.

## Validation (also run in CI)

```bash
kubectl kustomize gitops/apps/checkout/overlays/prod | kubeconform -strict -summary \
  -schema-location default \
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
```
