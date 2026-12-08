# nu-lint-ignore-file: catch_builtin_error_try, contains_to_regex_op, redundant_ignore, try_instead_of_do, unhandled_external_error, unused_helper_functions

use std/assert
use ./fixtures.nu [
    finally
    get-bash
    in-root
    in-store
    is-stopped
    make-dir
    make-file
    probe-stalled-command
    query-store
    run-tests
    set-socket
    spawn-server
    stop-server
    stop-test-processes
    write-text
]
use ../../cli/server.nu [
    find-pid-in-ps
    find-server-pid
    has-unsaved-changes
    is-alive
    wait-until
]
use ../../cli/store.nu [get-session list-sessions save-session]

def main []: nothing -> nothing { run-tests $env.CURRENT_FILE }

# Run the macOS probe without any commands on PATH, with a bounded wait.
def probe-without-path [socket: path]: nothing -> record {
    let script = 'use cli/server.nu [can-connect]; with-env {PATH: []} { ' + ($socket | to nuon) + ' | can-connect | print }'
    timeout --kill-after=1 5 nu --no-config-file --commands $script | complete
}

def "test oversized-socket-paths-fail-without-removing-existing-files" []: nothing -> nothing {
    let cases = [
        {
            name: 'ASCII path'
            text: (1..150 | each { 'a' } | str join)
        }
        {
            name: 'UTF-8 path'
            text: (1..60 | each { 'é' } | str join)
        }
    ]
    for case in $cases {
        in-store {|root|
            save-session work $root | ignore
            let socket = $root | path join $'($case.text).sock'
            set-socket $root work $socket
            write-text $socket 'keep this file'
            let result = timeout 10 nu --no-config-file cli/main.nu start work | complete

            assert equal $result.exit_code 1 $case.name
            assert ($result.stderr | str contains 'socket path') $result.stderr
            assert ($result.stderr | str contains 'bytes') $result.stderr
            assert equal (open --raw $socket) 'keep this file' 'validation precedes cleanup'
            assert (not ($root | path join nsm work.pid | path exists)) 'no launcher starts'
            assert equal ('work' | get-session).socket $socket 'the stored path stays unchanged'
        }
    }
}

def "test start-preserves-a-non-socket-at-the-socket-path" []: nothing -> nothing {
    for kind in [file dir symlink dangling] {
        in-store {|root|
            let project = $root | path join project
            make-dir $project
            save-session work $project | ignore
            let socket = ('work' | get-session).socket
            let target = $root | path join target
            write-text $target 'keep this file'
            match $kind {
                file => { write-text $socket 'keep this file' }
                dir => { make-dir $socket; write-text ($socket | path join child) 'keep this file' }
                symlink => { ^ln -s $target $socket }
                dangling => { ^ln -s ($root | path join absent) $socket }
            }

            finally {|| stop-test-processes $root } {
                let result = timeout 10 nu --no-config-file cli/main.nu start work | complete
                assert ($result.exit_code != 0) $'startup refuses ($kind)'
                assert ($result.stderr | str contains $socket) $result.stderr
                assert equal ($socket | path type) (if $kind == dangling { 'symlink' } else { $kind }) $'startup preserves ($kind)'
                assert equal (open --raw $target) 'keep this file' 'startup preserves the target'
                if $kind == file { assert equal (open --raw $socket) 'keep this file' 'startup preserves the file' }
                if $kind == dir { assert equal (open --raw ($socket | path join child)) 'keep this file' 'startup preserves directory contents' }
            }
        }
    }
}

def "test start-replaces-a-stale-socket" []: nothing -> nothing {
    in-store {|root|
        let project = $root | path join project
        make-dir $project
        save-session work $project | ignore
        let socket = ('work' | get-session).socket

        finally {|| stop-test-processes $root } {
            spawn-server $socket
            let pid = $socket | find-server-pid
            assert ($pid != null) 'the first server runs'
            ^kill -s KILL $pid
            assert (wait-until { not ($socket | is-alive) }) 'the first server stops'
            assert equal ($socket | path type) socket 'the stale socket remains'
            let result = timeout 10 nu --no-config-file cli/main.nu start work | complete
            assert equal $result.exit_code 0 $result.stderr
            assert ($socket | is-alive) 'the replacement server listens'
        }
    }
}

def "test stalled-probe-forwards-options-and-spaces" []: nothing -> nothing {
    in-root {|root|
        let probe = probe-stalled-command $root bash '-c' 'printf "%s\n" "$@"' '--' '--flag' 'path with spaces'
        assert equal $probe.result.exit_code 0 $probe.result.stderr
        assert equal ($probe.result.stdout | lines) [--flag 'path with spaces']
        assert (not $probe.queried) 'the command does not query Neovim'
    }
}

def "test macos-probe-detects-listening-stalled-and-stale-sockets" []: nothing -> nothing {
    if $nu.os-info.name != macos { return }

    in-root {|root|
        let socket = $root | path join 'session with spaces.sock'
        let missing = probe-without-path $socket
        assert equal $missing.exit_code 0 $missing.stderr
        assert equal ($missing.stdout | str trim) 'false' 'a missing socket is not listening'

        finally {|| end-server $socket } {
            spawn-server $socket
            let pid = $socket | find-server-pid
            assert ($pid != null) 'the server process exists'
            let live = probe-without-path $socket
            assert equal $live.exit_code 0 $live.stderr
            assert equal ($live.stdout | str trim) 'true' 'a live server listens without Perl on PATH'

            ^kill -s STOP $pid
            assert (wait-until { is-stopped $pid }) 'the server is stalled'
            let stalled = probe-without-path $socket
            assert equal $stalled.exit_code 0 $stalled.stderr
            assert equal ($stalled.stdout | str trim) 'true' 'a stalled server still listens'

            ^kill -s KILL $pid
            assert (wait-until { not ($socket | is-alive) }) 'the server stops'
            assert ($socket | path exists) 'the socket file remains after the forced stop'
            let stale = probe-without-path $socket
            assert equal $stale.exit_code 0 $stale.stderr
            assert equal ($stale.stdout | str trim) 'false' 'a stale socket is not listening'
        }
    }
}

def "test wait-until-counts-probe-time-and-caps-sleep" []: nothing -> nothing {
    in-root {|root|
        cp --recursive cli $root
        let server = $root | path join cli server.nu
        let clock = $root | path join clock
        let calls = $root | path join calls
        let source = open --raw $server
        write-text $server ([
            'def "date now" [] { ("2026-01-01T00:00:00Z" | into datetime) + ((open --raw $env.TEST_CLOCK | into int) * 1ms) }'
            'def sleep [duration: duration] { ((open --raw $env.TEST_CLOCK | into int) + ($duration / 1ms | into int) + ($env.TEST_OVERSLEEP | into int)) | into string | save --force $env.TEST_CLOCK }'
            $source
        ] | str join (char nl))

        let cases = [
            {
                name: 'immediate success'
                probe: 0
                oversleep: 0
                found: true
                expected: {found: true, calls: 1, elapsed: 0}
            }
            {
                name: 'a slow probe exhausts the budget'
                probe: 35
                oversleep: 0
                found: false
                expected: {found: false, calls: 1, elapsed: 35}
            }
            {
                name: 'the last sleep ends at the deadline'
                probe: 7
                oversleep: 0
                found: false
                expected: {found: false, calls: 2, elapsed: 30}
            }
            {
                name: 'an oversleep prevents another probe'
                probe: 0
                oversleep: 25
                found: false
                expected: {found: false, calls: 1, elapsed: 35}
            }
        ]
        for case in $cases {
            write-text $clock '0'
            write-text $calls '0'
            let script = [
                ('use ' + ($server | to nuon) + ' [wait-until]')
                'let found = wait-until --attempts 3 {'
                '  ((open --raw $env.TEST_CLOCK | into int) + ($env.TEST_PROBE | into int)) | into string | save --force $env.TEST_CLOCK'
                '  ((open --raw $env.TEST_CALLS | into int) + 1) | into string | save --force $env.TEST_CALLS'
                '  $env.TEST_FOUND == "true"'
                '}'
                '{found: $found, calls: (open --raw $env.TEST_CALLS | into int), elapsed: (open --raw $env.TEST_CLOCK | into int)} | to json --raw | print'
            ] | str join (char nl)
            let result = with-env {
                TEST_CLOCK: $clock
                TEST_CALLS: $calls
                TEST_PROBE: $case.probe
                TEST_OVERSLEEP: $case.oversleep
                TEST_FOUND: $case.found
            } {
                timeout --kill-after=1 5 nu --no-config-file --commands $script | complete
            }
            assert equal $result.exit_code 0 $result.stderr
            assert equal ($result.stdout | from json) $case.expected $case.name
        }
    }
}

def "test process-listing-matches-the-exact-socket" []: nothing -> nothing {
    let listing = [
        '   99 /usr/bin/nvim --headless --listen /tmp/project with spacesXsock'
        '  100 /usr/bin/nvim --headless --listen /tmp/project with spaces.sock2'
        '  101 /usr/bin/nvim --headless --listen /tmp/project with spaces.sock'
        '  102 /usr/bin/nvim --headless --listen /tmp/other.sock'
    ] | str join (char nl)
    let cases = [
        {
            name: 'socket with spaces and a literal dot'
            socket: '/tmp/project with spaces.sock'
            expected: 101
        }
        {
            name: 'socket with similar prefix'
            socket: '/tmp/project with spaces.sock2'
            expected: 100
        }
        {name: 'missing socket', socket: /tmp/missing.sock, expected: null}
    ]
    for case in $cases {
        assert equal ($listing | find-pid-in-ps $case.socket) $case.expected $case.name
    }
}

def "test cleanup-stops-every-server-after-a-failure" []: nothing -> nothing {
    in-root {|root|
        let first = $root | path join first.sock
        let second = $root | path join second.sock
        let primary = 'primary test failure'
        let failure_span = (metadata $primary).span
        let failure = try {
            finally {|| stop-test-processes $root } {
                spawn-server $first
                spawn-server $second
                error make {
                    msg: $primary
                    labels: [
                        {text: 'Primary failure', span: $failure_span}
                    ]
                }
            }
            ''
        } catch {|err| $err.msg }
        assert equal $failure $primary
        assert equal ($first | find-server-pid) null 'the first server exits'
        assert equal ($second | find-server-pid) null 'the second server exits'
    }
}

def "test cleanup-does-not-signal-a-regex-lookalike-process" []: nothing -> nothing {
    in-root {|root|
        let target = $root | path join owned.one
        let other = $root | path join ownedXone
        let pid_file = $root | path join other.pid
        let release = $root | path join release
        make-dir $target
        make-dir $other

        finally {||
            write-text $release ''
            let pid = try { open --raw $pid_file | into int } catch { null }
            if $pid != null {
                assert (wait-until {
                    let process = ^ps -o stat= -p $pid | complete
                    $process.exit_code != 0 or ($process.stdout | str trim | str starts-with Z)
                }) 'the test process stops'
            }
        } {
            let script = 'printf %s $$ > "$1"; while [ ! -f "$2" ]; do sleep 0.05; done'
            job spawn { bash -c $script bash $pid_file $release $other | complete | ignore } | ignore
            assert (wait-until { $pid_file | path exists }) 'the unrelated process starts'
            let pid = open --raw $pid_file | into int
            write-text ($target | path join other.pid) ($pid | into string)

            stop-test-processes $target
            let process = ^ps -o stat= -p $pid | complete
            assert ($process.exit_code == 0 and not ($process.stdout | str trim | str starts-with Z)) 'the unrelated process remains alive'
        }
    }
}

def "test cleanup-reports-shutdown-failure-with-the-primary-error" []: nothing -> nothing {
    in-root {|root|
        let socket = $root | path join stalled.sock
        let bin = $root | path join bin
        make-dir $bin
        write-text ($bin | path join kill) $'#!(get-bash)(char nl)exit 1'
        chmod +x ($bin | path join kill)
        finally {|| end-server $socket } {
            spawn-server $socket
            let pid = $socket | find-server-pid
            ^kill -s STOP $pid
            let script = 'use tests/cli/fixtures.nu [finally stop-server]; finally {|| stop-server ' + ($socket | to nuon) + ' } { error make {msg: "primary test failure"} }'
            let result = with-env {PATH: ($env.PATH | prepend $bin)} {
                timeout 20 nu --no-config-file --commands $script | complete
            }
            assert ($result.exit_code != 0 and $result.exit_code != 124) 'cleanup is bounded and preserves the failure'
            assert ($result.stderr =~ 'primary test failure') $result.stderr
            assert ($result.stderr =~ 'Cleanup failed:') $result.stderr
        }
    }
}

def "test start-uses-the-stored-socket-and-records-the-attachment" []: nothing -> nothing {
    in-store {|root|
        let project = $root | path join project
        let socket = $root | path join custom.sock
        make-dir $project
        save-session demo $project
        set-socket $root demo $socket

        finally {|| stop-server $socket } {
            let result = nu --no-config-file cli/main.nu start demo | complete
            assert equal $result.exit_code 0 $result.stderr
            assert equal ($result.stdout | str trim) $socket 'stdout is the stored socket'
            let answer = nvim --headless --clean --server $socket --remote-expr 'getcwd()' | complete
            assert equal ($answer.stdout | str trim) $project 'the real server listens on the stored socket'
            let attached = query-store ($root | path join nsm sessions.db) 'select attached_at from sessions where name = :name' --params {name: demo} | first
            assert ($attached.attached_at != null) 'the session counts as attached'
        }
    }
}

def "test kill-guards-unsaved-changes" []: nothing -> nothing {
    in-store {|root|
        let project = $root | path join project
        let file = $project | path join notes.txt
        let socket = $root | path join dirty.sock
        let clean_socket = $root | path join clean.sock
        make-dir $project
        make-file $file
        save-session dirty $project
        save-session clean $project
        set-socket $root dirty $socket
        set-socket $root clean $clean_socket

        finally {|| stop-server $socket } {
            spawn-server $socket $file
            nvim --headless --server $socket --remote-send '<C-\><C-N>:normal! ix<CR>'
            assert (wait-until { 'dirty' | has-unsaved-changes }) 'the buffer is modified'

            let refused = nu --no-config-file cli/main.nu kill dirty | complete
            assert equal $refused.exit_code 3 'kill refuses a dirty session with the unsaved code'
            assert (($refused.stderr =~ 'has unsaved changes')) $refused.stderr
            assert ($socket | is-alive) 'a refused kill keeps the server'
            assert equal ('dirty' | get-session | get name) dirty 'a refused kill keeps the session'

            let forced = nu --no-config-file cli/main.nu kill dirty --force | complete
            assert equal $forced.exit_code 0 $forced.stderr
            assert equal ($forced.stdout | str trim) 'Stopped dirty.'
            assert (not ($socket | is-alive)) 'a forced kill stops the server'
        }

        finally {|| stop-server $clean_socket } {
            spawn-server $clean_socket

            let stopped = nu --no-config-file cli/main.nu kill clean | complete
            assert equal $stopped.exit_code 0 $stopped.stderr
            assert equal ($stopped.stdout | str trim) 'Stopped clean.' 'a clean session stops'
            assert equal (list-sessions) [] 'every killed session is gone'
        }
    }
}

def "test kill-refuses-an-unlisted-modified-buffer" []: nothing -> nothing {
    in-store {|root|
        let file = $root | path join notes.txt
        let socket = $root | path join unlisted.sock
        make-file $file
        save-session unlisted $root
        set-socket $root unlisted $socket

        finally {|| stop-server $socket } {
            spawn-server $socket $file
            let unlisted = nvim --headless --clean --server $socket --remote-expr 'execute("setlocal nobuflisted")' | complete
            assert equal $unlisted.exit_code 0 $unlisted.stderr
            let changed = nvim --headless --clean --server $socket --remote-expr 'setbufline(1, 1, "unlisted change")' | complete
            assert equal $changed.exit_code 0 $changed.stderr
            let answer = nvim --headless --clean --server $socket --remote-expr '&modified . "," . &buflisted' | complete
            assert equal ($answer.stdout | str trim) 1,0 'the unlisted buffer is modified'

            let result = nu --no-config-file cli/main.nu kill unlisted | complete
            assert equal $result.exit_code 3 $result.stderr
            assert ($socket | is-alive) 'the server remains available'
        }
    }
}

def "test kill-preserves-changes-made-after-the-preflight" []: nothing -> nothing {
    in-store {|root|
        let file = $root | path join notes.txt
        let socket = $root | path join late.sock
        let bin = $root | path join bin
        let nvim_path = which nvim | where type == external | get --optional 0.path
        assert ($nvim_path != null) 'Neovim is available'
        make-file $file
        make-dir $bin
        save-session late $root
        set-socket $root late $socket

        let shim = [
            $'#!(get-bash)'
            'for arg in "$@"; do'
            '  if [ "$arg" = "--remote-send" ]; then'
            ('    ' + $'"($nvim_path)" --headless --clean --server "($socket)" --remote-expr ' + "\"setbufline(1, 1, 'late change')\" >/dev/null")
            '    break'
            '  fi'
            done
            $'exec "($nvim_path)" "$@"'
        ] | str join (char nl)
        write-text ($bin | path join nvim) $shim
        chmod +x ($bin | path join nvim)

        finally {|| stop-server $socket } {
            spawn-server $socket $file
            let configured = nvim --headless --clean --server $socket --remote-expr 'execute("set autowriteall")' | complete
            assert equal $configured.exit_code 0 $configured.stderr
            let result = with-env {PATH: ($env.PATH | prepend $bin)} {
                nu --no-config-file cli/main.nu kill late | complete
            }
            assert equal $result.exit_code 3 $result.stderr
            assert ($socket | is-alive) 'the server remains available'
            let text = nvim --headless --clean --server $socket --remote-expr 'getline(1)' | complete
            assert equal ($text.stdout | str trim) 'late change'
            assert equal (open --raw $file) '' 'the file remains unchanged'
            let option = nvim --headless --clean --server $socket --remote-expr &autowriteall | complete
            assert equal ($option.stdout | str trim) '1' 'the server keeps its option'
        }
    }
}

def "test start-runs-the-server-in-the-project" []: nothing -> nothing {
    in-store {|root|
        let project = $root | path join project
        make-dir $project
        save-session demo $project
        let socket = ('demo' | get-session).socket

        finally {|| stop-server $socket } {
            let result = nu --no-config-file cli/main.nu start demo | complete

            assert equal $result.exit_code 0 $result.stderr
            let answer = nvim --headless --clean --server $socket --remote-expr 'getcwd()' | complete
            assert equal ($answer.stdout | str trim) $project 'the server runs in the project'
            let name = nvim --headless --clean --server $socket --remote-expr '$NSM_SESSION' | complete
            assert equal ($name.stdout | str trim) demo 'the server knows its session name'
        }
    }
}

def "test force-kill-targets-the-exact-socket" []: nothing -> nothing {
    in-store {|root|
        let target = $root | path join 'session with spaces.sock'
        let other = $root | path join 'session with spaces.sock2'
        save-session target $root
        save-session other $root
        set-socket $root target $target
        set-socket $root other $other

        finally {|| end-server $target; end-server $other } {
            spawn-server $target
            spawn-server $other
            let pid = $target | find-server-pid
            assert ($pid != null) 'the target process is found'
            ^kill -s STOP $pid

            let result = nu --no-config-file cli/main.nu kill target --force | complete
            assert equal $result.exit_code 0 $result.stderr
            assert (not ($target | is-alive)) 'the target server stops'
            assert ($other | is-alive) 'the server with a similar socket remains'
            let answer = nvim --headless --clean --server $other --remote-expr '1' | complete
            assert equal ($answer.stdout | str trim) '1' 'the other server still answers'
        }
    }
}

def "test start-does-not-leak-inherited-files" []: nothing -> nothing {
    in-store {|root|
        let project = $root | path join project
        let leak = $root | path join leak.txt
        let fifo = $root | path join inherited.pipe
        make-dir $project
        write-text $leak x
        let created = mkfifo $fifo | complete
        assert equal $created.exit_code 0 $created.stderr
        save-session demo $project
        let socket = ('demo' | get-session).socket

        finally {|| stop-server $socket } {
            let script = 'exec 9<"$1"; exec 10<>"$2"; exec nu --no-config-file cli/main.nu start demo'
            let result = bash -c $script -- $leak $fifo | complete

            assert equal $result.exit_code 0 $result.stderr
            # Wait for the end of the startup, while Neovim still opens and closes files.
            let ready = nvim --headless --clean --server $socket --remote-expr '1' | complete
            assert equal $ready.exit_code 0 $ready.stderr
            let pid = $socket | find-server-pid
            let held = if $nu.os-info.name == macos {
                lsof -p $pid | lines | where { let line = $in; [$leak $fifo] | any {|path| $line | str ends-with $path } }
            } else {
                ls --long $'/proc/($pid)/fd' | where target in [$leak $fifo]
            }

            assert equal ($held | length) 0 'the server does not hold its parent’s file or pipe'
        }
    }
}

def "test start-restores-the-session-buffers" []: nothing -> nothing {
    in-store {|root|
        let project = $root | path join project
        let file = $project | path join notes.txt
        make-dir $project
        write-text $file 'session content'
        write-text ($root | path join .nsm.nuon) ({restore: {file: Session.vim}} | to nuon)
        save-session demo $project
        let socket = ('demo' | get-session).socket

        let saved = do {
            cd $project
            nvim --headless --clean notes.txt -c 'mksession! Session.vim' -c qa! | complete
        }
        assert equal $saved.exit_code 0 $saved.stderr

        finally {|| stop-server $socket } {
            let started = nu --no-config-file cli/main.nu start demo | complete
            assert equal $started.exit_code 0 $started.stderr
            let restored = nvim --headless --clean --server $socket --remote-expr 'expand("%:p")' | complete
            assert equal $restored.exit_code 0 $restored.stderr
            assert equal ($restored.stdout | str trim) $file 'the saved buffer is restored'
        }
    }
}

# End a server with a KILL signal, also when it is stalled.
def end-server [socket: path]: nothing -> nothing {
    let pid = $socket | find-server-pid

    if $pid != null {
        let signal = ^kill -s KILL $pid | complete
        let reason = if $signal.exit_code == 0 { '' } else { $': ($signal.stderr | str trim)' }
        assert (wait-until {
            let state = ^ps -o stat= -p $pid | complete
            $state.exit_code != 0 or ($state.stdout | str trim | str starts-with Z)
        }) $'the server on ($socket) exits($reason)'
    }
}

def "test kill-bounds-a-remote-client-that-ignores-term" []: nothing -> nothing {
    for case in [
        {
            name: query
            arguments: []
            exit: 3
        }
        {
            name: shutdown
            arguments: [--force]
            exit: 0
        }
    ] {
        in-store {|root|
            let socket = $root | path join target.sock
            let bin = $root | path join bin
            let pid_file = $root | path join client.pid
            let child_file = $root | path join child.pid
            let child_marker = $root | path join client-child
            make-dir $bin
            save-session target $root
            set-socket $root target $socket
            spawn-server $socket
            write-text ($bin | path join nvim) ([
                $'#!(get-bash)'
                'trap "" TERM'
                'printf %s $$ > "$SHIM_PID"'
                "bash -c 'trap \"\" TERM; while :; do sleep 1; done' \"$SHIM_CHILD_MARKER\" &"
                'printf %s $! > "$SHIM_CHILD_PID"'
                wait
            ] | str join (char nl))
            chmod +x ($bin | path join nvim)

            finally {||
                for file in [$pid_file $child_file] {
                    let pid = try { open --raw $file | into int } catch { null }
                    if $pid != null {
                        let process = ^ps -ww -o args= -p $pid | complete
                        if $process.exit_code == 0 and ($process.stdout | str contains $root) {
                            ^kill -s KILL $pid | complete | ignore
                        }
                    }
                }
                stop-server $socket
            } {
                let started = date now
                let result = with-env {
                    PATH: ($env.PATH | prepend $bin)
                    SHIM_PID: $pid_file
                    SHIM_CHILD_PID: $child_file
                    SHIM_CHILD_MARKER: $child_marker
                } {
                    timeout --kill-after=2 12 nu --no-config-file cli/main.nu kill target ...$case.arguments | complete
                }
                assert equal $result.exit_code $case.exit $'($case.name): ($result.stderr)'
                assert ((date now) - $started < 12sec) $case.name
                let child = open --raw $child_file | into int
                let state = ^ps -o stat= -p $child | complete
                assert ($state.exit_code != 0 or ($state.stdout | str trim | str starts-with Z)) 'the remote client leaves no child process'
                if $case.name == query {
                    assert ($result.stderr | str contains 'does not answer') $result.stderr
                    assert ($socket | is-alive) 'the query leaves the server running'
                } else {
                    assert (not ($socket | is-alive)) 'the forced shutdown stops the server'
                }
            }
        }
    }
}

def "test kill-handles-a-stalled-server" []: nothing -> nothing {
    in-store {|root|
        let project = $root | path join project
        let socket = $root | path join stalled.sock
        make-dir $project
        save-session stalled $project
        set-socket $root stalled $socket

        finally {|| end-server $socket } {
            spawn-server $socket
            let pid = $socket | find-server-pid
            assert ($pid != null) 'the server process is found by its socket'
            assert equal (($root | path join unused.sock) | find-server-pid) null 'an unused socket has no process'

            ^kill -s STOP $pid
            let started = date now
            let refused = nu --no-config-file cli/main.nu kill stalled | complete

            assert equal $refused.exit_code 3 'a stalled server is refused with the unsaved code'
            assert ($refused.stderr =~ 'does not answer') $refused.stderr
            assert ((date now) - $started < 6sec) 'the refusal does not wait for long'
            assert equal ('stalled' | get-session | get name) stalled 'a refused kill keeps the session'

            let forced_started = date now
            let forced = nu --no-config-file cli/main.nu kill stalled --force | complete

            assert equal $forced.exit_code 0 $forced.stderr
            assert ((date now) - $forced_started < 8sec) 'a forced kill ends a stopped server without polling for the signal'
            assert (not ($socket | path exists)) 'a forced kill removes the socket'
            assert equal ($socket | find-server-pid) null 'a forced kill ends the process'
            assert equal (list-sessions) [] 'a forced kill forgets the session'
            assert ((date now) - $started < 12sec) 'a forced kill does not hang'
        }
    }
}

def "test list-does-not-wait-on-stalled-servers" []: nothing -> nothing {
    in-store {|root|
        let project = $root | path join project
        let first = $root | path join first.sock
        let second = $root | path join second.sock
        make-dir $project
        save-session first $project
        save-session second $project
        set-socket $root first $first
        set-socket $root second $second

        finally {|| end-server $first; end-server $second } {
            spawn-server $first
            spawn-server $second
            let pids = [($first | find-server-pid) ($second | find-server-pid)]
            for pid in $pids {
                ^kill -s STOP $pid
                assert (wait-until { is-stopped $pid }) 'the server is stalled'
            }

            let probe = probe-stalled-command $root nu '--no-config-file' cli/main.nu list
            assert ($pids | all {|pid| is-stopped $pid }) 'the servers remain stalled'
            assert (not $probe.queried) 'list does not query stalled servers'
            let result = $probe.result
            assert equal $result.exit_code 0 $result.stderr
            assert equal ($result.stdout | lines | where ($it =~ '● active') | length) 2 'list reports stalled servers without waiting for replies'
        }
    }
}

def "test kill-all-stops-clean-sessions-and-refuses-dirty-ones" []: nothing -> nothing {
    in-store {|root|
        let project = $root | path join project
        let file = $project | path join notes.txt
        make-dir $project
        make-file $file
        save-session clean $project
        save-session dirty $project
        let clean_socket = $root | path join clean.sock
        let dirty_socket = $root | path join dirty.sock
        set-socket $root clean $clean_socket
        set-socket $root dirty $dirty_socket

        finally {|| stop-test-processes $root } {
            spawn-server $clean_socket
            spawn-server $dirty_socket $file
            nvim --headless --server $dirty_socket --remote-send '<C-\><C-N>:normal! ix<CR>'
            assert (wait-until { 'dirty' | has-unsaved-changes }) 'the buffer is modified'

            let refused = nu --no-config-file cli/main.nu kill --all | complete
            assert equal $refused.exit_code 3 'kill --all refuses a dirty session with the unsaved code'
            assert ((($refused.stderr | ansi strip) =~ 'These sessions have unsaved changes: dirty.')) $refused.stderr
            assert ($clean_socket | is-alive) 'a refused kill --all keeps every server'

            let forced = nu --no-config-file cli/main.nu kill --all --force | complete
            assert equal $forced.exit_code 0 $forced.stderr
            assert equal ($forced.stdout | lines | sort) ['Stopped clean.' 'Stopped dirty.']
            assert (not ($clean_socket | is-alive)) 'the clean server stops'
            assert (not ($dirty_socket | is-alive)) 'the dirty server stops'
            assert equal (list-sessions) [] 'every session is gone'
        }

        let missing = nu --no-config-file cli/main.nu kill ghost | complete
        assert equal $missing.exit_code 1 'another failure keeps the generic code'
        assert ((($missing.stderr | ansi strip) =~ 'No session is named ghost.')) $missing.stderr

        let empty = nu --no-config-file cli/main.nu kill --all | complete
        assert equal $empty.exit_code 0 $empty.stderr
        assert (((($empty.stderr | ansi strip) =~ '\[W\]') and (($empty.stderr | ansi strip) =~ 'No sessions.'))) $empty.stderr
    }
}
