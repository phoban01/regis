#!/usr/bin/env bash
# What regis does when another tool writes to a pane's kubeconfig, the way
# kind, gcloud or kubectx do. Needs kubectl and jq; talks to no cluster.
#
#   test/adopt.sh                    BASH_BIN=/bin/bash test/adopt.sh
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
BASH_BIN=${BASH_BIN:-bash}
regis() { "$BASH_BIN" "$here/bin/regis" "$@"; }

# The real kubectl, not a guard shim that an enclosing regis pane put on PATH.
REAL=""
IFS=: read -r -a dirs <<<"$PATH"
for d in "${dirs[@]}"; do
  if [ -x "$d/kubectl" ] && [ ! -e "$d/.regis-shims" ]; then
    REAL="$d/kubectl"
    break
  fi
done
[ -n "$REAL" ] || { echo "kubectl is needed for this test"; exit 1; }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" XDG_STATE_HOME="$T/state" XDG_CONFIG_HOME="$T/config" REGIS_DIR="$here"
unset REX_BLOCK REGIS_PANE REGIS_ORIGIN REGIS_BASE_KUBECONFIG KUBECONFIG
mkdir -p "$HOME/.kube"
BASE="$HOME/.kube/config"
cat >"$BASE" <<'YAML'
apiVersion: v1
kind: Config
current-context: staging-eu
clusters:
- name: staging-eu
  cluster: {server: "https://127.0.0.1:1"}
users:
- name: staging-eu
  user: {token: staging-token}
contexts:
- name: staging-eu
  context: {cluster: staging-eu, user: staging-eu, namespace: shop}
YAML

pass=0 fail=0
check() { # NAME GOT WANT
  if [ "$2" = "$3" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"
  fi
}
base() { "$REAL" config --kubeconfig "$BASE" "$@" 2>/dev/null; }
field() { sed -n "s/.* $1=\([^ ]*\).*/\1/p"; }
explain() { "$BASH_BIN" "$here/bin/regis" guard --explain "$@" 2>/dev/null; }
export -f explain
export REAL BASH_BIN here T

# 1. A tool adds a cluster and switches to it, without going through the guard.
add() {
  "$REAL" config set-cluster prod-eu --server=https://127.0.0.1:2 >/dev/null
  "$REAL" config set-credentials prod-eu --token=prod-token >/dev/null
  "$REAL" config set-context prod-eu --cluster=prod-eu --user=prod-eu >/dev/null
  "$REAL" config use-context prod-eu >/dev/null
  explain kubectl delete pod x
  cp "$REGIS_PANE/kubeconfig" "$T/overlay-after"
}
export -f add
out=$(regis enter -c staging-eu -- "$BASH_BIN" -c add 2>/dev/null)
check "guard follows the tool's switch: context" "$(printf '%s\n' "$out" | field context)" "prod-eu"
check "guard follows the tool's switch: decision" "$(printf '%s\n' "$out" | field decision)" "deny"
check "new context reaches the real kubeconfig" "$(base get-contexts -o name | sort | tr '\n' ' ')" "prod-eu staging-eu "
check "with its credentials" "$(base view --raw -o 'jsonpath={.users[?(@.name=="prod-eu")].user.token}')" "prod-token"
check "shared current-context is untouched" "$(base current-context)" "staging-eu"
check "overlay keeps no credentials" "$(grep -c 'token' "$T/overlay-after")" "0"
check "overlay keeps no clusters" "$(jq -c '[.clusters, .users]' "$T/overlay-after")" "[null,null]"
check "previous kubeconfig is kept" \
  "$("$REAL" config --kubeconfig "$BASE.regis-backup" get-contexts -o name | tr '\n' ' ')" "staging-eu "

# 2. Another pane sees the new context.
out=$(regis enter -c staging-eu -- "$BASH_BIN" -c 'explain kubectl --context prod-eu apply -f x' 2>/dev/null)
check "other panes see it: tier" "$(printf '%s\n' "$out" | field tier)" "prod"

# 3. A tool rewrites the whole file, as kind does when it recreates a cluster
#    the pane is already on. The new entries must replace the old ones.
recreate() {
  cat >"$REGIS_PANE/kubeconfig" <<'YAML'
apiVersion: v1
kind: Config
current-context: staging-eu
clusters:
- name: staging-eu
  cluster: {server: "https://127.0.0.1:9"}
users:
- name: staging-eu
  user: {client-key-data: bmV3}
contexts:
- name: staging-eu
  context: {cluster: staging-eu, user: staging-eu}
YAML
  explain kubectl delete pod x
  cp "$REGIS_PANE/kubeconfig" "$T/overlay-after"
}
export -f recreate
out=$(regis enter -c staging-eu -- "$BASH_BIN" -c recreate 2>/dev/null)
check "recreated cluster: pane stays on it" "$(printf '%s\n' "$out" | field context)" "staging-eu"
check "recreated cluster: new server" \
  "$(base view -o 'jsonpath={.clusters[?(@.name=="staging-eu")].cluster.server}')" "https://127.0.0.1:9"
check "recreated cluster: old credential gone" \
  "$(base view --raw -o 'jsonpath={.users[?(@.name=="staging-eu")].user.token}')" ""
check "recreated cluster: new credential" \
  "$(base view --raw -o 'jsonpath={.users[?(@.name=="staging-eu")].user.client-key-data}')" "bmV3"
check "recreated cluster: others survive" "$(base get-contexts -o name | sort | tr '\n' ' ')" "prod-eu staging-eu "
check "recreated cluster: overlay is clean" "$(jq -c '[.clusters, .users]' "$T/overlay-after" 2>/dev/null)" "[null,null]"

# 4. Nothing to adopt: the real kubeconfig is not rewritten.
before=$(cksum <"$BASE")
regis enter -c staging-eu -n other -- "$BASH_BIN" "$here/bin/regis" sync >/dev/null 2>&1
check "plain switches leave the real kubeconfig alone" "$(cksum <"$BASE")" "$before"

# 5. A tool points the pane's own context at another cluster, as
#    `aws eks update-kubeconfig --alias` does. That is a change to the context,
#    not to the pane, so it must reach the real kubeconfig and not be undone.
repoint() {
  "$REAL" config set-cluster newcluster --server=https://127.0.0.1:7 >/dev/null
  "$REAL" config set-credentials newuser --token=new-token >/dev/null
  "$REAL" config set-context staging-eu --cluster=newcluster --user=newuser >/dev/null
  "$BASH_BIN" "$here/bin/regis" sync >/dev/null 2>&1
  "$REAL" config view --minify -o 'jsonpath={.clusters[0].cluster.server} {.contexts[0].context.namespace}'
}
export -f repoint
out=$(regis enter -c staging-eu -n mine -- "$BASH_BIN" -c repoint 2>/dev/null)
check "re-pointed context: the pane follows it, in its own namespace" "$out" "https://127.0.0.1:7 mine"
check "re-pointed context: the real kubeconfig has it" \
  "$(base view -o 'jsonpath={.contexts[?(@.name=="staging-eu")].context.cluster}/{.contexts[?(@.name=="staging-eu")].context.user}')" "newcluster/newuser"
check "re-pointed context: its own namespace is kept there" \
  "$(base view -o 'jsonpath={.contexts[?(@.name=="staging-eu")].context.namespace}')" "shop"

printf '%d/%d passed\n' "$pass" "$((pass + fail))"
[ "$fail" -eq 0 ]
