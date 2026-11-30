#!/usr/bin/env bash
# Health gate after a promotion. Fails (non-zero) if the new version is not
# serving healthily in time; CI then runs scripts/rollback.sh.
#
#   scripts/health-gate.sh <staging|prod> <version> <sha256:digest>
#
# Real mode (CLUSTER_ENABLED=true; needs APP_URL):
#   1. send light smoke traffic to /api/checkout, which also feeds the canary analysis;
#   2. wait until /version reports <version> on 5 consecutive polls, meaning the
#      Rollout finished every canary step. An aborted canary keeps serving the old
#      version, so this times out and fails;
#   3. /healthz must return 200.
#   The CI never talks to the Kubernetes API. It checks what customers see,
#   through Cloudflare and the ALB.
#
# Mock mode (no cluster provisioned, README "Mocks"): verifies what Argo CD
# would apply. The overlay renders, every manifest is schema-valid (CRDs
# included), and the Rollout points at exactly the promoted digest.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

env="$(short_env "${1:?env}")"
version="${2:?version}"
digest="${3:?digest}"
timeout_s="${HEALTH_GATE_TIMEOUT:-1200}"

if [[ "${CLUSTER_ENABLED:-false}" != "true" ]]; then
  echo "::notice title=Health gate (MOCK)::No $env cluster is provisioned (plan-only). Checking the rendered desired state instead of the live service."
  rendered="$(mktemp -d)/rendered.yaml" # kubeconform only reads *.yaml files
  kubectl kustomize "$(overlay_dir "$env")" > "$rendered"
  image="$(yq 'select(.kind == "Rollout") | .spec.template.spec.containers[0].image' "$rendered")"
  echo "Rollout image: $image"
  [[ "$image" == *"@$digest" ]] || { echo "::error::rendered Rollout does not use $digest"; exit 1; }
  kubeconform -strict -summary \
    -schema-location default \
    -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
    "$rendered"
  echo "Mock health gate passed for $env: $version ($digest)"
  exit 0
fi

url="${APP_URL:?APP_URL is required in real mode}"
deadline=$((SECONDS + timeout_s))

# Background smoke traffic: one synthetic checkout every 2s for the canary analysis.
( while sleep 2; do
    curl -fsS -o /dev/null -X POST "$url/api/checkout" -H 'Content-Type: application/json' \
      -H 'User-Agent: zenith-health-gate' \
      -d '{"merchant_id":"m_healthgate","amount_cents":100,"currency":"EUR"}' || true
  done ) &
smoke_pid=$!
trap 'kill $smoke_pid 2>/dev/null || true' EXIT

ok=0
while ((SECONDS < deadline)); do
  served="$(curl -fsS --max-time 5 "$url/version" | jq -r .version 2>/dev/null || true)"
  if [[ "$served" == "$version" ]]; then
    ok=$((ok + 1))
    echo "version $served served ($ok/5)"
    ((ok >= 5)) && break
  else
    ok=0
    echo "waiting: serving '${served:-unreachable}', want $version ($((deadline - SECONDS))s left)"
  fi
  sleep 10
done
((ok >= 5)) || { echo "::error::$env did not converge to $version within ${timeout_s}s (canary aborted or stuck)"; exit 1; }

code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$url/healthz")"
[[ "$code" == "200" ]] || { echo "::error::$url/healthz returned $code"; exit 1; }
echo "Health gate passed for $env: $version ($digest)"
