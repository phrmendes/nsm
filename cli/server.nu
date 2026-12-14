# nu-lint-ignore-file: catch_builtin_error_try, contains_to_regex_op, division_to_format_duration, error_make_for_non_fatal, max_positional_params, print_and_return_data, redundant_ignore

use config.nu [get-config]
use lib.nu [EXIT_UNSAVED fail get-display-path remove-path]
use store.nu [
    claim-lock
    delete-session
    find-session
    get-session
    release-lock
    save-session
    touch-session
]
use target.nu [resolve-target]

const POLL_ATTEMPTS = 500
const POLL_INTERVAL = 10ms
const REMOTE_TIMEOUT = 2
const SIGNAL_ATTEMPTS = 100
const PLAIN_TIMEOUT = 5
const ENVIRONMENT_INTERVAL = 200ms
const HEARTBEAT = 5sec

# Publish a bounded discovery alias without replacing the primary socket.
const DISCOVERY = [
    'local run = vim.fn.stdpath("run")'
    'local name = "nvim." .. vim.env.NSM_SESSION'
    'local room = (vim.fn.has("macunix") == 1 and 103 or 107) - #run - 1'
    'assert(room > 5, "nsm: shorten XDG_RUNTIME_DIR or TMPDIR for native discovery")'
    'if #name > room then name = "nvim." .. vim.fn.sha256(name):sub(1, room - 5) end'
    'vim.g.nsm_socket = vim.fn.serverstart(vim.fs.joinpath(run, name))'
] | str join '; '

# Write the process id to the file in $1, then close every file above 2 before `nvim` runs, so the server does not hold a file of its parent.
const CLOSE_FDS = 'printf %s $$ > "$1" || exit 1; shift; for fd in /dev/fd/*; do fd=${fd##*/}; [ "$fd" -gt 2 ] && eval "exec $fd>&-"; done; exec "$@"'

# Check whether the system is macOS.
def is-macos []: nothing -> bool {
    $nu.os-info.name == macos
}

# Return the file that holds the process id of the launcher of a server.
def get-pid-file []: string -> string {
    let socket = $in
    $socket | str replace --regex \.sock$ .pid
}

# Check whether the launcher of a server still runs, or a process listens on its socket path.
def is-starting []: string -> bool {
    let socket = $in
    let launched = try {
        (open --raw ($socket | get-pid-file) | str trim | into int) | is-running
    } catch {
        false
    }

    $launched or (($socket | find-server-pid) != null)
}

# Return the log file that sits next to the socket of a server.
def get-log-file []: string -> string {
    let socket = $in
    $socket | str replace --regex \.sock$ .log
}

# Return the last lines of a log file without colour codes.
def read-log-tail []: string -> string {
    let log = $in
    try {
        let result = ^tail -n 10 -- $log | complete
        if $result.exit_code != 0 { return '' }
        $result.stdout | ansi strip | lines | where ($it | is-not-empty) | str join (char nl)
    } catch {
        ''
    }
}

# Wait until a server listens or no process starts it, and report an environment load every few seconds.
def wait-for-server [attempts: int, interval: duration, report: bool]: record<name: string, path: string, socket: string> -> nothing {
    let session = $in
    let started = date now
    let deadline = $started + ($attempts * $interval)
    mut next_report = $HEARTBEAT

    for _ in 1..$attempts {
        if ($session.socket | is-alive) or not ($session.socket | is-starting) {
            return
        }

        let remaining = $deadline - (date now)
        if $remaining <= 0sec { return }
        sleep ([$interval $remaining] | math min)

        let now = date now
        let elapsed = $now - $started

        if $report and $elapsed >= $next_report {
            print --stderr $'Still loading the environment of ($session.name)… ($elapsed / 1sec | math floor) s'
            $next_report += $HEARTBEAT
        }
        if $now >= $deadline { return }
    }
}

# Start a detached server for a session in its directory, and wait until it listens.
def start-server []: record<name: string, path: string, socket: string> -> nothing {
    let session = $in
    let limit = if (is-macos) { 103 } else { 107 }
    let length = $session.socket | encode utf-8 | bytes length
    if $length > $limit {
        fail $'The socket path of ($session.name) is ($length) bytes, but the limit is ($limit): ($session.socket). Shorten the session name or XDG_STATE_HOME.'
    }

    let pid_file = $session.socket | get-pid-file
    let socket_type = $session.socket | path type | default missing
    if $socket_type not-in [missing socket] {
        fail $'Cannot start ($session.name): ($session.socket) exists and is not a socket.'
    }

    $session.socket | remove-path
    $pid_file | remove-path

    try {
        cd $session.path
    } catch {|err|
        fail $'Cannot enter ($session.path): ($err.msg)'
    }

    let restore = $session.path | get-restore-args
    let environment = $session.path | get-environment-command
    let log = $session.socket | get-log-file
    let timeout_seconds = if ($environment | is-empty) { $PLAIN_TIMEOUT } else { (get-config).start.timeout }

    print --stderr $'Starting ($session.name)…'

    if ($environment | is-not-empty) {
        print --stderr $'Loading the environment of ($session.name) with ($environment | first)…'
    }

    let discovery = $'lua vim.env.NSM_SESSION = ($session.name | to json --raw); ($DISCOVERY)'
    with-env {NSM_SESSION: $session.name} {
        setsid --fork bash -c $CLOSE_FDS bash $pid_file ...$environment nvim --headless --listen $session.socket --cmd $discovery ...$restore o+e> $log
    }

    wait-until {
        $pid_file | path exists
    } | ignore

    let interval = if ($environment | is-empty) { $POLL_INTERVAL } else { $ENVIRONMENT_INTERVAL }
    let attempts = ($timeout_seconds * 1sec / $interval) | into int

    ($session | wait-for-server
        $attempts
        $interval
        ($environment | is-not-empty)
    )

    let failure = if ($session.socket | is-alive) {
        null
    } else if ($session.socket | is-starting) {
        $'The server of ($session.name) did not start within ($timeout_seconds) s.'
    } else if ($environment | is-empty) {
        $'The server of ($session.name) did not start:(char nl)($log | read-log-tail)'
    } else {
        $'The environment of ($session.name) did not load:(char nl)($log | read-log-tail)'
    }

    if $failure != null {
        fail $failure
    }
}

# Run a remote expression on a server, and return the completed command.
def remote-expr [expression: string]: string -> record<stdout: string, stderr: string, exit_code: int> {
    let socket = $in
    timeout --kill-after=2 $REMOTE_TIMEOUT nvim --headless --clean --server $socket --remote-expr $expression | complete
}

# Open a session in the current terminal. Its output belongs to the terminal.
def open-session []: record<name: string, path: string, socket: string> -> nothing {
    let session = $in
    $session.name | touch-session

    print $'Opening ($session.name) ($session.path | get-display-path)…'
    nvim --server $session.socket --remote-ui
}

# Check whether a process runs. A zombie waits for its parent and does not run.
def is-running []: int -> bool {
    let pid = $in
    if (is-macos) {
        let result = ^ps -o stat= -p $pid | complete
        let state = $result.stdout | str trim

        return (
            $result.exit_code == 0 and ($state | is-not-empty) and not ($state | str starts-with Z)
        )
    }

    try {
        (
            open --raw $'/proc/($pid)/stat'
            | parse --regex '\) (?<state>\S)'
            | get state.0
        ) != Z
    } catch {
        false
    }
}

# Try to claim a lock, and remove an owner that no longer runs.
def try-lock [name: string, token: string]: nothing -> bool {
    let lock = claim-lock $name $nu.pid $token
    if $lock == null { return false }
    if $lock.token == $token { return true }
    if ($lock.owner | is-running) { return false }
    release-lock $name $lock.token
    let retry = claim-lock $name $nu.pid $token
    $retry != null and $retry.token == $token
}

# Run a closure and release a lock that this process owns.
def with-claimed-lock [name: string, token: string, body: closure]: nothing -> oneof<nothing, record> {
    try {
        let value = do $body
        release-lock $name $token
        $value
    } catch {|err|
        try { release-lock $name $token } catch {|cleanup| print --stderr $'Cannot release the lock for ($name): ($cleanup.msg)' }
        error make $err
    }
}

# Run a closure while this process owns a cross-process session lock.
def with-lock [name: string, body: closure]: nothing -> oneof<nothing, record> {
    let token = random uuid
    let deadline = (date now) + ((get-config).start.timeout * 1sec)

    while not (try-lock $name $token) {
        if (date now) >= $deadline { fail $'Timed out while waiting for ($name).' }
        sleep 100ms
    }

    with-claimed-lock $name $token $body
}

# Send a signal to a server, and wait until its process ends. A stopped process gets CONT first, because it handles no signal.
def signal-server [signal: string]: int -> bool {
    let pid = $in
    ^kill -s CONT $pid | complete | ignore
    ^kill -s $signal $pid | complete | ignore

    wait-until --attempts $SIGNAL_ATTEMPTS { not ($pid | is-running) }
}

# Ask a server to quit, and end it with a signal when `force` is set.
def stop-server [name: string, socket: path, force: bool]: nothing -> nothing {
    let command = if $force {
        '<C-\><C-N>:qall!<CR>'
    } else {
        '<C-\><C-N>:lua local old=vim.o.autowriteall; vim.o.autowriteall=false; pcall(vim.cmd, "qall"); vim.o.autowriteall=old<CR>'
    }
    timeout --kill-after=2 $REMOTE_TIMEOUT nvim --headless --clean --server $socket --remote-send $command | complete | ignore

    let attempts = if $force { $SIGNAL_ATTEMPTS } else { $POLL_ATTEMPTS }

    if (wait-until --attempts $attempts { not ($socket | path exists) }) {
        return
    }

    if not $force and ($socket | is-alive) and ($name | has-unsaved-changes) {
        fail $'The session ($name) has unsaved changes. Save them, or run `nsm kill --force ($name)`.' --code $EXIT_UNSAVED
    }

    let pid = if $force {
        $socket | find-server-pid
    } else {
        null
    }
    let ended = $pid != null and (($pid | signal-server TERM) or ($pid | signal-server KILL))

    if not $ended {
        let reason = if $force and $pid == null { ', and its process is unknown' } else { '' }

        fail $'The server of ($name) did not stop($reason).'
    }
}

# Return the command that loads the environment of a project, or an empty list.
export def get-environment-command []: string -> list<string> {
    let path = $in
    if not (get-config).start.environment {
        return []
    }

    let loader = if ($path | path join .envrc | path exists) {
        {
            tool: direnv
            file: .envrc
            command: [direnv exec $path]
        }
    } else if ($path | path join devenv.nix | path exists) {
        {
            tool: devenv
            file: devenv.nix
            command: [devenv shell --]
        }
    } else {
        null
    }

    if $loader == null {
        return []
    }

    if (which $loader.tool | is-empty) {
        fail $'The project has a ($loader.file), but ($loader.tool) is not on PATH.'
    }

    $loader.command
}

# Check whether a process accepts connections on a Unix socket.
export def can-connect []: string -> bool {
    let socket = $in
    ('' | /usr/bin/nc -w 0 -U $socket | complete).exit_code == 0
}

# Check whether a server listens on a socket.
export def is-alive []: string -> bool {
    let socket = $in
    if (is-macos) {
        return ($socket | can-connect)
    }

    open --raw /proc/net/unix | str contains $' ($socket)(char nl)'
}

# Return a liveness check with one Linux socket snapshot, or with macOS probes.
export def get-status-check []: nothing -> closure {
    if (is-macos) {
        return {|socket|
            $socket | is-alive
        }
    }

    let sockets = open --raw /proc/net/unix
    {|socket|
        $sockets | str contains $' ($socket)(char nl)'
    }
}

# Poll a condition every 10 ms, and return whether it passed before the time limit.
export def wait-until [check: closure, --attempts: int = $POLL_ATTEMPTS]: nothing -> bool {
    let deadline = (date now) + ($attempts * $POLL_INTERVAL)
    for _ in 1..$attempts {
        if (do $check) {
            return true
        }

        let remaining = $deadline - (date now)
        if $remaining <= 0sec { return false }
        sleep ([$POLL_INTERVAL $remaining] | math min)
        if (date now) >= $deadline { return false }
    }

    false
}

# Check whether a server has buffers with unsaved changes.
export def has-unsaved-changes []: string -> bool {
    let name = $in
    let expression = 'len(filter(getbufinfo(), {_, b -> b.changed}))'
    let socket = ($name | get-session).socket
    let result = $socket | remote-expr $expression
    let count = $result.stdout | str trim

    if $result.exit_code in [124 137 -9] {
        fail $'The server of ($name) does not answer. Run `nsm kill --force ($name)`.' --code $EXIT_UNSAVED
    }

    if $result.exit_code != 0 {
        fail $'Cannot query the server of ($name): ($result.stderr | str trim)'
    }

    if $count !~ '^[0-9]+$' {
        fail $'Cannot query the server of ($name): it answered "($count)".'
    }

    $count != '0'
}

# Return the names of the running sessions that have unsaved changes.
export def get-dirty-sessions []: table<name: string, socket: string> -> list<string> {
    par-each --keep-order {|session|
        {
            name: $session.name
            dirty: (($session.socket | is-alive) and ($session.name | has-unsaved-changes))
        }
    }
    | where dirty
    | get name
}

# Return the process id of the line of `ps` text that has the socket as its `--listen` argument, or nothing.
export def find-pid-in-ps [socket: path]: string -> oneof<int, nothing> {
    let needle = $' --listen ($socket) '

    $in
    | lines
    | where ($'($it) ' | str contains $needle)
    | each {|line| $line | split words | first | into int }
    | get --optional 0
}

# Return the process id of the server that listens on a socket, or nothing.
export def find-server-pid []: string -> oneof<int, nothing> {
    let socket = $in
    if (is-macos) {
        return (
            ^ps -axww -o pid=,args=
            | complete
            | get stdout
            | find-pid-in-ps $socket
        )
    }

    glob '/proc/[0-9]*/cmdline'
    | where {
        let file = $in
        let arguments = try { open --raw $file | split row (char --integer 0) } catch { [] }
        let index = $arguments | enumerate | where item == '--listen' | get --optional 0.index

        $index != null and ($arguments | get --optional ($index + 1)) == $socket
    }
    | each {|file| $file | path dirname | path basename | into int }
    | get --optional 0
}

# Stop the server of a session, forget it, and report the result.
export def stop-session [--force]: string -> nothing {
    let name = $in
    with-lock $'session ($name)' {
        let session = $name | get-session
        $session | wait-for-start

        if ($session.socket | path exists) {
            stop-server $name $session.socket $force
        }

        $session.socket | remove-path
        ($session.socket | get-log-file) | remove-path
        ($session.socket | get-pid-file) | remove-path
        $name | delete-session

        print $'Stopped ($name).'
    }
}

# Wait for an existing launcher without replacing its socket.
def wait-for-start []: record<name: string, path: string, socket: string> -> nothing {
    let session = $in
    if not ($session.socket | is-alive) and ($session.socket | is-starting) {
        let attempts = ((get-config).start.timeout * 1sec / $ENVIRONMENT_INTERVAL) | into int
        $session | wait-for-server $attempts $ENVIRONMENT_INTERVAL false
    }

    if not ($session.socket | is-alive) and ($session.socket | is-starting) {
        fail $'The server of ($session.name) is still starting.'
    }
}

# Start a reserved session, or wait for its existing launcher.
def start-reserved []: record<name: string, path: string, socket: string> -> record<name: string, path: string, socket: string> {
    let session = $in
    $session | wait-for-start
    if not ($session.socket | is-alive) {
        $session | start-server
    }
    $session
}

# Create the session when it is missing, and start its server when it does not run.
export def start-session []: string -> record<name: string, path: string, socket: string> {
    let target = $in
    let token = random uuid
    let deadline = (date now) + ((get-config).start.timeout * 1sec)

    mut reservation = {
        acquired: false
        lock: ''
        session: {name: '', path: '', socket: ''}
    }
    while not $reservation.acquired {
        $reservation = with-lock 'session names' {
            let target_session = $target | resolve-target
            let lock = $'session ($target_session.name)'
            if not (try-lock $lock $token) {
                {
                    acquired: false
                    lock: $lock
                    session: {name: '', path: '', socket: ''}
                }
            } else {
                let session = try { save-session $target_session.name $target_session.path } catch {|err|
                    try { release-lock $lock $token } catch {|cleanup| print --stderr $'Cannot release the lock for ($lock): ($cleanup.msg)' }
                    error make $err
                }
                {acquired: true, lock: $lock, session: $session}
            }
        }

        if not $reservation.acquired {
            if (date now) >= $deadline { fail $'Timed out while waiting for ($reservation.lock).' }
            sleep 100ms
        }
    }
    let session = $reservation.session
    with-claimed-lock $reservation.lock $token {
        $session | start-reserved
    }
}

# Create a named session and open it, unless a server already uses its name.
export def create-and-connect [name: string, path: path]: nothing -> nothing {
    let token = random uuid
    let lock = $'session ($name)'
    let session = with-lock 'session names' {
        let existing = $name | find-session
        if $existing != null and (($existing.socket | is-alive) or ($existing.socket | is-starting)) {
            fail $'The session ($name) is already running.'
        }
        if not (try-lock $lock $token) { fail $'The session ($name) is already running.' }

        try { save-session $name $path } catch {|err|
            try { release-lock $lock $token } catch {|cleanup| print --stderr $'Cannot release the lock for ($lock): ($cleanup.msg)' }
            error make $err
        }
    }

    let session = with-claimed-lock $lock $token {
        $session | start-reserved
    }
    $session | open-session
}

# Create the session when it is missing, start its server when it does not run, and open it.
export def connect-session []: oneof<string, nothing> -> nothing {
    let target = $in
    if $target == null {
        return
    }

    $target | start-session | open-session
}

# Return the arguments that restore a session file, when one is configured and exists.
export def get-restore-args []: string -> list<string> {
    let path = $in
    let file = (get-config).restore.file

    if ($file | is-empty) {
        return []
    }

    let target = if ($file | str starts-with /) {
        $file
    } else {
        $path | path join $file
    }

    if not ($target | path exists) {
        return []
    }

    ['-S' $target]
}
