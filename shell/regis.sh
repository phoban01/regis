# shellcheck shell=bash
# regis shell integration for bash.
#
# Loaded automatically in every pane regis opens. To guard kubectl in all your
# shells as well, add this to your .bashrc:   eval "$(regis init bash)"

[ -n "$REGIS_DIR" ] || return 0

# Written with `function`, so that an alias of the same name is left alone
# rather than expanded into the definition.
function regis   { command "$REGIS_DIR/bin/regis" "$@"; }
function kubectl { command "$REGIS_DIR/shims/kubectl" "$@"; }
if command -v helm >/dev/null 2>&1; then function helm { command "$REGIS_DIR/shims/helm" "$@"; }; fi

# Scripts started from this pane find the guard first on PATH too.
if [ -n "$REGIS_PANE" ] && [ -d "$REGIS_PANE/bin" ]; then
  case ":$PATH:" in ":$REGIS_PANE/bin:"*) ;; *) PATH="$REGIS_PANE/bin:$PATH" ;; esac
fi

type k  >/dev/null 2>&1 || alias k=kubectl
type kx >/dev/null 2>&1 || function kx { regis ctx "$@"; }
type kn >/dev/null 2>&1 || function kn { regis ns "$@"; }

_regis_segment() {
  REGIS_PS=""
  if [ -r "$REGIS_PANE/meta" ]; then
    # This shell is the one at the prompt: that is how the pane is known to be open.
    echo $$ >|"$REGIS_PANE/shell.pid"
    # A tool that isn't kubectl (kind, gcloud, kubectx…) changed what this pane
    # points at, or its kubeconfig is gone: have regis catch up before the
    # prompt claims anything.
    if [ ! -r "$REGIS_PANE/kubeconfig" ] ||
      [ "$(<"$REGIS_PANE/kubeconfig")" != "$(cat "$REGIS_PANE/kubeconfig.seen" 2>/dev/null)" ]; then
      command "$REGIS_DIR/bin/regis" sync
    fi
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
# Runs last of what you have in PROMPT_COMMAND, so that the status of your last
# command reaches the others untouched and a prompt that is rebuilt each time
# (starship and the like) gets the segment put back in front of it.
_regis_prompt() {
  local rc=$?
  _regis_segment
  # shellcheck disable=SC2016
  case "$PS1" in *'${REGIS_PS}'*) ;; *) PS1='${REGIS_PS}'"$PS1" ;; esac
  return $rc
}
# PROMPT_COMMAND is one string, or in newer bash it may be a list.
# shellcheck disable=SC2128,SC2178
case "$(declare -p PROMPT_COMMAND 2>/dev/null)" in
  *_regis_prompt*) ;;
  "declare -a"*) PROMPT_COMMAND+=(_regis_prompt) ;;
  *)
    # Trailing blanks and semicolons would leave an empty command before ours.
    while :; do
      case "$PROMPT_COMMAND" in
        *[\;\ ]) PROMPT_COMMAND=${PROMPT_COMMAND%?} ;;
        *$'\n') PROMPT_COMMAND=${PROMPT_COMMAND%?} ;;
        *) break ;;
      esac
    done
    PROMPT_COMMAND="${PROMPT_COMMAND:+$PROMPT_COMMAND;}_regis_prompt"
    ;;
esac
