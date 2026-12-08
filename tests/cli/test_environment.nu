# nu-lint-ignore-file: catch_builtin_error_try, contains_to_regex_op, external_script_as_argument, max_positional_params, redundant_ignore, redundant_nu_subprocess, unhandled_external_error, unused_helper_functions

use std/assert
use ../../cli/server.nu [is-alive wait-until]
use ../../cli/store.nu [create-store get-session save-session]
use ./fixtures.nu [
    finally
    get-bash
    in-root
    make-dir
    query-store
    run-tests
    with-shim-env
    write-text
]

def main []: nothing -> nothing { run-tests $env.CURRENT_FILE }

def make-bin [root: path]: nothing -> string {
    let bin = $root | path join bin
    make-dir $bin
    $bin
}

def make-tool-shim [path: path, tool: string, body: string]: nothing -> nothing {
    let bash = get-bash

    write-text $path (
        [$"#!($bash)" $"printf '%s\\n' \"($tool) $*\" >> \"$SHIM_LOG\"" $body]
        | str join (char nl)
    )
    chmod +x $path
}

def make-background-setsid-shim [path: path]: nothing -> nothing {
    write-text $path ([$"#!(get-bash)" shift '"$@" &'] | str join (char nl))
    chmod +x $path
}

def make-environment-shims [bin: path]: nothing -> nothing {
    (make-tool-shim
        ($bin | path join direnv)
        direnv
        'shift 2; export ENV_FROM=direnv; exec "$@"'
    )
    (make-tool-shim
        ($bin | path join devenv)
        devenv
        'shift 2; export ENV_FROM=devenv; exec "$@"'
    )
}

# Run a command in a background process and publish its result atomically.
def start-command [output: path, ...command: string]: nothing -> nothing {
    let marker = $'($output).started'
    let pid_file = $'($output).pid'
    let temporary = $'($output).tmp'
    let script = (
        '$nu.pid | into string | save --force ' + ($pid_file | to nuon)
        + '; exec ' + ($command | each {|part| $part | to nuon } | str join ' ')
    )
    write-text $marker ''
    job spawn {
        let result = nu --no-config-file --commands $script | complete
        $result | to json | save --force $temporary
        mv --force $temporary $output
    } | ignore
}

# Record real lock attempts without changing the CLI.
def observe-locks [root: path]: nothing -> nothing {
    let db = $root | path join nsm sessions.db
    query-store $db 'create table test_lock_attempts (name text, owner integer)' | ignore
    query-store $db 'create trigger test_lock_attempt before insert on session_locks begin insert into test_lock_attempts values (new.name, new.owner); end' | ignore
}

# Wait for a specific command to attempt the contested session lock.
def wait-for-lock-attempt [root: path, output: path, name: string]: nothing -> bool {
    let db = $root | path join nsm sessions.db
    let pid_file = $'($output).pid'
    wait-until --attempts 1000 {
        let pid = try { open --raw $pid_file | into int } catch { null }
        if $pid == null { return false }
        let attempts = try {
            query-store $db 'select owner from test_lock_attempts where name = :name and owner = :owner' --params {name: $name, owner: $pid}
        } catch { [] }
        ($attempts | length) > 0
    }
}

# Release the loader and wait for every command that the test started.
def finish-commands [release: path, ...outputs: path]: nothing -> nothing {
    write-text $release ''
    for output in $outputs {
        if not ($'($output).started' | path exists) { continue }
        if (wait-until --attempts 1000 { $output | path exists }) { continue }

        let pid_file = $'($output).pid'
        let pid = try {
            open --raw $pid_file | into int
        } catch {
            null
        }
        if $pid != null {
            let parent = ^ps -o ppid= -p $pid | complete
            if $parent.exit_code == 0 and ($parent.stdout | str trim) == ($nu.pid | into string) {
                ^kill -s TERM $pid | complete | ignore
                wait-until --attempts 500 { $output | path exists } | ignore
            }
        }
        let output_span = (metadata $output).span
        error make {
            msg: $'The command did not finish: ($output)'
            labels: [
                {text: 'Pending command', span: $output_span}
            ]
        }
    }
}

def get-environment-answer [nvim_path: path, socket: path]: nothing -> string {
    let result = ^$nvim_path --headless --clean --server $socket --remote-expr '$ENV_FROM' | complete
    assert equal $result.exit_code 0 $result.stderr
    $result.stdout | str trim
}

def "test start-loads-the-direnv-environment" []: nothing -> nothing {
    in-root {|root|
        let project = $root | path join project
        let bin = make-bin $root
        make-dir $project
        make-background-setsid-shim ($bin | path join setsid)
        make-environment-shims $bin
        let nvim_path = which nvim | where type == external | get --optional 0.path
        write-text ($project | path join .envrc) ''
        let host_config = $root | path join host-config
        make-dir $host_config
        write-text ($host_config | path join .nsm.nuon) ({start: {environment: false}} | to nuon)

        with-env {XDG_CONFIG_HOME: $host_config} {
            with-shim-env $root $bin {
                let result = nu --no-config-file cli/main.nu start $project | complete

                assert equal $result.exit_code 0 $result.stderr
                assert equal (get-environment-answer $nvim_path ($result.stdout | str trim)) direnv 'the server runs inside direnv'
                assert ($result.stderr | str contains 'Loading the environment of project with direnv') $result.stderr
            }
        }
    }
}

def "test start-loads-devenv-without-an-envrc" []: nothing -> nothing {
    in-root {|root|
        let project = $root | path join project
        let bin = make-bin $root
        make-dir $project
        make-background-setsid-shim ($bin | path join setsid)
        make-environment-shims $bin
        let nvim_path = which nvim | where type == external | get --optional 0.path
        write-text ($project | path join devenv.nix) ''
        let host_config = $root | path join host-config
        make-dir $host_config
        write-text ($host_config | path join .nsm.nuon) ({start: {environment: false}} | to nuon)

        with-env {XDG_CONFIG_HOME: $host_config} {
            with-shim-env $root $bin {
                let result = nu --no-config-file cli/main.nu start $project | complete

                assert equal $result.exit_code 0 $result.stderr
                assert equal (get-environment-answer $nvim_path ($result.stdout | str trim)) devenv 'the server runs inside devenv'
            }
        }
    }
}

def "test start-skips-project-environment-when-disabled" []: nothing -> nothing {
    for file in [.envrc devenv.nix] {
        in-root {|root|
            let project = $root | path join project
            let bin = make-bin $root
            let log = $root | path join calls.log
            make-dir $project
            make-background-setsid-shim ($bin | path join setsid)
            make-environment-shims $bin
            write-text ($project | path join $file) ''
            write-text ($root | path join .nsm.nuon) ({start: {environment: false}} | to nuon)

            with-shim-env $root $bin {
                let result = nu --no-config-file cli/main.nu start $project | complete
                assert equal $result.exit_code 0 $result.stderr
                let answer = nvim --headless --clean --server ($result.stdout | str trim) --remote-expr '1' | complete
                assert equal ($answer.stdout | str trim) '1' $file
                assert (not ($log | path exists)) $'the loader for ($file) does not run'
            }
        }
    }
}

def "test start-refuses-a-failed-pid-file-write" []: nothing -> nothing {
    let cases = [
        {name: 'without an environment loader', environment: false}
        {name: 'with an environment loader', environment: true}
    ]
    for case in $cases {
        in-root {|root|
            let project = $root | path join project
            let bin = make-bin $root
            let blocked = $root | path join pid-target
            let log = $root | path join calls.log
            let socket = $root | path join nsm project.sock
            let nvim = which nvim | where type == external | get --optional 0.path
            assert ($nvim != null) 'Neovim is available'
            make-dir $project
            make-dir $blocked
            write-text ($bin | path join setsid) ([
                $'#!(get-bash)'
                shift
                'set -- "$1" "$2" "$3" "$4" "$PID_FAILURE_PATH" "${@:6}"'
                '"$@" &'
            ] | str join (char nl))
            chmod +x ($bin | path join setsid)
            make-tool-shim ($bin | path join nvim) nvim 'exec "$REAL_NVIM" "$@"'
            make-tool-shim ($bin | path join direnv) direnv 'shift 2; exec "$@"'
            if $case.environment { write-text ($project | path join .envrc) '' }

            with-shim-env $root $bin {
                with-env {PID_FAILURE_PATH: $blocked, REAL_NVIM: $nvim} {
                    let result = timeout --kill-after=2 20 nu --no-config-file cli/main.nu start $project | complete
                    assert equal $result.exit_code 1 $case.name
                    assert ($result.stderr | str contains $blocked) $result.stderr
                    assert (not ($log | path exists)) $'($case.name): no loader or Neovim starts'
                    assert (not ($socket | is-alive)) $'($case.name): no server listens'
                }
            }
        }
    }
}

def "test failed-loader-reports-the-text-tail-after-large-binary-output" []: nothing -> nothing {
    in-root {|root|
        let project = $root | path join project
        let bin = make-bin $root
        make-dir $project
        make-tool-shim ($bin | path join direnv) direnv 'head -c 1048576 /dev/zero; printf "\\377\\n"; i=0; while [ "$i" -lt 12 ]; do printf "\\033[31mdirenv: detail %s\\033[0m\\n" "$i"; i=$((i+1)); done; exit 1'
        make-background-setsid-shim ($bin | path join setsid)
        write-text ($project | path join .envrc) ''

        with-shim-env $root $bin {
            let result = timeout 10 nu --no-config-file cli/main.nu start $project | complete
            let text = $result.stderr | ansi strip
            assert equal $result.exit_code 1 $result.stderr
            assert ($text | str contains 'direnv: detail 11') 'the final diagnostic survives earlier binary output'
            assert ($text | str contains 'direnv: detail 2') 'the final ten lines appear'
            assert (not ($text | str contains 'direnv: detail 0')) 'earlier output does not appear'
            assert (($result.stderr | str length) < 2000) 'the diagnostic stays bounded'
        }
    }
}

def "test start-fails-at-once-when-the-environment-is-blocked" []: nothing -> nothing {
    in-root {|root|
        let project = $root | path join project
        let bin = make-bin $root
        make-dir $project
        make-tool-shim ($bin | path join direnv) direnv 'echo "direnv: error .envrc is blocked" >&2; exit 1'
        make-background-setsid-shim ($bin | path join setsid)
        write-text ($project | path join .envrc) ''

        with-shim-env $root $bin {
            let result = timeout 10 nu --no-config-file cli/main.nu start $project | complete
            assert equal $result.exit_code 1 'the start fails promptly'
            assert ($result.stderr | str contains 'is blocked') $result.stderr
            assert ($result.stderr | str contains 'did not load') $result.stderr
        }
    }
}

def "test start-fails-at-once-when-another-process-has-the-session-variable" []: nothing -> nothing {
    in-root {|root|
        let project = $root | path join project
        let bin = make-bin $root
        let release = $root | path join unrelated-release
        let pid_file = $root | path join unrelated.pid
        make-dir $project
        let body = "bash -c 'while [ ! -f \"$UNRELATED_RELEASE\" ]; do sleep 0.05; done' test \"$UNRELATED_RELEASE\" >/dev/null 2>&1 & printf '%s' \"$!\" > \"$UNRELATED_PID\"; echo 'direnv: error .envrc failed' >&2; exit 1"
        make-tool-shim ($bin | path join direnv) direnv $body
        make-background-setsid-shim ($bin | path join setsid)
        write-text ($project | path join .envrc) ''

        with-shim-env $root $bin {
            with-env {UNRELATED_RELEASE: $release, UNRELATED_PID: $pid_file} {
                finally {||
                    write-text $release ''
                    let pid = try { open --raw $pid_file | into int } catch { null }
                    if $pid != null {
                        assert (wait-until {
                            let process = ^ps -o stat= -p $pid | complete
                            $process.exit_code != 0 or ($process.stdout | str trim | str starts-with Z)
                        }) 'the unrelated test process stops'
                    }
                } {
                    let result = timeout 5 nu --no-config-file cli/main.nu start $project | complete
                    assert equal $result.exit_code 1 'the start fails promptly'
                    assert ($result.stderr | str contains 'direnv: error .envrc failed') $result.stderr
                }
            }
        }
    }
}

def "test start-gives-up-after-the-configured-timeout" []: nothing -> nothing {
    in-root {|root|
        let project = $root | path join project
        let bin = make-bin $root
        let release = $root | path join release
        let socket = $root | path join nsm project.sock
        make-dir $project
        make-tool-shim ($bin | path join direnv) direnv 'while [ ! -f "$RELEASE" ]; do sleep 0.05; done; shift 2; exec "$@"'
        make-background-setsid-shim ($bin | path join setsid)
        write-text ($project | path join .envrc) ''
        write-text ($root | path join .nsm.nuon) ({start: {timeout: 1}} | to nuon)

        with-shim-env $root $bin {
            with-env {RELEASE: $release} {
                finally {||
                    write-text $release ''
                    assert (wait-until --attempts 1000 { $socket | is-alive }) 'the released loader finishes before cleanup'
                } {
                    let result = nu --no-config-file cli/main.nu start $project | complete
                    assert equal $result.exit_code 1 'the start fails'
                    assert ($result.stderr | str contains 'did not start within 1 s') $result.stderr
                }
            }
        }
    }
}

def "test start-timeout-counts-slow-probes" []: nothing -> nothing {
    in-root {|root|
        cp --recursive cli $root
        let server = $root | path join cli server.nu
        let main = $root | path join cli main.nu
        let project = $root | path join project
        let bin = make-bin $root
        let clock = $root | path join clock
        make-dir $project
        write-text ($project | path join .envrc) ''
        write-text ($root | path join .nsm.nuon) ({start: {timeout: 1}} | to nuon)
        write-text $clock '0'
        write-text ($bin | path join setsid) ([$'#!(get-bash)' 'shift; printf "%s" "$PPID" > "$5"'] | str join (char nl))
        chmod +x ($bin | path join setsid)
        make-tool-shim ($bin | path join direnv) direnv 'exit 0'

        let source = open --raw $server
        let probe = '        if ($session.socket | is-alive) or not ($session.socket | is-starting) {'
        assert ($source | str contains $probe) 'the startup probe exists'
        let slow_probe = [
            '        ((open --raw $env.TEST_CLOCK | into int) + 350) | into string | save --force $env.TEST_CLOCK'
            $probe
        ] | str join (char nl)
        write-text $server ([
            'def "date now" [] { ("2026-01-01T00:00:00Z" | into datetime) + ((open --raw $env.TEST_CLOCK | into int) * 1ms) }'
            'def sleep [duration: duration] { ((open --raw $env.TEST_CLOCK | into int) + ($duration / 1ms | into int)) | into string | save --force $env.TEST_CLOCK }'
            ($source | str replace $probe $slow_probe)
        ] | str join (char nl))

        with-shim-env $root $bin {
            with-env {TEST_CLOCK: $clock, NU_LIB_DIRS: ($root | path join cli)} {
                let result = timeout --kill-after=1 10 nu --no-config-file $main start $project | complete
                assert equal $result.exit_code 1 $result.stderr
                assert ($result.stderr | str contains 'did not start within 1 s') $result.stderr
                assert equal (open --raw $clock | into int) 1000 'slow probes count toward the startup timeout'
            }
        }
    }
}

def "test concurrent-starts-reuse-the-starting-session" []: nothing -> nothing {
    in-root {|root|
        let project = $root | path join project
        let bin = make-bin $root
        let release = $root | path join release
        let log = $root | path join calls.log
        let first = $root | path join first.json
        let second = $root | path join second.json
        make-dir $project
        make-background-setsid-shim ($bin | path join setsid)
        make-tool-shim ($bin | path join direnv) direnv 'while [ ! -f "$RELEASE" ]; do sleep 0.05; done; shift 2; exec "$@"'
        write-text ($project | path join .envrc) ''

        with-shim-env $root $bin {
            with-env {RELEASE: $release, XDG_CONFIG_HOME: $root} {
                create-store
                save-session work $project | ignore
                observe-locks $root
                finally {|| finish-commands $release $first $second } {
                    start-command $first nu '--no-config-file' cli/main.nu start $project
                    assert (wait-until { $log | path exists }) 'the first start reaches the environment loader'
                    start-command $second nu '--no-config-file' cli/main.nu start work
                    assert (wait-for-lock-attempt $root $second 'session work') 'the second start attempts the session lock'
                    assert (not ($second | path exists)) 'the second start waits for the lock'
                    write-text $release ''
                    assert (wait-until --attempts 1000 { ($first | path exists) and ($second | path exists) }) 'both starts finish'

                    let results = [$first $second] | each {|path| open $path }
                    for result in $results { assert equal $result.exit_code 0 $result.stderr }
                    assert equal (($results | get stdout | each { str trim } | uniq | length)) 1 'both starts return the same socket'
                    let socket = open $first | get stdout | str trim
                    let answer = nvim --headless --clean --server $socket --remote-expr '1' | complete
                    assert equal ($answer.stdout | str trim) '1' 'the shared server answers'
                    assert equal (open --raw $log | lines | length) 1 'the environment loads once'
                }
            }
        }
    }
}

def "test kill-waits-for-a-starting-session" []: nothing -> nothing {
    in-root {|root|
        let project = $root | path join project
        let bin = make-bin $root
        let release = $root | path join release
        let log = $root | path join calls.log
        let first = $root | path join first.json
        let second = $root | path join second.json
        make-dir $project
        make-background-setsid-shim ($bin | path join setsid)
        make-tool-shim ($bin | path join direnv) direnv 'while [ ! -f "$RELEASE" ]; do sleep 0.05; done; shift 2; exec "$@"'
        write-text ($project | path join .envrc) ''

        with-shim-env $root $bin {
            with-env {RELEASE: $release, XDG_CONFIG_HOME: $root} {
                create-store
                save-session work $project | ignore
                let socket = ('work' | get-session).socket
                observe-locks $root
                finally {|| finish-commands $release $first $second } {
                    start-command $first nu '--no-config-file' cli/main.nu start work
                    assert (wait-until { $log | path exists }) 'the first start reaches the environment loader'
                    start-command $second nu '--no-config-file' cli/main.nu kill work
                    assert (wait-for-lock-attempt $root $second 'session work') 'the kill attempts the session lock'
                    let stopped_early = $second | path exists
                    write-text $release ''
                    assert (wait-until --attempts 1000 { ($first | path exists) and ($second | path exists) }) 'both commands finish'
                    let started = open $first
                    let stopped = open $second
                    assert equal $started.exit_code 0 $started.stderr
                    assert equal $stopped.exit_code 0 $stopped.stderr
                    assert (not $stopped_early) 'the kill waits until startup finishes'
                    assert (not ($socket | is-alive)) 'the server does not remain after the kill'
                }
            }
        }
    }
}

def "test new-refuses-to-replace-a-starting-session" []: nothing -> nothing {
    in-root {|root|
        let project = $root | path join project
        let replacement = $root | path join replacement
        let bin = make-bin $root
        let release = $root | path join release
        let log = $root | path join calls.log
        let first = $root | path join first.json
        let second = $root | path join second.json
        make-dir $project
        make-dir $replacement
        make-background-setsid-shim ($bin | path join setsid)
        make-tool-shim ($bin | path join direnv) direnv 'while [ ! -f "$RELEASE" ]; do sleep 0.05; done; shift 2; exec "$@"'
        write-text ($project | path join .envrc) ''

        with-shim-env $root $bin {
            with-env {RELEASE: $release, XDG_CONFIG_HOME: $root} {
                create-store
                save-session work $project | ignore
                finally {|| finish-commands $release $first $second } {
                    start-command $first nu '--no-config-file' cli/main.nu start work
                    assert (wait-until { $log | path exists }) 'the first start reaches the environment loader'
                    start-command $second nu '--no-config-file' cli/main.nu new work $replacement
                    assert (wait-until --attempts 1000 { $second | path exists }) 'new refuses while the first start is blocked'
                    let result = open $second
                    assert equal $result.exit_code 1 $result.stderr
                    assert ($result.stderr | str contains 'already running') $result.stderr
                    assert (not ($first | path exists)) 'the first start remains blocked'
                    let stored = open ($root | path join nsm sessions.db) | query db 'select path from sessions where name = "work"' | first
                    assert equal $stored.path $project 'the original project remains'
                    write-text $release ''
                    assert (wait-until --attempts 1000 { $first | path exists }) 'the first start finishes'
                    let started = open $first
                    assert equal $started.exit_code 0 $started.stderr
                }
            }
        }
    }
}

def "test abandoned-start-reuses-the-running-loader" []: nothing -> nothing {
    in-root {|root|
        let project = $root | path join project
        let bin = make-bin $root
        let release = $root | path join release
        let log = $root | path join calls.log
        let first = $root | path join first.json
        let parent = $'($first).pid'
        let second = $root | path join second.json
        make-dir $project
        make-background-setsid-shim ($bin | path join setsid)
        make-tool-shim ($bin | path join direnv) direnv 'while [ ! -f "$RELEASE" ]; do sleep 0.05; done; shift 2; exec "$@"'
        write-text ($project | path join .envrc) ''

        with-shim-env $root $bin {
            with-env {RELEASE: $release, XDG_CONFIG_HOME: $root} {
                create-store
                observe-locks $root
                finally {|| finish-commands $release $first $second } {
                    start-command $first nu '--no-config-file' cli/main.nu start $project
                    assert (wait-until { ($log | path exists) and ($parent | path exists) }) 'the first start reaches the loader'
                    let killed = ^kill -KILL (open --raw $parent | into int) | complete
                    assert equal $killed.exit_code 0 $killed.stderr
                    assert (wait-until { $first | path exists }) 'the first command ends'
                    assert ((open $first).exit_code != 0) 'the first command was interrupted'

                    start-command $second nu '--no-config-file' cli/main.nu start $project
                    assert (wait-for-lock-attempt $root $second 'session project') 'the second start attempts the session lock'
                    assert (not ($second | path exists)) 'the second start waits for the loader'
                    write-text $release ''
                    assert (wait-until --attempts 1000 { $second | path exists }) 'the second start finishes'
                    let result = open $second
                    assert equal $result.exit_code 0 $result.stderr
                    let socket = $result.stdout | str trim
                    let answer = nvim --headless --clean --server $socket --remote-expr '1' | complete
                    assert equal ($answer.stdout | str trim) '1' 'the recovered server answers'
                    assert equal (open --raw $log | lines | length) 1 'the existing loader runs once'
                }
            }
        }
    }
}

def "test one-slow-start-does-not-block-another-session" []: nothing -> nothing {
    in-root {|root|
        let slow = $root | path join slow
        let fast = $root | path join fast
        let bin = make-bin $root
        let release = $root | path join release
        let log = $root | path join calls.log
        let finished = $root | path join slow.json
        let fast_result = $root | path join fast.json
        make-dir $slow
        make-dir $fast
        make-background-setsid-shim ($bin | path join setsid)
        make-tool-shim ($bin | path join direnv) direnv 'while [ ! -f "$RELEASE" ]; do sleep 0.05; done; shift 2; exec "$@"'
        write-text ($slow | path join .envrc) ''

        with-shim-env $root $bin {
            with-env {RELEASE: $release, XDG_CONFIG_HOME: $root} {
                create-store
                finally {|| finish-commands $release $finished $fast_result } {
                    start-command $finished nu '--no-config-file' cli/main.nu start $slow
                    assert (wait-until { $log | path exists }) 'the slow start reaches the environment loader'
                    start-command $fast_result nu '--no-config-file' cli/main.nu start $fast
                    assert (wait-until --attempts 1000 { $fast_result | path exists }) 'the other session starts while the loader is blocked'
                    let result = open $fast_result
                    assert equal $result.exit_code 0 $result.stderr
                    assert (not ($finished | path exists)) 'the slow start remains blocked'
                    write-text $release ''
                    assert (wait-until --attempts 1000 { $finished | path exists }) 'the slow start finishes'
                    let result = open $finished
                    assert equal $result.exit_code 0 $result.stderr
                }
            }
        }
    }
}

def "test start-waits-while-the-launcher-hides-the-socket" []: nothing -> nothing {
    in-root {|root|
        let project = $root | path join project
        let bin = make-bin $root
        let release = $root | path join release
        let finished = $root | path join start.json
        let pid_file = $root | path join nsm project.pid
        let socket = $root | path join nsm project.sock
        make-dir $project
        make-tool-shim ($bin | path join direnv) direnv 'shift 2; export ARGS="$*"; exec bash -c "while [ ! -f \"$RELEASE\" ]; do sleep 0.05; done; exec \$ARGS"'
        make-background-setsid-shim ($bin | path join setsid)
        write-text ($project | path join .envrc) ''

        with-shim-env $root $bin {
            with-env {RELEASE: $release} {
                finally {|| finish-commands $release $finished } {
                    start-command $finished nu '--no-config-file' cli/main.nu start $project
                    assert (wait-until --attempts 1000 {
                        let pid = try { open --raw $pid_file | into int } catch { null }
                        if $pid == null { return false }
                        let process = ^ps -o args= -p $pid | complete
                        $process.exit_code == 0 and ($process.stdout | str contains 'exec $ARGS') and not ($process.stdout | str contains $socket)
                    }) 'the loader runs without the socket in its arguments'
                    assert (not ($finished | path exists)) 'start waits for the loader'
                    write-text $release ''
                    assert (wait-until --attempts 1000 { $finished | path exists }) 'the start finishes'
                    let result = open $finished
                    assert equal $result.exit_code 0 $result.stderr
                    assert equal ($result.stdout | str trim) $socket
                    let answer = nvim --headless --clean --server $socket --remote-expr '1' | complete
                    assert equal ($answer.stdout | str trim) '1' 'the server answers'
                }
            }
        }
    }
}
