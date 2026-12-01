#!/usr/bin/env bash
set -Eeuo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
[[ "$(kubectl config current-context)" == urlshortener-eks ]] || { echo 'Wrong context' >&2; exit 1; }
manifest="${1:-deploy/aws-lab.json}"
fixture_dir="$root/.lab/eks/smoke"
[[ -s "$fixture_dir/.smoke.json" ]] || { echo 'Initialize the EKS smoke fixture first' >&2; exit 1; }
bash scripts/validate-release.sh "$manifest"
backend=$(jq -er '.backend.image' "$manifest")
frontend=$(jq -er '.frontend.image' "$manifest")
mkdir -p .lab/eks
exec 9>.lab/eks/promote.lock
flock -n 9 || { echo 'Another local promotion is running' >&2; exit 1; }
# Only use a previously verified deployed revision as recovery baseline.
previous=$(helm status urlshortener -n urlshortener-eks -o json)
[[ "$(jq -r '.info.status' <<< "$previous")" == deployed ]] || {
  echo 'Baseline Helm release is not deployed. Verify and repair it before promotion.' >&2
  exit 1
}
revision=$(jq -er '.version' <<< "$previous")
port=18082
pf_pid=''
cleanup() {
  if [[ -n "$pf_pid" ]]; then
    kill "$pf_pid" 2>/dev/null || true
    wait "$pf_pid" 2>/dev/null || true
  fi
}
trap cleanup EXIT
start_forward() {
  cleanup
  kubectl --context urlshortener-eks -n urlshortener-eks port-forward \
    --address 127.0.0.1 service/frontend "$port:80" > .lab/eks/promote-port-forward.log 2>&1 &
  pf_pid=$!
  for attempt in $(seq 1 30); do
    kill -0 "$pf_pid" 2>/dev/null || return 1
    if curl --silent --fail --max-time 3 "http://127.0.0.1:$port/healthz" >/dev/null; then
      return 0
    fi
    sleep 2
  done
  return 1
}
verify_release() {
  kubectl -n urlshortener-eks rollout status deployment/app --timeout=360s || return 1
  kubectl -n urlshortener-eks rollout status deployment/frontend --timeout=180s || return 1
  for pod in postgres-0 redis-0 kafka-0; do
    kubectl -n urlshortener-eks wait --for=condition=Ready "pod/$pod" --timeout=180s || return 1
  done
  start_forward || return 1
  APP_ROOT="$fixture_dir" bash "$root/scripts/smoke.sh" run "http://127.0.0.1:$port" || return 1
}
# Verify baseline, including fixture, before making any change.
verify_release || { echo 'Baseline verification failed; nothing upgraded' >&2; exit 1; }
cleanup
pf_pid=''
if helm upgrade urlshortener charts/url-shortener -n urlshortener-eks \
    --reuse-values --set-string backendImage="$backend",frontendImage="$frontend" \
    && verify_release; then
  echo "PASS EKS promotion from revision $revision"
else
  echo "FAIL candidate; recovering Helm revision $revision" >&2
  cleanup
  pf_pid=''
  if helm rollback urlshortener "$revision" -n urlshortener-eks && verify_release; then
    echo 'Previous application release verified; promotion remains failed' >&2
  else
    echo 'Recovery failed; inspect events, logs, schema and data dependencies' >&2
  fi
  exit 1
fi
