# regis

A Kubernetes cockpit for [Rex](https://www.superlogical.com/rex/docs) that is
hard to hurt a cluster with.

It gives you the workflows of kubectx/kubens, stern, viddy and k9s from a few
keys, and wraps `kubectl` and `helm` in a guard that knows which clusters are
production. It is one directory: a Lua file for Rex and a bash script that does
the work. It needs only `kubectl`, `fzf` and `jq`.

## Install

```sh
git clone https://github.com/phoban01/regis ~/.config/rex/regis   # or symlink a checkout there
echo 'require("regis").setup{}' >> ~/.config/rex/init.lua
rex config reload
~/.config/rex/regis/bin/regis doctor           # checks what's installed
```

Do the same on any Rex host you open sessions on. The actions run where the
session lives, so each host needs the directory at `~/.config/rex/regis`.

## Keys

Everything sits behind `ctrl+a k`, and is in the command palette as "K8s: …".

| Key | Action | Replaces |
| --- | --- | --- |
| `c` | Switch this pane's context, or open one in a new tab | kubectx |
| `n` | Switch this pane's namespace | kubens |
| `g` | Browse a kind: describe, YAML, events, logs, shell, edit, restart, delete | k9s |
| `l` | Follow logs of pods and workloads together, in a pane below | stern |
| `w` | Watch a listing with changes highlighted, in a pane beside | viddy |
| `e` | Follow the namespace's events | |
| `s` | Shell into a pod | |
| `f` | Port-forward a service or pod | |
| `k` | Cockpit: explorer, events and a shell for one cluster, in one tab | |
| `t` | New tab on a cluster | |
| `9` | k9s, if installed (always read-only on prod) | |
| `u` / `U` | Unlock / lock writes on a prod context | |
| `space` | Menu of all of the above | |

The same commands work typed in a pane: `regis logs`, `regis get pods`,
`regis w deployments`, and `kx` / `kn` / `k` for context, namespace and kubectl.
Run `regis help` for the full list. Outside Rex they still work, in the
terminal you're in.

## How it keeps you safe

**A context belongs to a pane.** Choosing a context never edits your
kubeconfig. Each k8s pane gets a small overlay file that names its context and
namespace and sits ahead of your real kubeconfig in `$KUBECONFIG`. Switching in
one pane can't change what another pane, a script, or your editor is pointed
at. The overlay holds no credentials. It is kept for as long as the pane is
open, and cleared a couple of weeks after the pane has closed.

Tools that add a cluster from inside a pane (`kind create cluster`, `gcloud …
get-credentials`, `aws eks update-kubeconfig`) write to the first kubeconfig
file, which is the overlay. regis notices at the next prompt, moves the new
entries into your real kubeconfig so every pane can pick them, and keeps the
previous file as `config.regis-backup`. Only the pane you ran the tool in
switches to the new cluster. The same check runs before the guard judges a
command, so a switch made by something other than `kubectl` (a `kubectx`
binary, say) is never judged by the context the pane used to have.

**You can see where you are.** The pane's label and prompt show
`⎈ context/namespace`. Prod panes get a dark red background, and a brighter one
while writes are unlocked. In zsh the prompt is redrawn the moment any of that
changes, including from a picker, with what you've typed left in place. bash
shows it at the next prompt.

**Clusters have tiers**, decided by context name:

| Tier | Matches | Reads | Writes | Deletes |
| --- | --- | --- | --- | --- |
| `local` | kind, k3d, minikube, orbstack, docker-desktop… | run | run | run |
| `shared` | everything else | run | run | list what they'd hit, then ask |
| `prod` | a word ending in `prod`, `prd` or `production` (`prod-eu`, `acmeprod`), or `live` (not `non-prod`, `preprod`) | run | refused | refused |

`regis tier` shows how your contexts were classified. Pin one that the name
gets wrong with `regis tier set CONTEXT prod|shared|local`.

**Prod is read-only until you unlock it.** `regis unlock` asks you to type the
context name, then allows writes in that pane only, for 15 minutes. Deletes
still list their targets and ask. The unlock ends when the time runs out, when
you run `regis lock`, or when the pane switches context. A tab or pane opened
from an unlocked pane starts locked. The one exception is a shell into a pod
(`regis sh`), which is the unlocked pane's own command in a pane of its own.

**Confirmations need a person.** A delete on a shared or prod cluster from a
script or an agent, with no terminal to answer on, is refused. Set
`REGIS_ASSUME_YES=1` to allow it on shared clusters. Nothing overrides prod.

**Dry runs are reads.** `--dry-run=client|server` and `kubectl diff` pass on
every tier. So does anything with `--help`.

To see how any command would be judged without running it:

```sh
regis guard --explain kubectl --context prod-eu delete pod x
```

**A command is judged by where it will run.** That is the pane's context,
unless the command says otherwise: `--context`, a kubeconfig of its own
(`--kubeconfig other.yaml`, or `KUBECONFIG=other.yaml kubectl …`), or a cluster
named directly (`--cluster`, `--server`). helm's `HELM_KUBECONTEXT` and
`HELM_KUBEAPISERVER` count the same way. A kubeconfig of its own is judged by
the context that file points at. A cluster named directly is judged by that
name as well as the context's, and never counts as local. An unlock covers
none of these: it is for the pane's context, reached the pane's way.

If you point `KUBECONFIG` somewhere else in a pane's shell, the prompt says
`⎈ KUBECONFIG set by hand` instead of naming a context it no longer knows.

### What the guard is not

It is a seatbelt against mistakes, not access control. It checks `kubectl` and
`helm` run from a regis pane, by name. A program that talks to the API itself
(k9s, a Go client, Terraform) or a `kubectl` run by absolute path is not
checked. Use RBAC, and read-only credentials for prod where you can, for real
protection. regis starts k9s with `--readonly` on prod for this reason.

## Optional tools

regis has its own log tailer, watcher and browser. If these are on `PATH` it
uses them instead: `stern` for logs, `viddy` for watch, `bat` for YAML. `k9s`
is used for the `9` key and the cockpit's left pane.

With Nix, `nix build .#tools -o ~/.local/state/regis/tools` installs all of
them for regis alone, at the end of its `PATH`, without touching your profile.
`nix build .#default` builds the whole plugin directory with the tools inside.

## Settings

Lua, in `init.lua`:

```lua
require("regis").setup{
  prefix = "ctrl+a>k",              -- false binds no keys
  bounds = { 0.1, 0.08, 0.8, 0.8 }, -- the floating picker: x, y, width, height
}
```

Shell, in `~/.config/regis/config` (sourced by bash):

```sh
REGIS_PROD_PATTERN='(prod|prd|production)([^a-z]|$)|(^|[^a-z])live([^a-z]|$)'  # regex on the lowercased name
REGIS_LOCAL_PATTERN='^(kind-|k3d-|orbstack)'
REGIS_UNLOCK_MINUTES=15
REGIS_PROD_BG='#2b1014'       # pane background on prod
REGIS_UNLOCKED_BG='#5c1018'   # … while unlocked
REGIS_LOGS=auto               # auto | native | stern
REGIS_WATCH=auto              # auto | native | viddy
REGIS_READ_VERBS='neat tree'  # kubectl plugins that only read
REGIS_STRICT_PANES=           # 1: only regis panes reach shared and prod clusters; all: local too
REGIS_PROMPT=right            # right | left | off   (set in your shell's environment)
```

### Guarding every shell

Panes that regis opens are guarded automatically. To guard `kubectl` in every
shell you start, add to `.zshrc` (or `init bash` for `.bashrc`):

```sh
eval "$(~/.config/rex/regis/bin/regis init zsh)"
```

### Strict panes

A pane that isn't a regis pane still has your whole kubeconfig in reach, with
no tier check and no label. To make a regis pane the only way to a cluster,
guard every shell as above and add to `~/.config/regis/config`:

```sh
REGIS_STRICT_PANES=1
```

Put the `regis init` line after anything in your shell's startup that sets
`KUBECONFIG`. Then, in a pane that isn't a regis pane:

- `KUBECONFIG` points at a file that doesn't exist, so k9s, a Go client or a
  `kubectl` run by absolute path find no cluster at all.
- `kubectl` and `helm` are refused, with a message that says where to go
  instead. That holds for what you type and for what a script or an agent
  started in that pane runs.
- Local clusters stay in reach through `kubectl` and `helm`, so
  `kind create cluster && kubectl apply -f …` still works from any shell.
  `REGIS_STRICT_PANES=all` closes those off too.
- What never talks to a cluster still runs: `kubectl config view`,
  `kubectl kustomize`, `helm template`, `helm repo …`, anything with `--help`.
- A context is chosen with `regis ctx`, which gives you a labelled pane.
  `kubectl config use-context` is refused, except onto a local cluster.
- A cluster added there by `kind`, `gcloud` or `aws eks update-kubeconfig` is
  moved into your real kubeconfig, as it is in a regis pane.

For one command on a shared cluster, `REGIS_ALLOW_UNSCOPED=1 kubectl …` lets
it through with that tier's usual rules. Nothing lets prod through: open a
pane on it. A command that names its cluster directly (`--server`,
`--cluster`) is refused as well, since there is no context to judge it by.

Strict panes apply inside Rex. Set `REGIS_STRICT_OUTSIDE_REX=1` to have them
in every terminal. `regis status` and `regis doctor` say whether they're on.

A shell that doesn't run `regis init` isn't covered: Rex has no setting for
the environment of new panes, so the shell's startup file is the only place
to do this. And like the rest of the guard, it is a seatbelt, not access
control.

## Tests

```sh
test/guard.sh                      # how the guard judges ~150 commands
test/adopt.sh                      # other tools writing to a pane's kubeconfig
test/pane.sh                       # a pane runs commands where it judges them; its state; its shell
test/strict.sh                     # strict panes, in a shell set up by regis init
BASH_BIN=/bin/bash test/guard.sh   # the same on macOS's bash 3.2
```
