--- Internal helpers of nsm: run the `nsm` command and report its results.
---
---@private

local utils = {}

--- Remove ANSI colour codes from text.
---@param text string|nil Text to clean, or nil.
---@return string text Text without ANSI colour codes.
---@private
local function strip_ansi(text)
  local stripped = (text or ""):gsub("\27%[[%d;]*m", "")
  return stripped
end

--- Show a message without ANSI colour codes, unless the message is empty.
---
---@param message string Message to display.
---@param level integer|nil Notification level, or nil for the default.
function utils.notify(message, level)
  local text = strip_ansi(tostring(message))
  if text ~= "" then
    vim.notify(text, level)
  end
end

--- Return the error message for a failed command.
---@param command string[] Command and arguments that failed.
---@param result vim.SystemCompleted Completed process result.
---@return string message Stderr text, or a fallback error message.
function utils.get_message(command, result)
  local stderr = strip_ansi((result.stderr or ""):gsub("%s+$", ""))
  return stderr ~= "" and stderr or ("`" .. table.concat(command, " ") .. "` failed")
end

--- Run a command and call `on_success` with its trimmed stdout.
---
--- The callback runs after `nsm` exits, so Neovim stays responsive. A failure
--- calls `on_failure` with the result, or notifies when `on_failure` is missing.
--- `on_stderr` gets each whole line of stderr while the command runs.
---
---@param command string[] Command and arguments to execute.
---@param on_success fun(stdout: string) Receives trimmed standard output on success.
---@param on_failure fun(result: vim.SystemCompleted)|nil Receives the process result on failure, or nil to notify.
---@param on_stderr fun(line: string)|nil Receives each standard error line, or nil.
---@param timeout integer|nil Process timeout in milliseconds, or nil for no timeout.
function utils.run(command, on_success, on_failure, on_stderr, timeout)
  local on_error = on_failure
    or function(result)
      utils.notify(utils.get_message(command, result), vim.log.levels.ERROR)
    end
  local options = { text = true, timeout = timeout }

  local chunks = {}
  local partial = ""
  local delivery = nil ---@type vim.async.Task<nil>|nil

  if on_stderr then
    options.stderr = function(_, data)
      if not data then
        return
      end

      table.insert(chunks, data)
      local previous = delivery
      delivery = vim.async
        .run(
          ---@return nil
          function()
            if previous then
              vim.async.pawait(previous)
            end
            vim.async.sleep(0)
            local lines = vim.split(partial .. data, "\n", { plain = true })
            partial = table.remove(lines)
            vim.iter(lines):each(on_stderr)
            return nil
          end
        )
        :detach()
        :raise_on_error()
    end
  end

  vim.async
    .run(
      ---@return nil
      function()
        local result = nil ---@type vim.SystemCompleted|nil
        vim.async.await(
          ---@param done fun(success: boolean)
          function(done)
            local ok, process = pcall(
              vim.system,
              command,
              options,
              ---@param value vim.SystemCompleted
              function(value)
                result = value
                done(true)
              end
            )
            if not ok then
              result = { code = -1, signal = 0, stdout = "", stderr = tostring(process) }
              done(true)
            end
          end
        )
        if delivery then
          vim.async.pawait(delivery)
        end
        vim.async.sleep(0)
        result = assert(result)
        if on_stderr then
          result.stderr = table.concat(chunks)
          if partial ~= "" then
            on_stderr(partial)
          end
        end

        if result.code ~= 0 then
          on_error(result)
          return nil
        end

        on_success(vim.trim(result.stdout or ""))
        return nil
      end
    )
    :raise_on_error()
end

return utils
