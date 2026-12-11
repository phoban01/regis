# regis shell integration for zsh.
#
# Loaded automatically in every pane regis opens. To guard kubectl in all your
# shells as well, add this to your .zshrc:   eval "$(regis init zsh)"
#
#   REGIS_PROMPT=off     don't touch the prompt
#   REGIS_PROMPT=left    show the target before the prompt instead of at the right

[[ -n $REGIS_DIR ]] || return 0

# Interactive kubectl/helm always go through the guard, whatever PATH says.
# Written with `function`: an alias of the same name (alias kubectl=kubecolor)
# would otherwise be expanded here and stop this whole file from loading. Such
# an alias still wins when you type the name; what it runs finds the guard on
# the pane's PATH.
function regis   { command $REGIS_DIR/bin/regis "$@" }
function kubectl { command $REGIS_DIR/shims/kubectl "$@" }
if (( $+commands[helm] )); then function helm { command $REGIS_DIR/shims/helm "$@" }; fi

# Scripts started from this pane find the guard first on PATH too.
if [[ -n $REGIS_PANE && -d $REGIS_PANE/bin ]]; then
  path=($REGIS_PANE/bin ${path:#$REGIS_PANE/bin})
fi

# Short names, unless you already use them for something else.
(( $+aliases[k]  || $+functions[k]  || $+commands[k]  )) || alias k=kubectl
(( $+aliases[kx] || $+functions[kx] || $+commands[kx] )) || function kx { regis ctx "$@" }
(( $+aliases[kn] || $+functions[kn] || $+commands[kn] )) || function kn { regis ns "$@" }
(( $+functions[compdef] )) && compdef k=kubectl 2>/dev/null

# The prompt shows what this pane points at, read fresh from the pane's state.
zmodload zsh/datetime 2>/dev/null
typeset -g REGIS_PS=""
# Reads the pane's state into REGIS_PS. With an argument it only reads, and
# starts nothing: that is how the signal handler below calls it.
_regis_segment() {
  REGIS_PS=""
  [[ $REGIS_PROMPT != off && -r $REGIS_PANE/meta ]] || return 0
  # KUBECONFIG was pointed somewhere else in this shell. kubectl goes there now,
  # not to the pane's context, and the prompt must not claim otherwise.
  if [[ ${KUBECONFIG%%:*} != $REGIS_PANE/kubeconfig ]]; then
    REGIS_PS="%F{yellow}⎈ KUBECONFIG set by hand%f"
    return 0
  fi
  local k v ctx ns tier until color=yellow lock=""
  while IFS='=' read -r k v; do
    case $k in
      context) ctx=$v ;; namespace) ns=$v ;; tier) tier=$v ;; unlock_until) until=$v ;;
    esac
  done < $REGIS_PANE/meta
  [[ -n $ctx ]] || return 0
  case $tier in prod) color=red ;; local) color=green ;; esac
  if [[ $tier == prod ]]; then
    if [[ -n $until ]] && (( until > EPOCHSECONDS )); then
      lock=" %B%F{red}WRITE $(( (until - EPOCHSECONDS + 59) / 60 ))m%f%b"
    else
      lock=" %F{red}read-only%f"
      # The unlock ran out: put the pane's label and colour back.
      [[ -n $until && -z $1 ]] && command $REGIS_DIR/bin/regis lock 2>/dev/null
    fi
  fi
  REGIS_PS="%F{$color}⎈ ${ctx//\%/%%}%f%F{8}/%f${ns//\%/%%}${lock}"
}

_regis_precmd() {
  if [[ -r $REGIS_PANE/meta ]]; then
    # This shell is the one at the prompt: regis signals it when the pane changes.
    print -r -- $$ >| $REGIS_PANE/shell.pid
    # A tool that isn't kubectl (kind, gcloud, kubectx…) changed what this pane
    # points at, or its kubeconfig is gone: have regis catch up before the
    # prompt claims anything.
    [[ -r $REGIS_PANE/kubeconfig &&
      "$(<$REGIS_PANE/kubeconfig)" == "$(cat $REGIS_PANE/kubeconfig.seen 2>/dev/null)" ]] ||
      command $REGIS_DIR/bin/regis sync
  elif [[ -n $REGIS_STRICT_KUBECONFIG && -s $REGIS_STRICT_KUBECONFIG ]]; then
    # Strict panes: a tool wrote a new cluster where KUBECONFIG points here.
    # Have regis move it into your real kubeconfig.
    command $REGIS_DIR/bin/regis sync
  fi
  _regis_segment
  [[ -n $REGIS_PS ]] || return 0
  if [[ $REGIS_PROMPT == left ]]; then
    [[ $PROMPT == '${REGIS_PS} '* ]] || PROMPT='${REGIS_PS} '$PROMPT
  else
    [[ $RPROMPT == '${REGIS_PS}'* ]] || RPROMPT='${REGIS_PS}'$RPROMPT
  fi
}

# A switch made from a popup, or by an unlock running in another pane, happens
# outside this shell. regis sends WINCH when it does one, and the prompt is
# redrawn where it stands, with whatever you have typed left as it was.
if [[ -z $_REGIS_WINCH ]]; then
  typeset -g _REGIS_WINCH=1
  (( $+functions[TRAPWINCH] )) && functions[_regis_prev_winch]=$functions[TRAPWINCH]
  TRAPWINCH() {
    (( $+functions[_regis_prev_winch] )) && _regis_prev_winch "$@"
    _regis_segment quiet
    zle && zle reset-prompt
    return 0
  }
fi
setopt prompt_subst
autoload -Uz add-zsh-hook
add-zsh-hook precmd _regis_precmd
