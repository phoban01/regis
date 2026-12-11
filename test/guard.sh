#!/usr/bin/env bash
# Checks how the guard judges commands. Needs kubectl but no cluster: it
# builds a kubeconfig with one context per tier and only asks the guard to
# explain.
#   test/guard.sh            run with the default bash
#   BASH_BIN=/bin/bash test/guard.sh
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
export KUBECONFIG="$tmp/config" XDG_STATE_HOME="$tmp/state" XDG_CONFIG_HOME="$tmp/cfg" NO_COLOR=1
unset REGIS_PANE REGIS_ORIGIN REGIS_BASE_KUBECONFIG REX_BLOCK HELM_KUBECONTEXT HELM_KUBEAPISERVER HELM_NAMESPACE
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
    *"class=$class "*"decision=$decision" | *"class=$class "*"decision=$decision reason="*) ;;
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

# tab completion asks the cluster for names; it must work on a locked pane
expect prod-eu read allow -- kubectl __complete get pods ""
# a flag between a verb and its subcommand doesn't hide the subcommand
expect prod-eu write   deny  -- kubectl rollout --timeout=30s restart deploy/api
expect prod-eu destroy deny  -- kubectl rollout -v 5 undo deploy/api
expect prod-eu read    allow -- kubectl rollout -v 5 status deploy/api
expect prod-eu write   deny  -- kubectl rollout -v 5 deploy/api
expect prod-eu write   deny  -- kubectl auth --as bob reconcile -f x.yaml
expect prod-eu read    allow -- kubectl auth --as bob can-i delete pods
expect prod-eu read    allow -- kubectl config -v 5 view
expect prod-eu config  allow -- kubectl config --user u use-context staging-eu
# of two --dry-run flags the last one counts, as it does to kubectl
expect prod-eu write   deny  -- kubectl apply -f x.yaml --dry-run=client --dry-run=none
expect prod-eu read    allow -- kubectl apply -f x.yaml --dry-run=none --dry-run=server

# kubeconfig edits are not cluster writes
expect prod-eu config allow -- kubectl config set-context --current --namespace=x

# three panes to judge from, and two kubeconfigs of someone's own
mkdir -p "$tmp/pane-local" "$tmp/pane-prod" "$tmp/pane-unlocked"
printf 'context=kind-dev\nnamespace=default\ntier=local\nbase=%s\n' "$tmp/config" >"$tmp/pane-local/meta"
printf 'context=prod-eu\nnamespace=default\ntier=prod\nbase=%s\n' "$tmp/config" >"$tmp/pane-prod/meta"
printf 'context=prod-eu\nnamespace=default\ntier=prod\nbase=%s\nunlock_until=%s\n' "$tmp/config" "$(($(date +%s) + 600))" >"$tmp/pane-unlocked/meta"
KUBECONFIG="$tmp/other" kubectl config set-context prod-eu --cluster c --user u >/dev/null
KUBECONFIG="$tmp/other" kubectl config use-context prod-eu >/dev/null
KUBECONFIG="$tmp/kind" kubectl config set-context kind-dev --cluster c --user u >/dev/null
KUBECONFIG="$tmp/kind" kubectl config use-context kind-dev >/dev/null
# want DECISION[ reason=…] -- TOOL ARGS…   judged as given, with the caller's environment
want() {
  local decision=$1; shift 2
  local out; out=$(regis guard --explain "$@" 2>&1)
  n=$((n+1))
  case "$out" in
    *"decision=$decision" | *"decision=$decision reason="*) ;;
    *) fail=$((fail+1)); printf 'FAIL %s\n     want decision=%s\n     got  %s\n' "$*" "$decision" "$out" ;;
  esac
}
# pane NAME want …   as inside that pane: its state, and its kubeconfig first
pane() {
  local p="$tmp/pane-$1"; shift
  REGIS_PANE="$p" KUBECONFIG="$p/kubeconfig:$tmp/config" "$@"
}

# a cluster named directly is judged by that name too, and is never local
expect kind-dev   destroy deny    -- kubectl --cluster prod-eu delete pod x
expect kind-dev   destroy deny    -- kubectl delete pod x --cluster=prod-eu
expect kind-dev   destroy deny    -- kubectl delete pod x --server https://api.prod.example.com
expect kind-dev   destroy confirm -- kubectl --server https://10.0.0.1:6443 delete pod x
expect kind-dev   destroy confirm -- kubectl -s https://10.0.0.1:6443 delete pod x
expect kind-dev   destroy confirm -- kubectl delete pod x --cluster staging-eu
expect kind-dev   write   deny    -- helm upgrade api ./chart --kube-apiserver https://api.prod.example.com
expect staging-eu write   allow   -- kubectl --cluster staging-eu apply -f x.yaml
# …whichever of two such flags looks like prod counts, and so does one with no context beside it
expect staging-eu destroy deny    -- kubectl --server https://api.prod.example.com --cluster staging-eu delete pod x
KUBECONFIG=/dev/null want deny    -- kubectl --server https://api.prod.example.com --token x delete pod x
KUBECONFIG=/dev/null want confirm -- kubectl --server https://10.0.0.1:6443 --token x delete pod x
# helm takes its context and server from the environment as well
HELM_KUBECONTEXT=prod-eu want deny -- helm upgrade api ./chart
HELM_KUBECONTEXT=prod-eu want allow -- helm --kube-context kind-dev upgrade api ./chart
HELM_KUBEAPISERVER=https://api.prod.example.com want deny -- helm --kube-context kind-dev upgrade api ./chart

# asking for help is not doing it
expect prod-eu read allow -- kubectl delete --help
expect prod-eu read allow -- kubectl apply -h
expect prod-eu read allow -- helm uninstall --help
expect prod-eu write deny -- kubectl exec api-1 -- ls --help
# a flag regis doesn't know, with a value, doesn't hide a delete behind it
expect staging-eu destroy confirm -- kubectl --some-new-flag value delete pod x
expect staging-eu destroy confirm -- helm --some-new-flag value uninstall api
expect prod-eu    read    allow   -- kubectl --kuberc /tmp/x get pods

# in a pane a command is judged by where it will really run
pane local    want allow   -- kubectl delete pod x
pane prod     want deny    -- kubectl delete pod x
pane unlocked want confirm -- kubectl delete pod x
pane unlocked want allow   -- kubectl apply -f x.yaml
# …a command that brings its own kubeconfig is judged by that file's context
pane local    want deny    -- kubectl --kubeconfig "$tmp/other" delete pod x
pane local    want deny    -- kubectl --kubeconfig="$tmp/other" delete pod x
pane prod     want allow   -- kubectl --kubeconfig "$tmp/kind" delete pod x
# …and so is one started with KUBECONFIG pointed somewhere else
REGIS_PANE="$tmp/pane-local" KUBECONFIG="$tmp/other" want deny  -- kubectl delete pod x
REGIS_PANE="$tmp/pane-prod"  KUBECONFIG="$tmp/kind"  want allow -- kubectl delete pod x
# …an unlock is for the pane's own context, reached the pane's own way
pane unlocked want deny -- kubectl --kubeconfig "$tmp/other" delete pod x
REGIS_PANE="$tmp/pane-unlocked" KUBECONFIG="$tmp/other" want deny -- kubectl delete pod x
pane unlocked want deny -- kubectl --cluster prod-us delete pod x --context staging-eu
pane unlocked want deny -- kubectl --cluster staging-eu apply -f x.yaml
pane unlocked want deny -- kubectl --server https://10.1.2.3:6443 apply -f x.yaml

# names that end in prod are prod; ones that only contain the letters are not
tiers=""
for c in acmeprod eu1prod myProd prod-eu k8s-prd production-1 live-eu canon-prod knot-prod product-dev nonprod-eu pre-production olive kind-dev; do
  tiers="$tiers$c=$(regis tier "$c") "
done
n=$((n+1))
want_tiers="acmeprod=prod eu1prod=prod myProd=prod prod-eu=prod k8s-prd=prod production-1=prod live-eu=prod canon-prod=prod knot-prod=prod product-dev=shared nonprod-eu=shared pre-production=shared olive=shared kind-dev=local "
[ "$tiers" = "$want_tiers" ] || { fail=$((fail+1)); printf 'FAIL tiers\n     want %s\n     got  %s\n' "$want_tiers" "$tiers"; }

# strict panes: inside Rex, outside a regis pane, only local clusters are in reach
export REX_BLOCK=block:test REGIS_STRICT_PANES=1
want "deny reason=strict-panes" -- kubectl --context prod-eu get pods
want "deny reason=strict-panes" -- kubectl --context staging-eu get pods
want "deny reason=strict-panes" -- kubectl --context staging-eu apply -f x.yaml
want "deny reason=strict-panes" -- helm --kube-context prod-eu list
want "deny reason=strict-panes" -- kubectl get pods                       # no context at all
want "deny reason=strict-panes" -- kubectl --kubeconfig "$tmp/other" get pods
want "allow"                    -- kubectl --context kind-dev get pods
want "allow"                    -- kubectl --context kind-dev delete ns shop
want "allow"                    -- helm --kube-context kind-dev uninstall api
# …a cluster named directly can't be judged, so it is refused
want "deny reason=strict-panes" -- kubectl --server https://10.0.0.1 get pods
want "deny reason=strict-panes" -- kubectl -s https://10.0.0.1 --context kind-dev get pods
want "deny reason=strict-panes" -- kubectl --context kind-dev --cluster other get pods
# …what never talks to a cluster runs anyway
want "allow" -- kubectl version --client
want "allow" -- kubectl --context prod-eu get pods --help
want "allow" -- kubectl kustomize ./overlay
want "allow" -- helm template api ./chart
want "allow" -- helm repo update
# …kubeconfig entries can be looked at and edited, but a context is chosen with regis
want "allow"                    -- kubectl config get-contexts
want "allow"                    -- kubectl config set-context x --cluster c --user u
want "allow"                    -- kubectl config use-context kind-dev
want "deny reason=strict-panes" -- kubectl config use-context prod-eu
want "deny reason=strict-panes" -- kubectl config use-context staging-eu
# …one command at a time can be let through, with the tier's own rules, never on prod
REGIS_ALLOW_UNSCOPED=1 want "allow"                    -- kubectl --context staging-eu get pods
REGIS_ALLOW_UNSCOPED=1 want "allow"                    -- kubectl --context staging-eu apply -f x.yaml
REGIS_ALLOW_UNSCOPED=1 want "confirm"                  -- kubectl --context staging-eu delete pod x
REGIS_ALLOW_UNSCOPED=1 want "deny reason=strict-panes" -- kubectl --context prod-eu get pods
REGIS_ALLOW_UNSCOPED=1 want "deny reason=strict-panes" -- kubectl --server https://10.0.0.1 get pods
# …"all" closes local clusters off too
REGIS_STRICT_PANES=all want "deny reason=strict-panes" -- kubectl --context kind-dev get pods
REGIS_STRICT_PANES=all want "deny reason=strict-panes" -- kubectl config use-context kind-dev
REGIS_STRICT_PANES=all REGIS_ALLOW_UNSCOPED=1 want "allow" -- kubectl --context kind-dev delete ns shop
REGIS_STRICT_PANES=all REGIS_ALLOW_UNSCOPED=1 want "deny reason=strict-panes" -- kubectl --context prod-eu get pods
# …a regis pane is judged the way it always was
pane prod  want "allow"                   -- kubectl get pods
pane prod  want "deny reason=prod-locked" -- kubectl delete pod x
pane local want "allow"                   -- kubectl --context staging-eu get pods
# …and so is everything outside Rex, unless you ask for it there too
unset REX_BLOCK
want "allow"                    -- kubectl --context prod-eu get pods
REGIS_STRICT_OUTSIDE_REX=1 want "deny reason=strict-panes" -- kubectl --context prod-eu get pods
unset REGIS_STRICT_PANES

# an explicit pin beats the name
regis tier set staging-eu prod >/dev/null 2>&1
expect staging-eu write deny -- kubectl apply -f x.yaml
REGIS_READ_VERBS="neat tree" expect staging-eu read allow -- kubectl tree deploy api

echo "$((n - fail))/$n passed"
exit $((fail > 0))
