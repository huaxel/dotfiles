-- Shared by the dotfiles-rift Lua tests: check function with failure count,
-- fresh plugin copy per test, and a fresh fake_rex per load.

local helper = {}

local test_dir = (debug.getinfo(1, "S").source or ""):gsub("^@", ""):match("^(.*)/[^/]*$") or "."
if test_dir:sub(1, 1) ~= "/" then test_dir = (os.getenv("PWD") or ".") .. "/" .. test_dir end
helper.root = test_dir:match("^(.*)/test$") or (test_dir .. "/..")

local failed = 0

function helper.section(name)
  print("\n" .. name)
end

function helper.check(name, condition, detail)
  if condition then
    print("  ok   " .. name)
  else
    print("  FAIL " .. name .. (detail ~= nil and ("\n       " .. tostring(detail)) or ""))
    failed = failed + 1
  end
end

function helper.load_plugin(opts)
  local M = dofile(helper.root .. "/init.lua")
  return M.setup(opts or {})
end

function helper.error_of(fn, ...)
  local ok, err = pcall(fn, ...)
  if ok then return nil end
  return tostring(err)
end

function helper.same_list(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end
  return true
end

function helper.done(cleanup)
  if cleanup then cleanup() end
  print()
  if failed > 0 then
    print(failed .. " check(s) failed")
    os.exit(1)
  end
  print("all checks passed")
  os.exit(0)
end

return helper
