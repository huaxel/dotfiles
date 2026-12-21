-- An in-memory stand-in for the `rex` global used by dotfiles-rift tests.
-- Records every call, fakes sessions/apps/pickers, and lets each test supply
-- command handlers for git and rift.

local Fake = {}
Fake.__index = Fake

local is_windows = package.config:sub(1, 1) == "\\"

local function shell_quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

-- The fixture creates and deletes real directories so Registry.save() round-trips.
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
  local dir = base .. "/rex-rift-test." .. os.time() .. "." .. math.random(1, 1e9)
  make_dir(dir)
  return dir
end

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

function Fake:reset()
  self.dirs = {}          -- [path] = true for directories that exist
  self.files = {}         -- [path] = true for files that exist (markers)
  self.sessions = {}      -- { session_id, label } in creation order
  self.apps = {}          -- { client_id, attached = { [id] = true }, refuses }
  self.cwd = nil
  self.calls = {}
  self.logs = {}
  self.actions = {}
  self.pick_answers = {}
  self.input_answers = {}
  self.ui_picks = {}
  self.ui_inputs = {}
  self.project_dirs = ""
  self.project_dirs_by_path = {}
  self.git_roots = {}
  self.git_handler = nil
  self.rift_handler = nil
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

function Fake:add_app(attached, refuses)
  local app = { client_id = self:new_id("client"), attached = {}, refuses = refuses }
  for _, id in ipairs(attached or {}) do app.attached[id] = true end
  self.apps[#self.apps + 1] = app
  return app
end

function Fake:record(name, args)
  self.calls[#self.calls + 1] = { name = name, args = args }
end

function Fake:calls_to(name)
  local found = {}
  for _, call in ipairs(self.calls) do
    if call.name == name then found[#found + 1] = call end
  end
  return found
end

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

function Fake:registry_lines()
  local lines = {}
  local f = io.open(self.env.XDG_STATE_HOME .. "/rex-rift/sessions", "r")
  if not f then return lines end
  for line in f:lines() do lines[#lines + 1] = line end
  f:close()
  return lines
end

local methods = {}

function methods.session_list(fake)
  local sessions = {}
  for _, s in ipairs(fake.sessions) do
    sessions[#sessions + 1] = { session_id = s.session_id, label = s.label }
  end
  return { sessions = sessions }
end

function methods.session_create(fake, args)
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

function methods.session_view(fake, args)
  local session = fake:session(args.session_id)
  if not session then return nil, "session_not_found" end
  return { label = session.label }
end

function methods.session_set_label(fake, args)
  local session = fake:session(args.session_id)
  if not session then return nil, "session_not_found" end
  session.label = args.label
  return { revision = 1 }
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
      if command[1] == "test" and command[2] == "-d" then
        return { ok = fake.dirs[command[3]] == true, code = 0, stdout = "", stderr = "" }
      end
      if command[1] == "test" and command[2] == "-f" then
        return { ok = fake.files[command[3]] == true, code = 0, stdout = "", stderr = "" }
      end
      if command[1] == "mkdir" then
        make_dir(command[3])
        return { ok = true, code = 0, stdout = "", stderr = "" }
      end
      if command[1] == "find" then
        return { ok = true, code = 0,
          stdout = fake.project_dirs_by_path[command[2]] or fake.project_dirs, stderr = "" }
      end
      if command[1] == "git" then
        if fake.git_handler then
          local result = fake.git_handler(command, opts)
          if result then return result end
        end
        if command[2] == "-C" and command[4] == "rev-parse" and command[5] == "--show-toplevel" then
          local root = fake.git_roots[command[3]]
          return { ok = root ~= nil, code = root and 0 or 128,
            stdout = root and (root .. "\n") or "", stderr = root and "" or "not a git repository" }
        end
        return { ok = true, code = 0, stdout = "", stderr = "" }
      end
      if command[1] == "rift" then
        if fake.rift_handler then
          local result = fake.rift_handler(command, opts)
          if result then return result end
        end
        return { ok = true, code = 0, stdout = "", stderr = "" }
      end
      return { ok = true, code = 0, stdout = "", stderr = "" }
    end,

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
      local handler = methods[method:gsub("%.", "_")]
      if not handler then return nil, "unknown method " .. method end
      return handler(fake, args)
    end,

    client = {
      queue = function(action, args)
        fake:record("client.queue", { action = action, args = args })
      end,
    },

    session = {
      view = function(args)
        fake:record("session.view", args)
        return methods.session_view(fake, args)
      end,
      set_label = function(args)
        fake:record("session.set_label", args)
        return methods.session_set_label(fake, args)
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
