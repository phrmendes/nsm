# nu-lint-ignore-file: catch_builtin_error_try, contains_to_regex_op, redundant_nu_subprocess, unused_helper_functions

use std/assert
use ./fixtures.nu [
    finally
    in-store
    make-dir
    query-server
    query-store
    run-tests
    spawn-server
    stop-server
    stop-test-processes
]
use ../../cli/store.nu [get-session save-session]

def main []: nothing -> nothing { run-tests $env.CURRENT_FILE }

def "test start-accepts-session-names-and-directories" []: nothing -> nothing {
    in-store {|root|
        let known_path = $root | path join known
        let new_path = $root | path join fresh
        let first_collision = $root | path join one notes
        let second_collision = $root | path join two notes

        make-dir $known_path
        make-dir $new_path
        make-dir $first_collision
        make-dir $second_collision

        save-session journal $known_path
        save-session notes $first_collision

        let cases = [
            [name target expected];
            ['saved name' journal {name: journal, path: $known_path}]
            ['saved directory' $known_path {name: journal, path: $known_path}]
            ['new directory' $new_path {name: fresh, path: $new_path}]
            ['colliding basename' $second_collision {name: notes-2, path: $second_collision}]
        ]

        finally {|| stop-test-processes $root } {
            mut original_pid = 0

            for case in $cases {
                let started = nu --no-config-file cli/main.nu start $case.target | complete

                assert equal $started.exit_code 0 $started.stderr

                let listed = nu --no-config-file cli/main.nu list --json | complete

                assert equal $listed.exit_code 0 $listed.stderr

                let session = $listed.stdout | from json | where name == $case.expected.name | first

                assert equal ($session | select name path) $case.expected $case.name
                assert equal ($started.stdout | str trim) $session.socket $case.name

                if $case.name in ['saved name' 'saved directory'] {
                    let answer = $session.socket | query-server 'getpid()'

                    assert equal $answer.exit_code 0 $answer.stderr

                    let pid = $answer.stdout | str trim | into int

                    if $case.name == 'saved name' {
                        $original_pid = $pid

                        assert ($original_pid > 0) 'the server process exists'
                    } else {
                        assert equal $pid $original_pid 'the existing server is reused'
                    }
                }
            }
        }
    }
}

def "test last-skips-unattached-sessions" []: nothing -> nothing {
    let cases = [
        [name, attached, expected];
        ['no sessions', [], null]
        ['one attachment', [
            {name: only, time: 10}
        ], null]
        ['two attachments', [
            {name: old, time: 10}
            {name: current, time: 20}
        ], old]
        ['several attachments', [
            {name: old, time: 10}
            {name: middle, time: 20}
            {name: current, time: 30}
        ], middle]
        ['unattached session is ignored', [
            {name: old, time: 10}
            {name: stored, time: null}
            {name: current, time: 20}
        ], old]
    ]

    for case in $cases {
        in-store {|root|
            let db = $root | path join nsm sessions.db

            for session in $case.attached {
                let stored = save-session $session.name $root

                if $session.time != null {
                    let touched = nu --no-config-file cli/main.nu touch $stored.socket $session.time | complete

                    assert equal $touched.exit_code 0 $touched.stderr
                }
            }

            finally {|| stop-test-processes $root } {
                let result = nu --no-config-file cli/main.nu last --print | complete

                if $case.expected == null {
                    assert equal $result.exit_code 1 $case.name
                    assert ($result.stderr | str contains 'There is no previous session.') $case.name
                } else {
                    assert equal $result.exit_code 0 $result.stderr

                    let listed = nu --no-config-file cli/main.nu list --json | complete

                    assert equal $listed.exit_code 0 $listed.stderr

                    let session = $listed.stdout | from json | where name == $case.expected | first

                    assert equal ($result.stdout | str trim) $session.socket $case.name

                    let answer = $session.socket | query-server 'len(nvim_list_uis())'

                    assert equal ($answer.stdout | str trim) '0' 'last --print does not attach a UI'

                    let attached = query-store $db 'select attached_at from sessions where name = :name' --params {name: $case.expected} | first

                    assert ($attached.attached_at > 30) 'the previous session counts as attached'
                }
            }
        }
    }
}

def "test list-formats-empty-and-populated-stores" []: nothing -> nothing {
    in-store {|root|
        with-env {COLUMNS: '120', NO_COLOR: '1'} {
            let empty = nu --no-config-file cli/main.nu list | complete

            assert equal $empty.exit_code 0 $empty.stderr
            assert equal ($empty.stdout | str trim) 'No sessions yet. Use nsm attach <directory> to start one.'

            let empty_json = nu --no-config-file cli/main.nu list --json | complete

            assert equal $empty_json.exit_code 0 $empty_json.stderr
            assert equal ($empty_json.stdout | str trim) '[]'

            let active_path = $root | path join active-project
            let inactive_path = $root | path join inactive-project

            make-dir $active_path
            make-dir $inactive_path

            save-session active $active_path | ignore
            save-session inactive $inactive_path | ignore

            let active_socket = ('active' | get-session).socket
            let inactive_socket = ('inactive' | get-session).socket

            query-store ($root | path join nsm sessions.db) 'update sessions set attached_at = :time where name = :name' --params {
                time: 1_700_000_000_000_000_000
                name: active
            } | ignore

            finally {|| stop-server $active_socket } {
                spawn-server $active_socket

                let human = nu --no-config-file cli/main.nu list | complete

                assert equal $human.exit_code 0 $human.stderr

                let table = $human.stdout | ansi strip

                assert ($table =~ '● active') 'the table reports the running session'
                assert ($table =~ '○ inactive') 'the table reports the stored session'
                assert ($table =~ '~/active-project') 'the table uses a display path'
                assert ($table =~ never) 'the table reports an absent attachment'

                let json = nu --no-config-file cli/main.nu list --json | complete

                assert equal $json.exit_code 0 $json.stderr
                assert equal ($json.stdout | from json) [
                    {
                        name: active
                        path: $active_path
                        socket: $active_socket
                        status: active
                        attached_at: '2023-11-14T22:13:20+00:00'
                    }
                    {
                        name: inactive
                        path: $inactive_path
                        socket: $inactive_socket
                        status: inactive
                        attached_at: null
                    }
                ]
            }
        }
    }
}
