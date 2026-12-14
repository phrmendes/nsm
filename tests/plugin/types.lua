---@class nsm.test.Set
---@field [string] nsm.test.Set|fun(...)

---@class nsm.test.Fixture
---@field root string Canonical sandbox directory.
---@field env table<string, string> Isolated child environment.
---@field child MiniTest.child|nil Owned headless child.
---@field jobs integer[] Owned terminal jobs.
---@field channels integer[] Owned RPC connections.

---@class nsm.test.Terminal
---@field job integer Terminal job identifier.
---@field output string[] Terminal output chunks.
---@field code integer|nil Process exit code.

---@class nsm.test.Server
---@field socket string Canonical server address.
---@field alias string Native discovery address.
---@field channel integer RPC connection.

---@class nsm.test.Session
---@field name string Session name.
---@field path string Project directory.
---@field socket string Server socket.
---@field status "active"|"inactive" Server status.
---@field attached_at string|userdata Attachment time, or JSON null.

---@alias nsm.test.Failure "process exit"|"spawn error"|"timeout"

---@class nsm.test.Notification
---@field text string Notification message.
---@field level integer|nil Notification severity.

---@class nsm.test.ChannelUpdate
---@field channel integer UI channel identifier.
---@field config vim.api.keyset.chan_set Channel properties.

---@class nsm.test.Observation
---@field calls string[][] Spawned CLI commands.
---@field channels nsm.test.ChannelUpdate[] Channel updates.
---@field notifications nsm.test.Notification[] Reported messages.
