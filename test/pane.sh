#!/usr/bin/env bash
# What a regis pane promises about itself: commands run where they are judged
# to run, the pane's state outlives a quiet fortnight, and nothing regis does
# for its own files leaks into your shell. Needs kubectl and jq; talks to no
# cluster.
#
#   test/pane.sh                    BASH_BIN=/bin/bash test/pane.sh
# shellcheck disable=SC2016,SC2089,SC2090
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
unset REX_BLOCK REX_SERVER REGIS_PANE REGIS_ORIGIN REGIS_BASE_KUBECONFIG KUBECONFIG ZDOTDIR PROMPT_COMMAND
unset HELM_KUBECONTEXT HELM_KUBEAPISERVER HELM_NAMESPACE
mkdir -p "$HOME/.kube" "$T/bin"
BASE="$HOME/.kube/config"
PANES="$XDG_STATE_HOME/regis/panes"

for c in staging-eu prod-eu; do
  "$REAL" config --kubeconfig "$BASE" set-cluster "$c" --server=https://127.0.0.1:1 >/dev/null
  "$REAL" config --kubeconfig "$BASE" set-context "$c" --cluster "$c" --user "$c" --namespace shop >/dev/null
done
"$REAL" config --kubeconfig "$BASE" set-context nouser --cluster staging-eu --namespace team >/dev/null
"$REAL" config --kubeconfig "$BASE" use-context staging-eu >/dev/null
# Two kubeconfigs of someone's own: a local cluster, and a prod one.
for c in kind-other prod-other; do
  "$REAL" config --kubeconfig "$T/$c" set-cluster "$c" --server=https://127.0.0.1:2 >/dev/null
  "$REAL" config --kubeconfig "$T/$c" set-context "$c" --cluster "$c" --user "$c" >/dev/null
  "$REAL" config --kubeconfig "$T/$c" use-context "$c" >/dev/null
done

# A kubectl that reaches no cluster: it says where it would have gone. The
# kubeconfig commands regis itself relies on go to the real one.
cat >"$T/bin/kubectl" <<EOF
#!/bin/sh
case " \$* " in *" config "*) exec "$REAL" "\$@" ;; esac
echo "RAN \$("$REAL" config current-context 2>/dev/null) umask=\$(umask)"
EOF
# A rex that lists one open block and can do nothing else.
cat >"$T/bin/rex" <<'EOF'
#!/bin/sh
case " $* " in *" block list "*) echo "block:listed-old" ;; esac
EOF
chmod +x "$T/bin/kubectl" "$T/bin/rex"
export PATH="$T/bin:$PATH"
K="$here/shims/kubectl"
export K T

pass=0 fail=0
check() { # NAME GOT WANT
  if [ "$2" = "$3" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"
  fi
}
in_pane() { regis enter -c staging-eu -- "$BASH_BIN" -c "$1" 2>&1; }

# 1. The pane's processes keep your umask; regis's own files are still private.
umask 022
check "umask in a pane" "$(in_pane 'umask')" "0022"
check "umask of a write from a pane" "$(in_pane '"$K" apply -f x.yaml')" "RAN staging-eu umask=0022"
check "pane state is private" "$(in_pane 'find "$REGIS_PANE/meta" -perm -go+r | wc -l | tr -d " "')" "0"

# 2. A command runs where it is judged to run. With KUBECONFIG pointed at
#    another file for one command, a read goes there, so a write must too.
check "write in a pane" "$(in_pane '"$K" apply -f x.yaml' | cut -d' ' -f1-2)" "RAN staging-eu"
check "read with its own KUBECONFIG" \
  "$(in_pane 'KUBECONFIG=$T/kind-other "$K" get pods' | cut -d' ' -f1-2)" "RAN kind-other"
check "write with its own KUBECONFIG" \
  "$(in_pane 'KUBECONFIG=$T/kind-other "$K" apply -f x.yaml' | cut -d' ' -f1-2)" "RAN kind-other"
check "delete with its own KUBECONFIG is judged as local" \
  "$(in_pane 'KUBECONFIG=$T/kind-other "$K" delete pod x' | cut -d' ' -f1-2)" "RAN kind-other"
out=$(in_pane 'KUBECONFIG=$T/prod-other "$K" apply -f x.yaml')
check "prod through its own KUBECONFIG is refused" "$(printf '%s' "$out" | grep -c 'regis ▸ blocked')" "1"
check "…and does not run" "$(printf '%s' "$out" | grep -c RAN)" "0"
out=$(in_pane '"$K" --kubeconfig "$T/prod-other" apply -f x.yaml')
check "prod through --kubeconfig is refused" "$(printf '%s' "$out" | grep -c 'regis ▸ blocked')" "1"
check "the pane's own kubeconfig with more appended still counts as the pane" \
  "$(in_pane 'KUBECONFIG=$KUBECONFIG:$T/kind-other "$K" apply -f x.yaml' | cut -d' ' -f1-2)" "RAN staging-eu"

# The overlay is what holds a pane on its context. If it goes missing the pane
# is put back, not left to follow the real kubeconfig's current context.
"$REAL" config --kubeconfig "$BASE" use-context prod-eu >/dev/null
out=$(in_pane 'rm "$REGIS_PANE/kubeconfig"; "$K" apply -f x.yaml')
check "a pane whose kubeconfig was removed is put back on its context" "$(printf '%s' "$out" | cut -d' ' -f1-2)" "RAN staging-eu"
"$REAL" config --kubeconfig "$BASE" use-context staging-eu >/dev/null

# A delete fed on standard input still gets its input after the preview.
out=$(in_pane 'printf "one\ntwo\n" | REGIS_ASSUME_YES=1 "$K" delete -f - 2>/dev/null; true')
check "delete -f - runs" "$(printf '%s' "$out" | grep -c RAN)" "1"
cat >"$T/bin/kubectl-count" <<EOF
#!/bin/sh
case " \$* " in *" config "*) exec "$REAL" "\$@" ;; *" get "*) exit 0 ;; esac
echo "STDIN \$(wc -l | tr -d ' ')"
EOF
chmod +x "$T/bin/kubectl-count"
mkdir -p "$T/count" && ln -sf "$T/bin/kubectl-count" "$T/count/kubectl"
out=$(PATH="$T/count:$PATH" in_pane 'printf "one\ntwo\n" | REGIS_ASSUME_YES=1 "$K" delete -f - 2>/dev/null')
check "…with its standard input intact" "$out" "STDIN 2"

# 3. An unlock stays in its pane: a tab opened from an unlocked pane is locked.
soon=$(($(date +%s) + 600))
E='"$BASH_BIN" "$REGIS_DIR/bin/regis" guard --explain kubectl apply -f x.yaml'
export E soon BASH_BIN
out=$(regis enter -c prod-eu --unlock-until "$soon" -- "$BASH_BIN" -c "$E" 2>&1)
d=${out##*decision=}
check "an unlocked pane allows the write" "${d%% *}" "allow"
out=$(echo "$E" | SHELL=$BASH_BIN regis enter -c prod-eu --unlock-until "$soon" -- \
  "$BASH_BIN" -c '"$BASH_BIN" "$REGIS_DIR/bin/regis" tab prod-eu' 2>/dev/null | grep decision=)
d=${out##*decision=}
check "a tab opened from it does not" "${d%% *}" "deny"

# A context with no user keeps its namespace.
check "context with no user" \
  "$(regis enter -c nouser -- "$BASH_BIN" -c 'jq -c ".contexts[0].context" "$REGIS_PANE/kubeconfig"' 2>&1)" \
  '{"cluster":"staging-eu","user":"","namespace":"team"}'

# 4. State is cleared for panes that have closed, and only for those.
rm -rf "$PANES"
long_ago=$(date -d '20 days ago' +%Y%m%d%H%M 2>/dev/null || date -v-20d +%Y%m%d%H%M)
sleep 30 &
alive=$!
true &
dead=$!
wait "$dead"
mk() { # NAME OLD? [FILE PID]
  mkdir -p "$PANES/$1"
  printf 'context=staging-eu\n' >"$PANES/$1/meta"
  [ $# -gt 2 ] && printf '%s\n' "$4" >"$PANES/$1/$3"
  [ "$2" = old ] && touch -t "$long_ago" "$PANES/$1"
}
mk closed-old old
mk exited-old old pid "$dead"
mk running-old old pid "$alive"
mk prompt-old old shell.pid "$alive"
mk listed-old old
mk closed-new new
in_pane 'true' >/dev/null
kill "$alive" 2>/dev/null
check "panes kept and cleared" "$(cd "$PANES" && printf '%s ' ./*-old ./*-new)" \
  "./listed-old ./prompt-old ./running-old ./closed-new "
check "a pane records its first process" "$(in_pane 'echo $$; cat "$REGIS_PANE/pid"' | uniq | wc -l | tr -d ' ')" "1"

# 5. Startup files that export KUBECONFIG don't take the pane off its cluster.
printf 'export KUBECONFIG=/somewhere/else\nPS1="$ "\n' >"$HOME/.bashrc"
cp "$HOME/.bashrc" "$HOME/.zshrc"
out=$(echo 'echo "KC=${KUBECONFIG%%:*}"' | SHELL=$BASH_BIN regis enter -c staging-eu 2>"$T/err")
check "bash: the pane's kubeconfig survives .bashrc" "$(printf '%s\n' "$out" | grep -c "^KC=$PANES/.*/kubeconfig\$")" "1"
check "bash: the prompt has no errors" "$(grep -ci 'bad substitution\|syntax error' "$T/err")" "0"
check "bash: the prompt names the pane" "$(grep -q '⎈ staging-eu/shop' "$T/err" && echo yes)" "yes"
out=$(printf '%s\n' 'export KUBECONFIG=/somewhere/else' 'true' | SHELL=$BASH_BIN regis enter -c staging-eu 2>&1)
check "bash: the prompt says when KUBECONFIG was changed by hand" "$(printf '%s' "$out" | grep -q 'KUBECONFIG set by hand' && echo yes)" "yes"
# …the status of your last command still reaches your own PROMPT_COMMAND, and
# a prompt that is rebuilt every time still gets the segment.
printf '%s\n' 'PROMPT_COMMAND='"'"'LAST=$?; PS1="[last=$LAST] "'"'" >"$HOME/.bashrc"
printf '%s\n' 'false' 'true' | SHELL=$BASH_BIN regis enter -c staging-eu >/dev/null 2>"$T/err"
check "bash: \$? reaches your PROMPT_COMMAND" "$(grep -q 'last=1' "$T/err" && echo yes)" "yes"
check "bash: a rebuilt prompt keeps the segment" "$(grep -q '⎈ staging-eu/shop.*last=1' "$T/err" && echo yes)" "yes"
# …and an alias called kubectl doesn't stop the shell integration loading.
printf '%s\n' 'shopt -s expand_aliases' 'alias kubectl=kubecolor' >"$HOME/.bashrc"
out=$(echo 'type -t kx' | SHELL=$BASH_BIN regis enter -c staging-eu 2>/dev/null)
check "bash: loads beside an alias named kubectl" "$out" "function"
if command -v zsh >/dev/null 2>&1; then
  printf '%s\n' 'export KUBECONFIG=/somewhere/else' 'alias kubectl=kubecolor' >"$HOME/.zshrc"
  out=$(echo 'print -r -- "KC=${KUBECONFIG%%:*} kx=${+functions[kx]} hook=${+functions[_regis_precmd]}"' |
    SHELL=$(command -v zsh) regis enter -c staging-eu 2>/dev/null)
  check "zsh: the pane's kubeconfig survives .zshrc" "$(printf '%s\n' "$out" | grep -c "^KC=$PANES/.*/kubeconfig ")" "1"
  check "zsh: loads beside an alias named kubectl" "$(printf '%s\n' "$out" | grep -c 'kx=1 hook=1')" "1"
fi

# 6. regis watch waits between runs, with or without a terminal, on any bash.
: >"$T/runs"
"$BASH_BIN" "$here/bin/regis" watch -n 0.5 -- sh -c 'echo run >>"$T/runs"' >/dev/null 2>&1 &
w=$!
sleep 3
kill "$w" 2>/dev/null
wait "$w" 2>/dev/null
runs=$(wc -l <"$T/runs" | tr -d ' ')
check "watch paces itself ($runs runs in 3s)" "$([ "$runs" -ge 2 ] && [ "$runs" -le 8 ] && echo ok)" "ok"


# 7. An option given without its value is an error, not a loop.
for c in 'watch -n' 'enter -c' 'tail -g'; do
  # shellcheck disable=SC2086
  "$BASH_BIN" "$here/bin/regis" $c >/dev/null 2>&1 &
  w=$!
  sleep 1
  if kill "$w" 2>/dev/null; then r=hung; else r=returned; fi
  wait "$w" 2>/dev/null
  check "regis $c with nothing after it" "$r" "returned"
done

printf '%d/%d passed\n' "$pass" "$((pass + fail))"
[ "$fail" -eq 0 ]
