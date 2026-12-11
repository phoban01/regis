# rcfile for the bash that `regis enter` starts: your own setup, then regis.
# shellcheck disable=SC1091
[ -f "$HOME/.bashrc" ] && . "$HOME/.bashrc"
# Your .bashrc may export a KUBECONFIG of its own. This shell is the pane's,
# and the pane's is the one that makes it a pane on one cluster.
if [ -n "$REGIS_PANE" ] && [ -n "$REGIS_BASE_KUBECONFIG" ]; then
  export KUBECONFIG="$REGIS_PANE/kubeconfig:$REGIS_BASE_KUBECONFIG"
fi
. "$REGIS_DIR/shell/regis.sh"
