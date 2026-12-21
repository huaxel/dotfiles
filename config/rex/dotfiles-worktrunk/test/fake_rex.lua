-- An in-memory stand-in for the `rex` global that init.lua talks to: sessions,
-- apps, the focused terminal and the floating layers, with every call recorded
-- in order so tests can check what the plugin asked Rex to do.
--
--   local fake = require("fake_rex").install()
--   fake:reset()
--   local id = fake:add_session("app")
--
-- The plugin's registry file is real; it lives in a temporary XDG_STATE_HOME
-- that fake.env points os.getenv at, along with any other variable a test sets.

local Fake = {}
Fake.__index = Fake

local is_windows = package.config:sub(1, 1) == "\\"

local function shell_quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

-- The registry file is real, so the fixture creates and deletes directories.
-- Under nvim on Windows os.execute runs cmd.exe, where `mkdir -p` and `rm -rf`
-- do not exist, so use the editor's own filesystem calls when they are present.
local function make_dir(path)
  if vim and vim.fn and vim.fn.mkdir then
    vim.fn.mkdir(path, "p")
  elseif is_windows then
    os.execute('mkdir "' .. path:gsub("/", "\\") .. '" >NUL 2>NUL')
  else
    os.execute("mkdir -p " .. shell_quote(path))
  end
end

local function remove_tree(path)
  if vim and vim.fn and vim.fn.delete then
    vim.fn.delete(path, "rf")
  elseif is_windows then
    os.execute('rmdir /S /Q "' .. path:gsub("/", "\\") .. '" >NUL 2>NUL')
  else
    os.execute("rm -rf " .. shell_quote(path))
  end
end

local function temp_dir()
  math.randomseed(os.time())
  local base = "/tmp"
  for _, name in ipairs({ "TMPDIR", "TEMP", "TMP" }) do
    local value = os.getenv(name)
    if value and value ~= "" then base = value break end
  end
  -- Keep forward slashes so paths match the POSIX strings the tests compare.
  base = base:gsub("\\", "/"):gsub("/+$", "")
  local dir = base .. "/rex-worktrunk-test." .. os.time() .. "." .. math.random(1, 1e9)
  make_dir(dir)
  return dir
end

-- Put the fake in place of the rex global and of os.getenv's view of the
-- environment. Returns the fake.
function Fake.install()
  local fake = setmetatable({ tmp = temp_dir() }, Fake)
  fake.env = { XDG_STATE_HOME = fake.tmp .. "/state" }

  local getenv = os.getenv
  os.getenv = function(name)
    if fake.env[name] ~= nil then return fake.env[name] or nil end
    return getenv(name)
  end

  rex = fake:api()
  fake:reset()
  return fake
end

-- Forget every session, app, call and file from the previous test.
function Fake:reset()
  self.dirs = {}         -- [path] = true for each directory that exists
  self.sessions = {}     -- { session_id, label } in creation order
  self.apps = {}         -- { client_id, attached = { [session_id] = true }, refuses = message }
  self.cwd = nil         -- the focused terminal's working directory; nil if unknown
  self.calls = {}        -- every call, in order: { name = ..., args = ... }
  self.logs = {}         -- { level, message }
  self.actions = {}      -- [name] = the table given to rex.action
  self.queue_fails = nil -- message rex.client.queue raises, as with no client
  self.intercept = {}    -- [method] = function(args) -> handled, result, err
  self.pick_answers = {} -- queued { value, reason } replies to rex.ui.pick
  self.input_answers = {} -- queued { value, reason } replies to rex.ui.input
  self.ui_picks = {}
  self.ui_inputs = {}
  self.list_data = { items = {} }
  self.list_answers = {} -- optional successive wt list snapshots
  self.remove_data = nil
  self.switch_data = { path = "/src/app.fix", branch = "fix" }
  self.project_dirs = ""
  self.project_dirs_by_path = {}
  self.git_roots = {}
  self.next_id = 0
  remove_tree(self.env.XDG_STATE_HOME)
end

function Fake:cleanup()
  remove_tree(self.tmp)
end

function Fake:new_id(kind)
  self.next_id = self.next_id + 1
  return kind .. ":" .. self.next_id
end

-- Add a session as if someone made it outside the plugin. Returns its ID.
function Fake:add_session(label)
  local id = self:new_id("session")
  self.sessions[#self.sessions + 1] = { session_id = id, label = label }
  return id
end

function Fake:session(id)
  for i, s in ipairs(self.sessions) do
    if s.session_id == id then return s, i end
  end
  return nil
end

function Fake:remove_session(id)
  local _, i = self:session(id)
  if i then table.remove(self.sessions, i) end
end

function Fake:labels()
  local labels = {}
  for _, s in ipairs(self.sessions) do labels[#labels + 1] = s.label end
  return labels
end

-- Add a connected app, attached to the given sessions. refuses, when set, is
-- the error it answers client.perform with, as with Remote Control off.
function Fake:add_app(attached, refuses)
  local app = { client_id = self:new_id("client"), attached = {}, refuses = refuses }
  for _, id in ipairs(attached or {}) do app.attached[id] = true end
  self.apps[#self.apps + 1] = app
  return app
end

function Fake:record(name, args)
  self.calls[#self.calls + 1] = { name = name, args = args }
end

-- The recorded calls with this name, in order.
function Fake:calls_to(name)
  local found = {}
  for _, call in ipairs(self.calls) do
    if call.name == name then found[#found + 1] = call end
  end
  return found
end

-- The position of the first recorded call with this name, or nil.
function Fake:first(name)
  for i, call in ipairs(self.calls) do
    if call.name == name then return i end
  end
  return nil
end

-- The sessions the app was asked to show, in order, however it was asked.
function Fake:selected()
  local ids = {}
  for _, call in ipairs(self.calls) do
    if call.name == "client.queue" and call.args.action == "session.select" then
      ids[#ids + 1] = call.args.args.session_id
    elseif call.name == "client.perform" and call.args.action == "session.select" then
      ids[#ids + 1] = call.args.args.session_id
    end
  end
  return ids
end

function Fake:warnings()
  local found = {}
  for _, log in ipairs(self.logs) do
    if log.level == "warn" then found[#found + 1] = log.message end
  end
  return found
end

-- The registry file's lines, or {} when there is none.
function Fake:registry_lines()
  local lines = {}
  local f = io.open(self.env.XDG_STATE_HOME .. "/rex-worktrunk/sessions", "r")
  if not f then return lines end
  for line in f:lines() do lines[#lines + 1] = line end
  f:close()
  return lines
end

function Fake:write_registry(lines)
  local dir = self.env.XDG_STATE_HOME .. "/rex-worktrunk"
  make_dir(dir)
  local f = assert(io.open(dir .. "/sessions", "w"))
  for _, line in ipairs(lines) do f:write(line, "\n") end
  f:close()
end

-- Server methods, called as rex.call(method, args).
local methods = {}

function methods.session_list(fake)
  local list = {}
  for _, s in ipairs(fake.sessions) do list[#list + 1] = { session_id = s.session_id, label = s.label } end
  return { sessions = list }
end

function methods.session_create(fake, args)
  -- As the server does: a label has at most 128 characters.
  if #(args.label or "") > 128 then return nil, "label is too long" end
  local id = fake:add_session(args.label)
  return { session_id = id }
end

function methods.session_attach(fake, args)
  if not fake:session(args.session_id) then return nil, "session_not_found" end
  return {}
end

function methods.session_destroy(fake, args)
  if not fake:session(args.session_id) then return nil, "session_not_found" end
  fake:remove_session(args.session_id)
  return {}
end

function methods.client_list(fake, args)
  local clients = {}
  for _, app in ipairs(fake.apps) do
    if args.session_id == nil or app.attached[args.session_id] then
      clients[#clients + 1] = { client_id = app.client_id }
    end
  end
  return { clients = clients }
end

function methods.client_perform(fake, args)
  for _, app in ipairs(fake.apps) do
    if app.client_id == args.client_id then
      if app.refuses then return nil, app.refuses end
      return {}
    end
  end
  return nil, "client_not_found"
end

-- The rex table init.lua sees.
function Fake:api()
  local fake = self
  return {
    log = function(level, message)
      fake.logs[#fake.logs + 1] = { level = level, message = message }
    end,

    exec = function(argv, opts)
      local command = argv
      if argv[1] == "/bin/sh" and argv[2] == "-lc" then
        command = {}
        for i = 5, #argv do command[#command + 1] = argv[i] end
      end
      fake:record("exec", { argv = command, opts = opts, raw = argv })
      if command[1] == "test" and command[2] == "-d" then return { ok = fake.dirs[command[3]] == true } end
      if command[1] == "mkdir" then make_dir(command[3]) end
      if command[1] == "find" then
        return { ok = true, stdout = fake.project_dirs_by_path[command[2]] or fake.project_dirs, stderr = "" }
      end
      if command[1] == "git" and command[2] == "-C" then
        local root = fake.git_roots[command[3]]
        return { ok = root ~= nil, stdout = root and (root .. "\n") or "", stderr = "" }
      end
      if command[1] == "wt" and command[2] == "list" then return { ok = true, stdout = "list", stderr = "" } end
      if command[1] == "wt" and command[2] == "switch" then return { ok = true, stdout = "switch", stderr = "" } end
      if command[1] == "wt" and command[2] == "remove" then return { ok = true, stdout = "removed", stderr = "" } end
      return { ok = true, code = 0, stdout = "", stderr = "" }
    end,
    json = {
      decode = function(text)
        if text == "list" then return table.remove(fake.list_answers, 1) or fake.list_data end
        if text == "switch" then return fake.switch_data end
        if text == "removed" then return fake.remove_data end
        return nil, "bad fake JSON"
      end,
    },
    ui = {
      pick = function(args)
        fake.ui_picks[#fake.ui_picks + 1] = args
        local answer = table.remove(fake.pick_answers, 1)
        if type(answer) == "table" and answer.reason then return nil, answer.reason end
        return answer, answer == nil and "cancelled" or nil
      end,
      input = function(args)
        fake.ui_inputs[#fake.ui_inputs + 1] = args
        local answer = table.remove(fake.input_answers, 1)
        if type(answer) == "table" and answer.reason then return nil, answer.reason end
        return answer, answer == nil and "cancelled" or nil
      end,
    },

    call = function(method, args)
      args = args or {}
      fake:record(method, args)
      local intercept = fake.intercept[method]
      if intercept then
        local handled, result, err = intercept(args)
        if handled then return result, err end
      end
      local handler = methods[method:gsub("%.", "_")]
      if not handler then return nil, "unknown method " .. method end
      return handler(fake, args)
    end,

    client = {
      queue = function(action, args)
        if fake.queue_fails then error(fake.queue_fails, 0) end
        fake:record("client.queue", { action = action, args = args })
      end,
    },

    session = {
      view = function(args)
        fake:record("session.view", args)
        local session = fake:session(args.session_id)
        if not session then return nil, "session_not_found" end
        return { label = session.label }
      end,
      set_label = function(args)
        fake:record("session.set_label", args)
        local session = fake:session(args.session_id)
        if not session then return nil, "session_not_found" end
        session.label = args.label
        return { revision = 1 }
      end,
      new_layer = function(args)
        local id = fake:new_id("layer")
        fake:record("session.new_layer", args)
        return { layer_id = id }
      end,
      close_layer = function(args)
        fake:record("session.close_layer", args)
        return {}
      end,
    },

    block = {
      call = function(creator, method, args)
        fake:record("block." .. method, args)
        if creator == "com.superlogical.terminal" and method == "process" then
          if fake.cwd == nil then return nil, "not_found" end
          return { foreground = { cwd = fake.cwd } }
        end
        return nil, "unknown block method " .. method
      end,
    },

    layout = {
      block = function(block) return { block = block } end,
    },

    action = function(definition)
      fake.actions[definition.name] = definition
    end,
  }
end

return Fake
