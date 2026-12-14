--- Internal notification helper of nsm.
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

return utils
