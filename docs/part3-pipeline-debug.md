# Part 3 — Debugging the failed staging pipeline

The run failed with three error blocks, in this step order:

| # | Step | Error |
|---|---|---|
| 1 | `docker build -t $ECR_REGISTRY/$ECR_REPO:$IMAGE_TAG .` | `failed to read dockerfile: open Dockerfile: no such file or directory` |
| 2 | `trivy image --exit-code 1 --severity HIGH,CRITICAL $ECR_REGISTRY/$ECR_REPO:$IMAGE_TAG` | `image not found in local store` |
| 3 | `aws ecr get-login-password \| docker login …` | `The security token included in the request is expired.` |

## Verdict

| Error | Kind | Root cause |
|---|---|---|
| 1 — build | **Root cause A** | The build context has no `Dockerfile` |
| 2 — Trivy | **Consequence of A** | Nothing was built, so there is no image to scan |
| 3 — ECR login | **Root cause B**, independent of A | The workflow uses stored *temporary* AWS credentials that have expired |

All three errors were reproduced locally. The output is in [`part3-evidence/`](part3-evidence/).

## Root cause A: no Dockerfile in the build context

`docker build … .` uses the job's current directory as the build context and
looks for `./Dockerfile` there. BuildKit found nothing to read
(`transferring dockerfile: 2B`). On a GitHub runner this has two usual causes:

1. **There is no `actions/checkout` step.** A job starts on an empty workspace.
   Without checkout, the context has no Dockerfile and no source either.
2. **The Dockerfile is not at the repository root.** In this repository it is
   `app/Dockerfile`, and running the same command from the root fails with the
   same error ([`01-build-without-dockerfile.txt`](part3-evidence/01-build-without-dockerfile.txt)).

**Fix:** add `actions/checkout`, and build with an explicit file and context:
`docker build -f app/Dockerfile app/`. The context is `app/`, not the repo root,
so the daemon receives only the service's files (see `app/.dockerignore`).

## Error 2 is a consequence of A, not a Trivy problem

`trivy image <ref>` looks for `<ref>` in the local Docker daemon, then in
containerd and Podman, and finally in the remote registry. Step 1 never produced
an image with that tag:

* there is no local image, because the build failed;
* there is no remote image, because nothing was ever pushed (and the remote
  lookup also needs registry credentials, which are expired, see B).

The reproduction shows exactly this chain: `docker error: No such image` →
`containerd … not found` → `podman … not found` → `remote error: 401`
([`02-trivy-image-not-built.txt`](part3-evidence/02-trivy-image-not-built.txt)).
Once A is fixed, the image exists locally and the same Trivy command works
unchanged. **The Trivy step needs no fix at all.**

### Why did steps 2 and 3 run at all?

GitHub Actions skips every later step after a failed step, unless the failed
step has `continue-on-error: true` or the later steps use `if: always()`. For
three errors to appear in one run, the failing workflow must contain one of
these. That is a defect of its own:

* it turns one clear failure into a cascade of misleading ones (error 2);
* on the Trivy step it makes the security gate **non-blocking**. A
  HIGH/CRITICAL finding would be reported, and the push would still run.

The corrected workflow has no `continue-on-error` and no `if: always()` on these steps.

## Root cause B: expired temporary credentials

`The security token included in the request is expired` is what AWS returns
when the request is signed with **temporary** credentials (access key + secret
+ `AWS_SESSION_TOKEN`) whose expiry has passed. Long-lived IAM user keys do not
"expire" like this: a revoked user key fails with `InvalidClientTokenId`
instead. So the workflow reads credentials that someone pasted into GitHub
secrets from `aws sts get-session-token`, `assume-role` or an SSO session. They
worked for a few hours, then every run started failing.

Reproduced with a 15-minute STS session used after its expiry
(`ExpiredTokenException` from `GetAuthorizationToken`)
([`03-ecr-login-expired-token.txt`](part3-evidence/03-ecr-login-expired-token.txt)).

**Fix: GitHub OIDC, no stored AWS credentials at all.** The job requests an OIDC
token (`permissions: id-token: write`), and `aws-actions/configure-aws-credentials`
exchanges it for a **fresh one-hour session** of an IAM role on every run.
The role trusts only this repository's `main` branch
([`bootstrap/github-oidc.tf`](../bootstrap/github-oidc.tf)). The old secrets are deleted.

## Which depends on which, and why the order of fixes matters

```
A (no Dockerfile) ──causes──▶ error 2 (Trivy: image not found)
B (expired credentials) ── independent; blocks ECR login, push, and any registry access
```

Fixing in the wrong order fails in these concrete ways:

1. **Trivy first (treating the symptom).** Trivy cannot be fixed: the image it
   is asked to scan was never built. The tempting "fix" is to make Trivy pull
   from the registry (`--image-src remote`, or a `docker pull` before the scan).
   That is worse than a failure. With mutable tags and a tag reused across runs
   (`latest`, a branch name, a re-run with the same `IMAGE_TAG`), Trivy would
   scan the **old** image in ECR and pass. The security gate would go green for
   an image that was never built from this commit. (Our ECR repository uses
   immutable tags, and the image is scanned before it is pushed, which closes
   this hole for good.)
2. **A without B.** The build and the scan now pass, but the run still dies at
   login, so nothing is published. The original step order makes it worse:
   login runs **after** the build. If the Dockerfile's `FROM` is a private ECR
   base image (common for hardened base images), the newly fixed build fails
   with `pull access denied`, because it now runs before any login. Login has
   to move before the build.
3. **B "fixed" by pasting fresh keys.** The run goes green until the new session
   expires, then fails again with the same error. This is a fix with a timer on it.
   Only OIDC removes the expiry problem. It also removes the leak risk: there
   is no secret left to steal.

**Correct order:** (1) credentials via OIDC, and ECR login moved to the top of
the job (B, plus the step order); (2) checkout and the correct build context (A);
(3) re-run. Trivy now scans the local image, and the push runs only if the scan
passes; (4) remove `continue-on-error`, so the gate blocks.

## Corrected workflow section

The real pipeline, [`.github/workflows/ci.yml`](../.github/workflows/ci.yml), job
`build`, implements this with pinned action SHAs, build cache and SARIF upload.
The section below keeps the shape of the failing workflow, so the fixes are easy to see:

```yaml
permissions:
  contents: read
  id-token: write # FIX B: lets the job request a GitHub OIDC token for AWS STS

jobs:
  build-scan-publish:
    runs-on: ubuntu-24.04-arm # native arm64 build for Graviton nodes, no QEMU
    # No `environment:` here: it would change the OIDC subject to
    # repo:<repo>:environment:<env>, which the publish role does not trust.
    env:
      AWS_REGION: eu-north-1
      ECR_REPO: zenith/checkout
    steps:
      # FIX A (1/2): without checkout the workspace is empty.
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1

      # FIX B: short-lived credentials from OIDC instead of stored keys.
      - id: aws
        uses: aws-actions/configure-aws-credentials@45666896f5d8e0f10ae255413f3a4cdd03bdc8f5 # v6.3.1
        with:
          role-to-assume: ${{ vars.AWS_PUBLISH_ROLE_ARN }}
          role-session-name: gha-${{ github.run_id }}-${{ github.run_attempt }}
          aws-region: ${{ env.AWS_REGION }}

      # Login BEFORE the build: private base images and the push both need it.
      - name: Log in to ECR
        id: ecr
        run: |
          registry="${{ steps.aws.outputs.aws-account-id }}.dkr.ecr.${AWS_REGION}.amazonaws.com"
          aws ecr get-login-password --region "$AWS_REGION" \
            | docker login --username AWS --password-stdin "$registry"
          echo "image=${registry}/${ECR_REPO}:sha-${GITHUB_SHA::7}" >> "$GITHUB_OUTPUT"

      # FIX A (2/2): the Dockerfile lives in app/; build that context explicitly.
      # The image goes to the local daemon only; nothing is pushed yet.
      - name: Build
        run: docker build -f app/Dockerfile -t "${{ steps.ecr.outputs.image }}" app/

      - uses: aquasecurity/setup-trivy@81e514348e19b6112ce2a7e3ecbafe19c1e1f567 # v0.3.1
        with:
          version: v0.76.2

      # Unchanged command. It works now because the image exists locally.
      # No continue-on-error: HIGH/CRITICAL findings stop the job here.
      - name: Trivy scan (blocking gate)
        run: |
          trivy image --exit-code 1 --severity HIGH,CRITICAL --ignore-unfixed \
            "${{ steps.ecr.outputs.image }}"

      # Reached only if the scan passed: an unscanned image never lands in ECR.
      - name: Push
        run: docker push "${{ steps.ecr.outputs.image }}"
```

The repository and the role referenced here exist and are used by the real
pipeline: the ECR repository `zenith/checkout` and the role `zenith-gha-ecr-publish`,
both created by `bootstrap/` (see [`plans/bootstrap.txt`](../plans/bootstrap.txt)).
