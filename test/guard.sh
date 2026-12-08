#!/usr/bin/env bash
# Checks how the guard judges commands. Needs no cluster: it builds a
# kubeconfig with one context per tier and only asks the guard to explain.
#   test/guard.sh            run with the default bash
#   BASH_BIN=/bin/bash test/guard.sh
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
export KUBECONFIG="$tmp/config" XDG_STATE_HOME="$tmp/state" XDG_CONFIG_HOME="$tmp/cfg" NO_COLOR=1
unset REGIS_PANE REGIS_ORIGIN REGIS_BASE_KUBECONFIG REX_BLOCK
for c in kind-dev staging-eu prod-eu non-prod-us; do
  kubectl config set-context "$c" --cluster c --user u >/dev/null
done
regis() { "${BASH_BIN:-bash}" "$here/bin/regis" "$@"; }
fail=0 n=0
# expect CONTEXT CLASS DECISION -- TOOL ARGS…
expect() {
  local ctx=$1 class=$2 decision=$3; shift 4
  local tool=$1; shift
  local out; out=$(regis guard --explain "$tool" --context "$ctx" "$@" 2>&1)
  [ "$tool" = helm ] && out=$(regis guard --explain helm --kube-context "$ctx" "$@" 2>&1)
  n=$((n+1))
  case "$out" in
    *"class=$class "*"decision=$decision") ;;
    *) fail=$((fail+1)); printf 'FAIL [%s] %s %s\n     want class=%s decision=%s\n     got  %s\n' "$ctx" "$tool" "$*" "$class" "$decision" "$out" ;;
  esac
}

# reads are never in the way, on any tier
for c in kind-dev staging-eu prod-eu; do
  expect $c read allow -- kubectl get pods -A
  expect $c read allow -- kubectl describe deploy api
  expect $c read allow -- kubectl logs -f api-1 -c main
  expect $c read allow -- kubectl rollout status deploy/api
  expect $c read allow -- kubectl auth can-i delete pods
  expect $c read allow -- kubectl diff -f x.yaml
  expect $c read allow -- kubectl apply -f x.yaml --dry-run=server
  expect $c read allow -- kubectl delete pod x --dry-run=client
  expect $c read allow -- kubectl port-forward svc/web 8080:80
  expect $c read allow -- helm list -A
  expect $c read allow -- helm upgrade api ./chart --dry-run
done

# local: anything goes
expect kind-dev destroy allow -- kubectl delete ns shop
expect kind-dev write   allow -- kubectl apply -f x.yaml
expect kind-dev destroy allow -- helm uninstall api

# shared: writes pass, destruction asks
expect staging-eu write   allow   -- kubectl apply -f x.yaml
expect staging-eu write   allow   -- kubectl exec -it api-1 -- sh
expect staging-eu write   allow   -- kubectl rollout restart deploy/api
expect staging-eu write   allow   -- kubectl scale deploy/api --replicas=3
expect staging-eu destroy confirm -- kubectl delete pod -l app=api
expect staging-eu destroy confirm -- kubectl -n shop delete deploy api
expect staging-eu destroy confirm -- kubectl drain node-1
expect staging-eu destroy confirm -- kubectl rollout undo deploy/api
expect staging-eu destroy confirm -- kubectl scale deploy/api --replicas=0
expect staging-eu destroy confirm -- kubectl scale deploy/api --replicas 0
expect staging-eu destroy confirm -- kubectl replace --force -f x.yaml
expect staging-eu destroy confirm -- kubectl apply --prune -f x.yaml
expect staging-eu destroy confirm -- helm uninstall api
expect staging-eu destroy confirm -- helm rollback api 3
expect staging-eu unknown allow   -- kubectl neat
expect non-prod-us write  allow   -- kubectl apply -f x.yaml

# prod: read-only until unlocked (nothing here is unlocked)
expect prod-eu write   deny -- kubectl apply -f x.yaml
expect prod-eu write   deny -- kubectl edit deploy api
expect prod-eu write   deny -- kubectl exec -it api-1 -- sh
expect prod-eu write   deny -- kubectl rollout restart deploy/api
expect prod-eu write   deny -- kubectl cordon node-1
expect prod-eu destroy deny -- kubectl delete pod x
expect prod-eu destroy deny -- kubectl delete pods --all -A
expect prod-eu write   deny -- helm upgrade api ./chart
expect prod-eu destroy deny -- helm uninstall api
expect prod-eu unknown deny -- kubectl some-plugin

# flags before the verb don't hide it
expect prod-eu destroy deny  -- kubectl --request-timeout 5s -n shop delete pod x
expect prod-eu read    allow -- kubectl -v 6 get pods
# arguments after -- belong to the program being run, not to kubectl
expect staging-eu write allow -- kubectl exec api-1 -- rm -rf --force /tmp/x

# kubeconfig edits are not cluster writes
expect prod-eu config allow -- kubectl config set-context --current --namespace=x

# an explicit pin beats the name
regis tier set staging-eu prod >/dev/null 2>&1
expect staging-eu write deny -- kubectl apply -f x.yaml
REGIS_READ_VERBS="neat tree" expect staging-eu read allow -- kubectl tree deploy api

echo "$((n - fail))/$n passed"
exit $((fail > 0))
