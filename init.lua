-- regis — a safe Kubernetes cockpit for Rex.
--
-- Put this directory at ~/.config/rex/regis and add to ~/.config/rex/init.lua:
--
--     require("regis").setup{}
--
-- This file is only the Rex side: it adds the "K8s: …" actions and their keys.
-- Each action opens a floating pane that runs bin/regis, so the work happens on
-- whichever machine owns the session — your Mac or a remote Rex host.

local M = {}

local SHELL = "com.superlogical.terminal.shell"

-- The directory this file lives in.
local DIR = (debug.getinfo(1, "S").source:gsub("^@", "")):match("^(.*)/[^/]*$") or "."

-- On another host the plugin is found at its standard place there.
local REMOTE = [[r="${XDG_CONFIG_HOME:-$HOME/.config}/rex/regis/bin/regis"
if [ -x "$r" ]; then exec "$r" "$@"; fi
echo "regis isn't installed on this host."
echo "Put the plugin directory at ${XDG_CONFIG_HOME:-$HOME/.config}/rex/regis there too."
printf 'press return'; read _]]

local COMMANDS = {
  { id = "ctx",     key = "c",       title = "Switch Context…",      icon = "server",
    description = "Point this pane at another cluster, or open one in a new tab" },
  { id = "ns",      key = "n",       title = "Switch Namespace…",    icon = "folder",
    description = "Change this pane's namespace" },
  { id = "get",     key = "g",       title = "Browse Resources…",    icon = "database",
    description = "Explore a kind: describe, YAML, logs, shell, edit, delete" },
  { id = "logs",    key = "l",       title = "Follow Logs…",         icon = "document",
    description = "Tail pods and workloads together in a pane below" },
  { id = "w",       key = "w",       title = "Watch…",               icon = "clock",
    description = "Keep a listing on screen with changes highlighted" },
  { id = "events",  key = "e",       title = "Follow Events",        icon = "clock",
    description = "Stream the namespace's events beside this pane" },
  { id = "sh",      key = "s",       title = "Shell into Pod…",      icon = "terminal",
    description = "Open a shell in a running pod" },
  { id = "pf",      key = "f",       title = "Port-Forward…",        icon = "link",
    description = "Forward a local port to a service or pod" },
  { id = "k9s",     key = "9",       title = "Open k9s",             icon = "terminal",
    description = "k9s on this pane's cluster (read-only on prod)" },
  { id = "cockpit", key = "k",       title = "Open Cockpit Tab",     icon = "star",
    description = "Explorer, events and a shell for one cluster, in one tab" },
  { id = "tab",     key = "t",       title = "New Cluster Tab…",     icon = "plus",
    description = "Open a fresh shell on a cluster you pick" },
  { id = "unlock",  key = "u",       title = "Unlock Writes on Prod…", icon = "gear",
    description = "Allow changes on a prod context in this pane, for a few minutes" },
  { id = "lock",    key = "shift+u", title = "Lock Writes",          icon = "gear",
    description = "Make this pane read-only on prod again" },
}

local config = {
  prefix = "ctrl+a>k",
  bounds = { 0.1, 0.08, 0.8, 0.8 },
}

local function popup(ctx, id, title)
  local command
  if ctx.server then
    command = { "sh", "-c", REMOTE, "regis", id }
  else
    command = { config.bin or (DIR .. "/bin/regis"), id }
  end
  local env = { REGIS_POPUP = "1" }
  if ctx.block_id then env.REGIS_ORIGIN = ctx.block_id end
  local _, err = rex.session.new_layer{
    bounds = config.bounds,
    focus  = true,
    layout = {
      block = {
        flavor  = SHELL,
        label   = "K8s: " .. title,
        options = { command = command, env = env },
      },
    },
  }
  if err ~= nil then error(err, 0) end
end

--- Defines the actions and binds their keys.
-- opts.prefix  the key sequence the K8s keys sit behind (default "ctrl+a>k"),
--              or false to bind nothing
-- opts.bounds  where the floating pane sits, as { x, y, width, height }
--              fractions of the window
-- opts.bin     path to the regis script, if it isn't beside this file
function M.setup(opts)
  for k, v in pairs(opts or {}) do config[k] = v end

  for _, c in ipairs(COMMANDS) do
    rex.action{
      name        = "k8s_" .. c.id,
      title       = "K8s: " .. c.title,
      description = c.description,
      category    = "Kubernetes",
      keywords    = "kubernetes kubectl k8s regis",
      run         = function(ctx) popup(ctx, c.id, c.title) end,
    }
    if config.prefix then
      rex.bind(config.prefix .. ">" .. c.key, "k8s_" .. c.id)
    end
  end

  -- Every command in one list, for when the key has slipped your mind.
  rex.action{
    name        = "k8s_menu",
    title       = "K8s: Menu…",
    description = "Choose a Kubernetes action from a list",
    category    = "Kubernetes",
    keywords    = "kubernetes kubectl k8s regis help",
    run         = function(ctx)
      local items = {}
      for _, c in ipairs(COMMANDS) do
        items[#items + 1] = {
          id = c.id, title = c.title, subtitle = c.description, icon = c.icon,
          detail = config.prefix and (config.prefix:gsub(">", " ") .. " " .. c.key) or nil,
        }
      end
      local id = rex.ui.pick{ title = "Kubernetes", placeholder = "What do you want to do?", items = items }
      if id == nil then return end
      for _, c in ipairs(COMMANDS) do
        if c.id == id then popup(ctx, c.id, c.title) end
      end
    end,
  }
  if config.prefix then
    rex.bind(config.prefix .. ">space", "k8s_menu")
    rex.bind(config.prefix .. ">shift+/", "k8s_menu")
  end
end

return M
