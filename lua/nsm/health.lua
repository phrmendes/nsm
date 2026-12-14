--- Health check for nsm.
---
--- Run it with `:checkhealth nsm`. It checks that these are available:
---
--- - `nsm`, `bash`, and Neovim 0.13 `:connect`. A missing one is an error.
--- - `git` and `zoxide`. A missing one is a warning.
---
---@tag nsm-health

local h = vim.health

local health = {}

--- Report whether a required tool or feature is available.
---@param name string Name of the tool or feature.
---@param value string|nil Availability detail, or nil if unavailable.
---@param hint string Guidance for an unavailable tool or feature.
---@param level string Health severity for an unavailable value.
---@private
local function report(name, value, hint, level)
  if value == nil or value == "" then
    h[level](name .. " is not available", { hint })

    return
  end

  h.ok(name .. ": " .. value)
end

--- Report the resolved CLI version, or why its version command cannot run.
---@param path string Resolved executable path.
---@private
local function check_version(path)
  local ok, result = pcall(function()
    return vim.system({ path, "--version" }, { text = true, timeout = 1000 }):wait()
  end)

  if not ok then
    h.error("Cannot execute " .. path .. ": " .. tostring(result))

    return
  end

  if result.code == 124 then
    h.error(path .. " --version timed out after 1 second.")

    return
  end

  if result.code ~= 0 then
    h.error(path .. " --version failed (exit " .. result.code .. "): " .. vim.trim(result.stderr or ""))

    return
  end

  local version = vim.trim(result.stdout or "")

  if version == "" then
    h.error(path .. " --version returned no version.")

    return
  end

  h.ok("nsm version: " .. version)
end

--- Check that `nsm`, `bash`, Neovim 0.13, `git`, and `zoxide` are available.
---
function health.check()
  h.start("nsm")

  local path = vim.fn.exepath("nsm")

  report("nsm", path, "Install the nsm CLI and put it on PATH.", "error")

  if path ~= "" then
    check_version(path)
  end

  report(
    "Neovim 0.13 :connect command",
    vim.fn.has("nvim-0.13") == 1 and vim.fn.exists(":connect") == 2 and "available" or nil,
    "Upgrade to Neovim 0.13 to switch sessions in place.",
    "error"
  )

  report("bash", vim.fn.exepath("bash"), "Install bash to start the servers.", "error")
  report("git", vim.fn.exepath("git"), "Install git to name a session after its repository root.", "warn")
  report("zoxide", vim.fn.exepath("zoxide"), "Install zoxide to list recent directories.", "warn")

  h.info("The UI must support the connect event. Otherwise :connect detaches it.")
end

return health
