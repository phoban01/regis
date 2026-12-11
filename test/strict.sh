#!/usr/bin/env bash
# Strict panes, end to end: what a shell that isn't a regis pane can and can't
# do once `regis init` has run in it. Needs kubectl and jq; talks to no cluster.
#
#   test/strict.sh                    BASH_BIN=/bin/bash test/strict.sh
#
# The single-quoted lines are meant for the shell under test to expand.
# shellcheck disable=SC2016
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
export HOME="$T/home" XDG_STATE_HOME="$T/state" XDG_CONFIG_HOME="$T/config" REGIS_DIR="$here" NO_COLOR=1
unset REX_BLOCK REGIS_PANE REGIS_ORIGIN REGIS_BASE_KUBECONFIG REGIS_STRICT_KUBECONFIG KUBECONFIG
unset REGIS_STRICT_PANES REGIS_STRICT_OUTSIDE_REX REGIS_ALLOW_UNSCOPED
mkdir -p "$HOME/.kube"
BASE="$HOME/.kube/config"
PLACEHOLDER="$XDG_STATE_HOME/regis/strict/kubeconfig"
cat >"$BASE" <<'YAML'
apiVersion: v1
kind: Config
current-context: staging-eu
clusters:
- name: c
  cluster: {server: "https://127.0.0.1:1"}
users:
- name: u
  user: {token: t}
contexts:
- name: staging-eu
  context: {cluster: c, user: u}
- name: prod-eu
  context: {cluster: c, user: u}
- name: kind-dev
  context: {cluster: c, user: u}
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
# Run a line of bash in a shell set up the way .bashrc would set it up.
plain() { "$BASH_BIN" -c 'eval "$("$BASH_BIN" "$here/bin/regis" init bash)"; '"$1" 2>&1; }
export REAL BASH_BIN here

# 1. Without the setting, or outside Rex, or in a regis pane, init changes nothing.
check "off: no KUBECONFIG" "$(regis init bash | grep -c KUBECONFIG)" "0"
export REGIS_STRICT_PANES=1
check "on, outside Rex: no KUBECONFIG" "$(regis init bash | grep -c KUBECONFIG)" "0"
export REX_BLOCK=block:plain
mkdir -p "$T/pane" && printf 'context=kind-dev\nnamespace=default\n' >"$T/pane/meta"
check "on, in a regis pane: no KUBECONFIG" "$(REGIS_PANE="$T/pane" regis init bash | grep -c KUBECONFIG)" "0"

# 2. In a pane that isn't a regis pane, the shell loses sight of the kubeconfig.
check "placeholder is where KUBECONFIG points" "$(plain 'printf %s "$KUBECONFIG"')" "$PLACEHOLDER"
check "the real kubeconfig is remembered" "$(plain 'printf %s "$REGIS_BASE_KUBECONFIG"')" "$BASE"
check "a client that isn't guarded finds nothing" "$(plain '"$REAL" config get-contexts -o name | grep -c .')" "0"
check "zsh gets the same" "$(regis init zsh | grep -c "^export KUBECONFIG=")" "1"

# 3. The guard says so, for what you type and for what a script runs.
out=$(plain 'kubectl --context prod-eu get pods; echo "rc=$?"')
check "typed kubectl is refused" "$(printf '%s\n' "$out" | tail -n 1)" "rc=1"
check "…with the reason" "$(printf '%s\n' "$out" | grep -c "this isn't a regis pane")" "1"
check "…and the way out" "$(printf '%s\n' "$out" | grep -c 'regis ctx')" "1"
check "a script's kubectl meets the guard too" "$(plain 'env kubectl get pods' | grep -c 'regis ▸ blocked')" "1"
check "prod is never offered the one-command override" \
  "$(printf '%s\n' "$out" | grep -c REGIS_ALLOW_UNSCOPED)" "0"
check "a shared cluster is" \
  "$(plain 'kubectl --context staging-eu get pods' | grep -c REGIS_ALLOW_UNSCOPED)" "1"

# 4. Looking at the kubeconfig still works, and choosing a context goes through regis.
check "contexts can be listed" "$(plain 'kubectl config get-contexts -o name | sort | tr "\n" " "')" "kind-dev prod-eu staging-eu "
check "use-context on prod is refused" "$(plain 'kubectl config use-context prod-eu >/dev/null 2>&1; echo "rc=$?"')" "rc=1"
check "…and changes nothing" "$(base current-context)" "staging-eu"
check "use-context on a local cluster works" "$(plain 'kubectl config use-context kind-dev >/dev/null 2>&1; echo "rc=$?"')" "rc=0"
check "…in the real kubeconfig" "$(base current-context)" "kind-dev"
check "the placeholder was never created" "$([ -e "$PLACEHOLDER" ] && echo yes || echo no)" "no"

# 5. A tool that adds a cluster writes to the placeholder. regis moves it.
add() { # NAME
  "$REAL" config set-cluster "$1" --server=https://127.0.0.1:2 >/dev/null
  "$REAL" config set-credentials "$1" --token="$1-token" >/dev/null
  "$REAL" config set-context "$1" --cluster="$1" --user="$1" >/dev/null
  "$REAL" config use-context "$1" >/dev/null
}
export -f add
plain 'add kind-new; "$BASH_BIN" "$here/bin/regis" sync' >/dev/null
check "a new local cluster reaches the real kubeconfig" "$(base get-contexts -o name | grep -c '^kind-new$')" "1"
check "…with its credentials" "$(base view --raw -o 'jsonpath={.users[?(@.name=="kind-new")].user.token}')" "kind-new-token"
check "…and becomes current, as the tool meant" "$(base current-context)" "kind-new"
check "…and the placeholder is gone" "$([ -e "$PLACEHOLDER" ] && echo yes || echo no)" "no"
# The guard moves it too, so a script needn't wait for a prompt.
plain 'add prod-new; kubectl config current-context' >/dev/null
check "a new prod cluster reaches the real kubeconfig" "$(base get-contexts -o name | grep -c '^prod-new$')" "1"
check "…but is not switched to" "$(base current-context)" "kind-new"
check "…and stays out of reach" "$(plain 'kubectl --context prod-new get pods' | grep -c 'regis ▸ blocked')" "1"

# 6. A regis pane opened from here gets the real kubeconfig back.
out=$(plain '"$BASH_BIN" "$here/bin/regis" enter -c staging-eu -- "$BASH_BIN" -c "\"\$REAL\" config current-context; \"\$REAL\" config get-contexts -o name | grep -c ."')
check "a regis pane sees its context" "$(printf '%s\n' "$out" | sed -n 1p)" "staging-eu"
check "…and every context" "$(printf '%s\n' "$out" | sed -n 2p)" "5"

printf '%d/%d passed\n' "$pass" "$((pass + fail))"
[ "$fail" -eq 0 ]
