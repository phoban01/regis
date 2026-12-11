# shellcheck shell=bash
# regis shell integration for bash.
#
# Loaded automatically in every pane regis opens. To guard kubectl in all your
# shells as well, add this to your .bashrc:   eval "$(regis init bash)"

[ -n "$REGIS_DIR" ] || return 0

regis()   { command "$REGIS_DIR/bin/regis" "$@"; }
kubectl() { command "$REGIS_DIR/shims/kubectl" "$@"; }
if command -v helm >/dev/null 2>&1; then helm() { command "$REGIS_DIR/shims/helm" "$@"; }; fi

# Scripts started from this pane find the guard first on PATH too.
if [ -n "$REGIS_PANE" ] && [ -d "$REGIS_PANE/bin" ]; then
  case ":$PATH:" in ":$REGIS_PANE/bin:"*) ;; *) PATH="$REGIS_PANE/bin:$PATH" ;; esac
fi

type k  >/dev/null 2>&1 || alias k=kubectl
type kx >/dev/null 2>&1 || kx() { regis ctx "$@"; }
type kn >/dev/null 2>&1 || kn() { regis ns "$@"; }

_regis_prompt() {
  REGIS_PS=""
  # A tool that isn't kubectl (kind, gcloud, kubectx…) changed what this pane
  # points at: have regis catch up before the prompt claims anything.
  # This shell is the one at the prompt: that is how the pane is known to be open.
  [ -r "$REGIS_PANE/meta" ] && echo $$ >|"$REGIS_PANE/shell.pid"
  if [ -r "$REGIS_PANE/meta" ] && [ -r "$REGIS_PANE/kubeconfig" ] &&
    [ "$(<"$REGIS_PANE/kubeconfig")" != "$(cat "$REGIS_PANE/kubeconfig.seen" 2>/dev/null)" ]; then
    command "$REGIS_DIR/bin/regis" sync
  elif [ -z "$REGIS_PANE" ] && [ -n "$REGIS_STRICT_KUBECONFIG" ] && [ -s "$REGIS_STRICT_KUBECONFIG" ]; then
    # Strict panes: a tool wrote a new cluster where KUBECONFIG points here.
    # Have regis move it into your real kubeconfig.
    command "$REGIS_DIR/bin/regis" sync
  fi
  [ "$REGIS_PROMPT" != off ] && [ -r "$REGIS_PANE/meta" ] || return 0
  # \001 and \002 mark what takes no room on the line. Unlike \[ and \] they
  # work from inside a variable, in every bash.
  local on=$'\001\033[' off=$'m\002' reset=$'\001\033[0m\002'
  # KUBECONFIG was pointed somewhere else in this shell. kubectl goes there now,
  # not to the pane's context, and the prompt must not claim otherwise.
  if [ "${KUBECONFIG%%:*}" != "$REGIS_PANE/kubeconfig" ]; then
    REGIS_PS="${on}33${off}⎈ KUBECONFIG set by hand${reset} "
    return 0
  fi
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
  REGIS_PS="${on}${color}${off}⎈ ${ctx}/${ns}${lock}${reset} "
}
case "$PROMPT_COMMAND" in *_regis_prompt*) ;; *) PROMPT_COMMAND="_regis_prompt${PROMPT_COMMAND:+;$PROMPT_COMMAND}" ;; esac
case "$PS1" in *REGIS_PS*) ;; *) PS1='${REGIS_PS}'"$PS1" ;; esac
