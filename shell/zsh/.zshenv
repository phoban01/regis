# regis starts zsh with ZDOTDIR pointing here so it can add the k8s layer
# after your own startup files. This file hands over to your real .zshenv.
_regis_zdotdir=$ZDOTDIR
if [[ -n $REGIS_ZDOTDIR_UNSET ]]; then unset ZDOTDIR; else ZDOTDIR=$REGIS_USER_ZDOTDIR; fi
[[ -f ${ZDOTDIR:-$HOME}/.zshenv ]] && source ${ZDOTDIR:-$HOME}/.zshenv
# Your .zshenv may have set ZDOTDIR itself; .zshrc below needs to know.
if (( ${+ZDOTDIR} )); then REGIS_USER_ZDOTDIR=$ZDOTDIR; unset REGIS_ZDOTDIR_UNSET
else export REGIS_ZDOTDIR_UNSET=1; fi
ZDOTDIR=$_regis_zdotdir
unset _regis_zdotdir
