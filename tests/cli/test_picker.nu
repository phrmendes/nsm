# nu-lint-ignore-file: catch_builtin_error_try, redundant_ignore, redundant_nu_subprocess, unhandled_external_error, unused_helper_functions

use std/assert
use ./fixtures.nu [
    finally
    from-json
    get-bash
    in-root
    in-store
    is-stopped
    make-dir
    make-file
    probe-stalled-command
    run-tests
    spawn-server
    stop-server
    with-shim-env
    write-text
]
use ../../cli/picker.nu [get-pick-target]
use ../../cli/server.nu [find-server-pid wait-until]
use ../../cli/store.nu [create-store get-session save-session]

def main []: nothing -> nothing { run-tests $env.CURRENT_FILE }

def "test picker-preserves-the-terminal-error" []: nothing -> nothing {
    in-store {|root|
        let bin = $root | path join bin
        let marker = $root | path join zoxide-called
        make-dir $bin
        write-text ($bin | path join zoxide) ([
            $'#!(get-bash)'
            'printf called > "$TEST_ZOXIDE_MARKER"; exit 42'
        ] | str join (char nl))
        chmod +x ($bin | path join zoxide)
        save-session work $root | ignore
        let script = 'use cli/picker.nu [pick-candidate]; try { pick-candidate --sessions } catch {|err| $err.details | to json --raw | print }'
        let result = with-env {PATH: ($env.PATH | prepend $bin), TEST_ZOXIDE_MARKER: $marker} {
            '' | setsid --wait timeout --kill-after=1 5 nu --no-config-file --commands $script | complete
        }
        assert equal $result.exit_code 0 $result.stderr
        assert (not ($marker | path exists)) 'the probe does not run zoxide'
        let error = $result.stdout | from json
        assert ($error.code != null and ($error.code | str starts-with nu::shell::io)) 'the original terminal error is retained'
    }
}

def "test picker-does-not-rescan-after-a-candidate-error" []: nothing -> nothing {
    in-store {|root|
        let calls = $root | path join config-calls
        cp --recursive cli $root
        write-text ($root | path join cli config.nu) ([
            'export def get-config []: nothing -> record {'
            '    if ($env.TEST_CONFIG_CALLS | path exists) {'
            '        "second" | save --append $env.TEST_CONFIG_CALLS'
            '        {projects: [], icons: {running: "", stored: "", directory: ""}, restore: {file: null}, start: {environment: false, timeout: 1}}'
            '    } else {'
            '        "first" | save --force $env.TEST_CONFIG_CALLS'
            '        error make {msg: "injected config failure"}'
            '    }'
            '}'
        ] | str join (char nl))
        let picker = $root | path join cli picker.nu
        let script = 'use ' + ($picker | to nuon) + ' [pick-candidate]; try { pick-candidate --sessions } catch {|err| print $err.msg }'
        let result = with-env {TEST_CONFIG_CALLS: $calls} {
            '' | timeout --kill-after=1 5 nu --no-config-file --commands $script | complete
        }
        assert equal $result.exit_code 0 $result.stderr
        assert equal (open --raw $calls) first 'the candidates are collected once'
        assert equal ($result.stdout | str trim) 'injected config failure' 'the original config error is retained'
    }
}

def "test picker-does-not-rescan-after-a-terminal-error" []: nothing -> nothing {
    in-store {|root|
        let calls = $root | path join config-calls
        cp --recursive cli $root
        save-session work $root | ignore
        write-text ($root | path join cli config.nu) ([
            'export def get-config []: nothing -> record {'
            '    if ($env.TEST_CONFIG_CALLS | path exists) {'
            '        "second" | save --append $env.TEST_CONFIG_CALLS'
            '        error make {msg: "injected provider failure"}'
            '    }'
            '    "first" | save --force $env.TEST_CONFIG_CALLS'
            '    {projects: [], icons: {running: "", stored: "", directory: ""}, restore: {file: null}, start: {environment: false, timeout: 1}}'
            '}'
        ] | str join (char nl))
        let picker = $root | path join cli picker.nu
        let source = open --raw $picker
        write-text $picker ([
            'def "input list" [--fuzzy, --display: string, --no-footer, prompt: string] {'
            '    $in | length | ignore'
            '    error make {msg: "injected terminal failure"}'
            '}'
            $source
        ] | str join (char nl))
        let script = 'use ' + ($picker | to nuon) + ' [pick-candidate]; try { pick-candidate --sessions } catch {|err| print $err.msg }'
        let result = with-env {TEST_CONFIG_CALLS: $calls} {
            nu --no-config-file --commands $script | complete
        }
        assert equal $result.exit_code 0 $result.stderr
        assert equal (open --raw $calls) first 'the candidates are collected once'
        assert equal ($result.stdout | str trim) 'injected terminal failure' 'the terminal error is retained'
    }
}

def "test picker-reports-an-empty-session-list" []: nothing -> nothing {
    in-store {|_root|
        let script = 'use cli/picker.nu [pick-candidate]; try { pick-candidate --sessions } catch {|err| print $err.msg }'
        let result = '' | timeout --kill-after=1 5 nu --no-config-file --commands $script | complete
        assert equal $result.exit_code 0 $result.stderr
        assert equal ($result.stdout | str trim) 'There is nothing to pick. Start a session with `nsm new <name>`.'
    }
}

def "test picker-target-uses-the-name-or-the-directory" []: nothing -> nothing {
    let cases = [
        {
            name: 'named session'
            row: {name: work, path: /tmp/work}
            expected: work
        }
        {
            name: 'discovered directory'
            row: {name: null, path: /tmp/work}
            expected: /tmp/work
        }
        {
            name: 'empty session name'
            row: {name: '', path: /tmp/work}
            expected: /tmp/work
        }
    ]
    for case in $cases {
        assert equal ($case.row | get-pick-target) $case.expected $case.name
    }
}

def "test list-projects-discovers-repositories-under-configured-roots" []: nothing -> nothing {
    in-root {|root|
        let first_root = $root | path join projects
        let second_root = $root | path join external
        let missing_root = $root | path join missing
        let directories = [
            projects/repo1
            projects/repo2/sub
            projects/.hidden/repo3
            projects/a/b/c
            projects/a/b/c/d
            projects/plain
            projects/wt
            external/repo4
        ]

        for directory in $directories {
            make-dir ($root | path join $directory)
        }

        for directory in [
            projects/repo1
            projects/repo2/sub
            projects/.hidden/repo3
            projects/a/b/c
            projects/a/b/c/d
            external/repo4
        ] {
            make-dir ($root | path join $directory .git)
        }
        make-file ($root | path join projects/wt .git)

        let expected = [
            projects/repo1
            projects/repo2/sub
            projects/.hidden/repo3
            projects/a/b/c
            projects/wt
            external/repo4
        ]
        | each {|directory| $root | path join $directory }
        let config = {
            projects: [$first_root $second_root $first_root $missing_root]
        } | to nuon
        write-text ($root | path join .nsm.nuon) $config

        with-env {
            XDG_CONFIG_HOME: $root
            XDG_STATE_HOME: $root
            XDG_DATA_HOME: $root
            HOME: $root
            NSM_SESSION: ''
            NSM_SCOPE: ''
            PROJECTS_DIR: ($root | path join ignored)
        } {
            let result = nu --no-config-file cli/main.nu pick | complete
            assert equal $result.exit_code 0 $result.stderr
            let projects = $result.stdout | from-json | where source == directory | get path | sort
            assert equal $projects ($expected | sort) 'the picker finds repositories under configured roots only'
        }
    }
}

def "test picker-labels-use-the-longest-matching-project-root" []: nothing -> nothing {
    in-root {|root|
        let projects = $root | path join projects
        let nested = $projects | path join team
        let repository = $nested | path join repo
        let outside = $root | path join outside
        let bin = $root | path join bin
        make-dir ($repository | path join .git)
        make-dir $outside
        make-dir $bin
        write-text ($root | path join .nsm.nuon) ({projects: [$projects $nested]} | to nuon)

        with-shim-env $root $bin {
            create-store
            save-session outside $outside | ignore
            let result = nu --no-config-file cli/main.nu pick | complete
            assert equal $result.exit_code 0 $result.stderr
            let rows = $result.stdout | from-json
            let project = $rows | where path == $repository | get --optional 0
            let session = $rows | where name == outside | get --optional 0
            assert ($project != null) 'the discovered project is listed'
            assert ($session != null) 'the saved session is listed'
            assert equal $project.label '📁 repo' 'the nested root takes precedence'
            assert equal $session.label '⚫ ~/outside' 'an unmatched path uses its display path'
        }
    }
}

def "test pick-prints-json-rows" []: nothing -> nothing {
    in-root {|root|
        let bin = $root | path join bin
        let running_path = $root | path join running
        let stored_path = $root | path join stored
        make-dir $bin
        make-dir $running_path
        make-dir $stored_path

        with-shim-env $root $bin {
            create-store
            save-session running $running_path
            save-session stored $stored_path
            let socket = ('running' | get-session).socket
            spawn-server $socket
            make-file ('stored' | get-session).socket

            let result = nu --no-config-file cli/main.nu pick --sessions | complete
            assert equal $result.exit_code 0 $result.stderr
            let rows = $result.stdout | from-json

            assert equal ($rows | where name == running | first) {
                label: '🟢 ~/running'
                name: running
                path: $running_path
                source: running
            } 'a listening socket is running'
            assert equal ($rows | where name == stored | first) {
                label: '⚫ ~/stored'
                name: stored
                path: $stored_path
                source: stored
            } 'a socket file without a server is stored'
        }
    }
}

def "test pick-filters-sessions-by-scope" []: nothing -> nothing {
    in-root {|root|
        let inside = $root | path join proj
        let deep = $inside | path join app
        let sibling = $root | path join project
        make-dir $deep
        make-dir $sibling

        with-shim-env $root ($root | path join bin) {
            create-store
            save-session inside $inside
            save-session deep $deep
            save-session sibling $sibling

            with-env {NSM_SESSION: '', NSM_SCOPE: $sibling} {
                let from_env = nu --no-config-file cli/main.nu pick --sessions | complete
                assert equal $from_env.exit_code 0 $from_env.stderr
                assert equal ($from_env.stdout | from-json | get name) [sibling] 'NSM_SCOPE filters the sessions'

                let from_argument = nu --no-config-file cli/main.nu pick --sessions --scope $inside | complete
                assert equal $from_argument.exit_code 0 $from_argument.stderr
                assert equal ($from_argument.stdout | from-json | get name | sort) [deep inside] 'the scope argument wins and excludes the sibling'
            }
        }
    }
}

def "test root-scope-includes-sessions-and-labels-them-relative-to-root" []: nothing -> nothing {
    in-root {|root|
        let project = $root | path join project
        make-dir $project
        write-text ($root | path join .nsm.nuon) ({projects: ['/']} | to nuon)

        with-shim-env $root ($root | path join bin) {
            create-store
            save-session work $project | ignore
            save-session fsroot / | ignore
            let result = with-env {XDG_CONFIG_HOME: $root, NSM_SESSION: '', NSM_SCOPE: ''} {
                nu --no-config-file cli/main.nu pick --sessions --scope / | complete
            }
            assert equal $result.exit_code 0 $result.stderr
            let rows = $result.stdout | from-json
            assert equal ($rows | get name | sort) [fsroot work] 'root scope includes itself and descendants'
            assert equal ($rows | where name == work | first | get label) $'⚫ ($project | str substring 1..)' 'root labels omit the leading slash'
            assert equal ($rows | where name == fsroot | first | get label) '⚫ /' 'the root itself keeps its path'
        }
    }
}

def "test zoxide-rows-skip-sessions-and-project-roots" []: nothing -> nothing {
    in-root {|root|
        let bin = $root | path join bin
        let projects = $root | path join projects
        let inside = $projects | path join repo
        let outside = 1..8 | each {|index| $root | path join $'dir-($index)' }
        let recent = [$inside] | append $outside
        make-dir $bin
        make-dir ($inside | path join .git)
        for directory in $outside { make-dir $directory }
        write-text ($root | path join .nsm.nuon) ({projects: [$projects]} | to nuon)
        let bash = get-bash
        write-text ($bin | path join zoxide) ([
            $"#!($bash)"
            'printf "%s\n" "$ZOXIDE_DIRS"'
        ] | str join (char nl))
        chmod +x ($bin | path join zoxide)

        with-shim-env $root $bin {
            create-store
            save-session known ($outside | get --optional 0)

            let result = with-env {
                XDG_CONFIG_HOME: $root
                NSM_SESSION: ''
                ZOXIDE_DIRS: ($recent | str join (char nl))
            } { nu --no-config-file cli/main.nu pick | complete }
            assert equal $result.exit_code 0 $result.stderr
            let rows = $result.stdout | from-json

            let zoxide = $rows | where source == zoxide
            let expected = $outside | skip 1 | take 5
            assert equal ($zoxide | get path) $expected 'project roots and sessions are dropped before the limit'
            assert ($zoxide | all {|row| $row.label | str ends-with ' [Z]' }) 'the tag follows the path'
            assert ($rows | where source != zoxide | all {|row| not ($row.label | str contains '[Z]') }) 'other rows have no tag'
        }
    }
}

def "test stalled-servers-are-listed-at-once" []: nothing -> nothing {
    in-store {|root|
        let project = $root | path join project
        make-dir $project
        save-session slow $project
        let socket = ('slow' | get-session).socket
        spawn-server $socket
        let pid = $socket | find-server-pid

        finally {|| stop-server $socket } {
            ^kill -s STOP $pid
            assert (wait-until { is-stopped $pid }) 'the server is stalled'

            let probe = with-env {NSM_SESSION: ''} {
                probe-stalled-command $root nu '--no-config-file' cli/main.nu pick '--sessions'
            }
            assert (is-stopped $pid) 'the server remains stalled'
            assert (not $probe.queried) 'the picker does not query the stalled server'
            let result = $probe.result
            assert equal $result.exit_code 0 $result.stderr
            let rows = $result.stdout | from-json
            assert equal ($rows | where name == slow | get source) [running] 'the picker lists a stalled server without waiting for a reply'
        }
    }
}
