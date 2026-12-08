# Restore your ZDOTDIR for good, load your real .zshrc, then the k8s layer.
_regis_zdotdir=$ZDOTDIR
if [[ -n $REGIS_ZDOTDIR_UNSET ]]; then unset ZDOTDIR; else ZDOTDIR=$REGIS_USER_ZDOTDIR; fi
unset REGIS_USER_ZDOTDIR REGIS_ZDOTDIR_UNSET
# A system zshrc ran before this file and may have aimed your history at
# regis's startup directory. Point it back at yours.
[[ $HISTFILE == $_regis_zdotdir/* ]] && HISTFILE=${ZDOTDIR:-$HOME}/${HISTFILE:t}
unset _regis_zdotdir
[[ -f ${ZDOTDIR:-$HOME}/.zshrc ]] && source ${ZDOTDIR:-$HOME}/.zshrc
source $REGIS_DIR/shell/regis.zsh
