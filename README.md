# Zenith AI — Multi-Tenant Checkout Platform

Platform slice for a multi-tenant checkout service on AWS (EKS) fronted by Cloudflare.

> Work in progress — the full README (architecture, Key Decisions, exact Terraform
> commands, CI → deploy flow, mocks) lands as the work is completed.

## Repository layout (target)

| Path | Purpose |
|---|---|
| `modules/` | Reusable Terraform modules (`assets`, network, EKS, ECR, edge, …) |
| `envs/{staging,prod}` | Terraform root modules per environment (remote state, variables, tags) |
| `app/` | Containerised demo checkout service (`/healthz`) |
| `.github/workflows/` | CI/CD pipeline |
| `gitops/` | ArgoCD app-of-apps, Argo Rollouts canary |
| `docs/` | Bug reports (Terraform module, pipeline) and supporting notes |
