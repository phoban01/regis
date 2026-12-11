# shellcheck shell=bash
# regis shell integration for bash.
#
# Loaded automatically in every pane regis opens. To guard kubectl in all your
# shells as well, add this to your .bashrc:   eval "$(regis init bash)"

[ -n "$REGIS_DIR" ] || return 0

regis()   { command "$REGIS_DIR/bin/regis" "$@"; }
kubectl() { command "$REGIS_DIR/shims/kubectl" "$@"; }
if command -v helm >/dev/null 2>&1; then helm() { command "$REGIS_DIR/shims/helm" "$@"; }; fi

type k  >/dev/null 2>&1 || alias k=kubectl
type kx >/dev/null 2>&1 || kx() { regis ctx "$@"; }
type kn >/dev/null 2>&1 || kn() { regis ns "$@"; }

_regis_prompt() {
  REGIS_PS=""
  # A tool that isn't kubectl (kind, gcloud, kubectx…) changed what this pane
  # points at: have regis catch up before the prompt claims anything.
  if [ -r "$REGIS_PANE/meta" ] && [ -r "$REGIS_PANE/kubeconfig" ] &&
    [ "$(<"$REGIS_PANE/kubeconfig")" != "$(cat "$REGIS_PANE/kubeconfig.seen" 2>/dev/null)" ]; then
    command "$REGIS_DIR/bin/regis" sync
  elif [ -z "$REGIS_PANE" ] && [ -n "$REGIS_STRICT_KUBECONFIG" ] && [ -s "$REGIS_STRICT_KUBECONFIG" ]; then
    # Strict panes: a tool wrote a new cluster where KUBECONFIG points here.
    # Have regis move it into your real kubeconfig.
    command "$REGIS_DIR/bin/regis" sync
  fi
  [ "$REGIS_PROMPT" != off ] && [ -r "$REGIS_PANE/meta" ] || return 0
  local k v ctx ns tier until color=33 lock=""
  while IFS='=' read -r k v; do
    case $k in
      context) ctx=$v ;; namespace) ns=$v ;; tier) tier=$v ;; unlock_until) until=$v ;;
    esac
  done < "$REGIS_PANE/meta"
  [ -n "$ctx" ] || return 0
  case $tier in prod) color=31 ;; local) color=32 ;; esac
  if [ "$tier" = prod ]; then
    if [ -n "$until" ] && [ "$until" -gt "$(date +%s)" ]; then
      lock=" WRITE"
    else
      lock=" read-only"
      [ -n "$until" ] && command "$REGIS_DIR/bin/regis" lock 2>/dev/null
    fi
  fi
  REGIS_PS="\[\033[${color}m\]⎈ ${ctx}/${ns}${lock}\[\033[0m\] "
}
case "$PROMPT_COMMAND" in *_regis_prompt*) ;; *) PROMPT_COMMAND="_regis_prompt${PROMPT_COMMAND:+;$PROMPT_COMMAND}" ;; esac
case "$PS1" in *REGIS_PS*) ;; *) PS1='${REGIS_PS@P}'"$PS1" ;; esac
