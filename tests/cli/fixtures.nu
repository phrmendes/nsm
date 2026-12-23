# nu-lint-ignore-file: contains_to_regex_op, error_make_for_non_fatal, max_positional_params, redundant_ignore, redundant_nu_subprocess, unhandled_external_error

use ../../cli/lib.nu [fail remove-path]
use ../../cli/server.nu [find-server-pid is-alive wait-until]
use ../../cli/store.nu [create-store]

# Create a directory, or fail with the reason.
export def make-dir [path: path]: nothing -> nothing {
    try {
        mkdir $path
    } catch {|err|
        fail $"Cannot create ($path): ($err.msg)"
    }
}

# Run a closure in a short temporary directory, and remove it also on failure.
export def in-root [body: closure]: nothing -> nothing {
    let root = mktemp --directory --tmpdir-path /tmp nsm-test.XXXXXX | path expand

    finally {||
        $root | remove-path
    } {
        do $body $root
    }
}

# Run a closure against an empty session store in a temporary directory.
export def in-store [body: closure]: nothing -> nothing {
    in-root {|root|
        with-env {
            XDG_STATE_HOME: $root
            XDG_CONFIG_HOME: $root
            XDG_DATA_HOME: $root
            HOME: $root
            NSM_SESSION: ''
            NSM_SCOPE: ''
        } {
            create-store

            do $body $root
        }
    }
}

# Create an empty file, or fail with the reason.
export def make-file [path: path]: nothing -> nothing {
    try {
        '' | save --force $path
    } catch {|err|
        fail $"Cannot create ($path): ($err.msg)"
    }
}

# Write a text file, or fail with the reason.
export def write-text [path: path, text: string]: nothing -> nothing {
    try {
        $text | save --force $path
    } catch {|err|
        fail $"Cannot write ($path): ($err.msg)"
    }
}

# Write an executable Bash shim.
# nu-lint-ignore: list_param_to_variadic
export def write-shim [path: path, body: list<string>]: nothing -> nothing {
    let bash = which bash | get --optional 0.path | default '/usr/bin/env bash'

    write-text $path ([$'#!($bash)'] | append $body | str join (char nl))

    chmod +x $path
}

# Run SQL with named parameters against a database file.
export def query-store [db: path, sql: string, --params: record = {}]: nothing -> table {
    try {
        open $db | query db $sql --params $params
    } catch {|err|
        fail $'Cannot query ($db): ($err.msg)'
    }
}

# Query a server with a bounded remote client.
export def query-server [expression: string]: string -> record<stdout: string, stderr: string, exit_code: int> {
    timeout --kill-after=1 2 nvim --headless --clean --server $in --remote-expr $expression | complete
}

# Start a real headless server on the socket and wait until it answers.
export def spawn-server [socket: path, ...files: path]: nothing -> nothing {
    job spawn { nvim --clean --headless --listen $socket ...$files | complete | ignore } | ignore

    if not (wait-until { $socket | is-alive }) {
        fail $'Cannot start a test server on ($socket).'
    }
}

# Stop a test server, including one that does not answer remote commands.
export def stop-server [socket: path]: nothing -> nothing {
    let pid = $socket | find-server-pid

    if $pid == null {
        if ($socket | is-alive) { fail $'Cannot find the test server on ($socket).' }

        return
    }

    timeout --kill-after=1 2 nvim --headless --clean --server $socket --remote-send <C-\><C-N>:qall!<CR> | complete | ignore

    if (wait-until --attempts 100 { not (is-test-process $pid $socket) }) { return }

    for signal in [CONT TERM KILL] {
        if not (is-test-process $pid $socket) { return }

        ^kill -s $signal $pid | complete | ignore

        if $signal != CONT and (wait-until --attempts 100 { not (is-test-process $pid $socket) }) { return }
    }

    if (is-test-process $pid $socket) { fail $'Cannot stop the test server on ($socket).' }
}

# Stop every server before reporting cleanup failures.
export def stop-servers [...sockets: path]: nothing -> nothing {
    mut failures = []

    for socket in $sockets {
        let failure = try {
            stop-server $socket

            null
        } catch {|err|
            $err.msg
        }

        if $failure != null { $failures ++= [$failure] }
    }

    if ($failures | is-not-empty) { fail ($failures | str join (char nl)) }
}

# Run a closure, then a cleanup closure also when the first one fails.
export def finally [cleanup: closure, body: closure]: nothing -> nothing {
    try {
        do $body
    } catch {|err|
        try {
            do $cleanup
        } catch {|cleanup_err|
            print --stderr $'Cleanup failed: ($cleanup_err.msg)'
        }

        error make $err
    }

    do $cleanup
}

# Return a PATH that puts a directory before the current PATH.
def with-bin [bin: path]: nothing -> string {
    [$bin] | append $env.PATH | str join (char esep)
}

# Check whether a process still belongs to this temporary test directory.
def is-test-process [pid: int, root: path]: nothing -> bool {
    let process = ^ps -ww -o args= -p $pid | complete

    $process.exit_code == 0 and ($process.stdout | str contains $root)
}

# Stop servers and loaders that belong to a temporary test directory.
export def stop-test-processes [root: path]: nothing -> nothing {
    let failure = try {
        stop-servers ...(glob ($root | path join '**/*.sock'))

        null
    } catch {|err|
        $err.msg
    }

    mut failures = if $failure == null { [] } else { [$failure] }

    for pid_file in (glob ($root | path join '**/*.pid')) {
        let pid = try {
            open --raw $pid_file | into int
        } catch {
            null
        }

        if $pid == null or not (is-test-process $pid $root) { continue }

        ^kill -s CONT $pid | complete | ignore
        ^kill -s TERM $pid | complete | ignore

        if not (wait-until { not (is-test-process $pid $root) }) {
            if (is-test-process $pid $root) {
                ^kill -s KILL $pid | complete | ignore
            }

            if not (wait-until { not (is-test-process $pid $root) }) {
                $failures ++= [$'Cannot stop the test process ($pid).']
            }
        }
    }

    if ($failures | is-not-empty) { fail ($failures | str join (char nl)) }
}

# Run a closure with the shims on PATH and a log file of their calls.
export def with-shim-env [
    root: path
    bin: path
    body: closure
    --log: string = 'calls.log'
]: nothing -> nothing {
    finally {|| stop-test-processes $root } {
        with-env {
            XDG_STATE_HOME: $root
            XDG_CONFIG_HOME: $root
            XDG_DATA_HOME: $root
            HOME: $root
            NSM_SESSION: ''
            NSM_SCOPE: ''
            PATH: (with-bin $bin)
            SHIM_LOG: ($root | path join $log)
        } {
            do $body
        } | ignore
    }
}

# Check whether a test process is stopped by a signal.
export def is-stopped [pid: int]: nothing -> bool {
    let state = ^ps -o stat= -p $pid | complete

    $state.exit_code == 0 and ($state.stdout | str trim | str starts-with T)
}

# Run a command while recording any Neovim remote query.
export def probe-stalled-command [root: path, ...command: string]: nothing -> record {
    let bin = $root | path join probe-bin
    let marker = $root | path join remote-query
    let nvim = which nvim | where type == external | get --optional 0.path

    if $nvim == null { fail 'Neovim is required for the stalled-server probe.' }

    make-dir $bin

    write-shim ($bin | path join nvim) [
        'for arg in "$@"; do'
        '    case "$arg" in'
        '        --remote*) printf "%s\n" "$arg" >> "$REMOTE_QUERY_LOG" ;;'
        '    esac'
        done
        'exec "$REAL_NVIM" "$@"'
    ]

    let result = with-env {PATH: (with-bin $bin), REAL_NVIM: $nvim, REMOTE_QUERY_LOG: $marker} {
        timeout --kill-after=2 20 ...$command | complete
    }
    {
        result: $result
        queried: ($marker | path exists)
    }
}

# Point the socket of a stored session at a path.
export def set-socket [root: path, name: string, socket: path]: nothing -> nothing {
    query-store ($root | path join nsm sessions.db) 'update sessions set socket = :socket where name = :name' --params {name: $name, socket: $socket} | ignore
}

# Run the `test *` commands of a test file, each in its own process.
export def run-tests [file: path]: nothing -> nothing {
    print '🧪 Running tests...'

    let script = (
        [
            ('let file_path = ' + ($file | to nuon))
            ('source ' + ($file | to nuon))
            'let cmds = (scope commands | where {|command| ($command.type == "custom") and ($command.name | str starts-with "test ") and not ($command.description | str starts-with "ignore") } | get name)'
            'if ($cmds | is-empty) { error make {msg: $"No tests in ($file_path)."} }'
            'for test in $cmds {'
            '  print $"\u{1F539} ($test)"'
            '  nu --no-config-file --commands $"source ($file_path | to nuon); ($test)"'
            '}'
        ]
        | str join (char nl)
    )

    nu --no-config-file --commands $script

    print '✅ Tests completed successfully'
}
