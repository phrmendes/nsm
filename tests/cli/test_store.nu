# nu-lint-ignore-file: block_brace_spacing, catch_builtin_error_try, redundant_ignore, unused_helper_functions

use std/assert
use ./fixtures.nu [
    finally
    in-root
    in-store
    make-dir
    query-store
    run-tests
    spawn-server
    stop-server
    stop-test-processes
]
use ../../cli/store.nu [get-session save-session]

def main []: nothing -> nothing { run-tests $env.CURRENT_FILE }

# Start two real CLI commands after both workers reach the same barrier.
def run-names-concurrently []: nothing -> list<record> {
    let worker = {||
        'ready' | job send 0
        job recv --timeout 10sec | ignore
        nu --no-config-file cli/main.nu names | complete | job send 0
    }
    let first = job spawn $worker
    let second = job spawn $worker
    assert equal (job recv --timeout 10sec) ready
    assert equal (job recv --timeout 10sec) ready
    'start' | job send $first
    'start' | job send $second
    [
        (job recv --timeout 10sec)
        (job recv --timeout 10sec)
    ]
}

def "test touch-records-only-newer-attachments-for-existing-sockets" []: nothing -> nothing {
    in-store {|root|
        save-session old $root | ignore
        save-session current $root | ignore
        let old = ('old' | get-session).socket
        let current = ('current' | get-session).socket
        let db = $root | path join nsm sessions.db

        for event in [
            {socket: $old, time: 10}
            {socket: $current, time: 30}
            {socket: $old, time: 20}
            {socket: $current, time: 15}
            {socket: ($root | path join unknown.sock), time: 40}
            {socket: "' OR 1=1 --", time: 50}
        ] {
            let result = nu --no-config-file cli/main.nu touch $event.socket $event.time | complete
            assert equal $result.exit_code 0 $result.stderr
            assert equal $result.stdout '' 'recording is silent'
        }
        let times = query-store $db 'select name, attached_at from sessions order by name'
        assert equal $times [[name attached_at]; [current 30] [old 20]] 'delayed events preserve event order'
        let previous = query-store $db 'select name from sessions order by attached_at desc limit 1 offset 1'
        assert equal ($previous | get name) [old] 'last retains the previous session'

        query-store $db 'delete from sessions where name = :name' --params {name: old} | ignore
        let late = nu --no-config-file cli/main.nu touch $old 50 | complete
        assert equal $late.exit_code 0 $late.stderr
        assert equal ((query-store $db 'select name from sessions').name) [current] 'a late event cannot recreate a deleted session'
    }
}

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
                    let answer = nvim --headless --clean --server $session.socket --remote-expr 'getpid()' | complete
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
                    let answer = nvim --headless --clean --server $session.socket --remote-expr 'len(nvim_list_uis())' | complete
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

def "test create-store-preserves-an-existing-seed-table" []: nothing -> nothing {
    in-store {|root|
        let db = $root | path join nsm sessions.db
        query-store $db 'create table seed (value text)' | ignore
        query-store $db 'insert into seed (value) values ("keep")' | ignore
        let result = nu --no-config-file cli/main.nu names | complete
        assert equal $result.exit_code 0 $result.stderr
        let row = query-store $db 'select value from seed' | first
        assert equal $row.value keep
    }
}

def "test concurrent-commands-create-a-new-store" []: nothing -> nothing {
    in-root {|root|
        with-env {XDG_STATE_HOME: $root, XDG_CONFIG_HOME: $root, HOME: $root} {
            let results = run-names-concurrently
            for result in $results {
                assert equal $result.exit_code 0 $result.stderr
                assert equal ($result.stdout | str trim) '' 'a new store has no sessions'
            }
            assert (($root | path join nsm sessions.db | path exists)) 'the store exists'
        }
    }
}

def "test concurrent-commands-migrate-legacy-times-once" []: nothing -> nothing {
    in-store {|root|
        let db = $root | path join nsm sessions.db
        save-session work $root

        query-store $db 'delete from nsm_migrations where version = 1' | ignore
        query-store $db 'update sessions set attached_at = 1700000000' | ignore
        query-store $db 'pragma user_version = 0' | ignore
        let results = run-names-concurrently
        for result in $results {
            assert equal $result.exit_code 0 $result.stderr
            assert equal ($result.stdout | str trim) work 'both commands list the session'
        }
        let stored = query-store $db 'select attached_at from sessions' | first
        assert equal $stored.attached_at 1_700_000_000_000_000_000 'the legacy time is converted once'
    }
}

def "test create-store-resumes-an-interrupted-migration" []: nothing -> nothing {
    in-store {|root|
        let db = $root | path join nsm sessions.db
        let attached = 1_700_000_000_000_000_000
        save-session work $root
        query-store $db 'update sessions set attached_at = :time where name = :name' --params {time: $attached, name: work} | ignore
        query-store $db 'create table if not exists nsm_migrations (version integer primary key)' | ignore
        query-store $db 'insert into nsm_migrations (version) values (1)' | ignore
        query-store $db 'pragma user_version = 0' | ignore

        let result = nu --no-config-file cli/main.nu list --json | complete
        assert equal $result.exit_code 0 $result.stderr
        let listed = $result.stdout | from json | first
        assert equal $listed.attached_at ($attached | into datetime | format date %+) 'the CLI reports the original attachment time'
        let session = query-store $db 'select attached_at from sessions' | first
        let version = query-store $db 'select user_version from pragma_user_version' | first
        assert equal $session.attached_at $attached 'the completed timestamp conversion is not repeated'
        assert equal $version.user_version 1 'the schema version is recorded'
    }
}

def "test create-store-migrates-only-legacy-attachment-times" []: nothing -> nothing {
    let cases = [
        [name, version, attached, expected];
        ['a legacy timestamp moves to nanoseconds', 0, 1700000000, 1_700_000_000_000_000_000]
        ['a legacy null stays null', 0, null, null]
        ['a current version stays unchanged', 1, 1700000000, 1700000000]
    ]

    for case in $cases {
        in-store {|root|
            let db = $root | path join nsm sessions.db
            save-session work $root
            if $case.version == 0 {
                query-store $db 'delete from nsm_migrations where version = 1' | ignore
            }
            query-store $db $'pragma user_version = ($case.version)' | ignore
            query-store $db 'update sessions set attached_at = :time where name = :name' --params {
                time: $case.attached
                name: work
            } | ignore

            for _ in 1..2 {
                let result = nu --no-config-file cli/main.nu list --json | complete
                assert equal $result.exit_code 0 $result.stderr
                let listed = $result.stdout | from json | first
                let expected = if $case.expected == null { null } else { $case.expected | into datetime | format date %+ }
                assert equal $listed.attached_at $expected $case.name
            }

            let session = query-store $db 'select attached_at from sessions' | first
            let version = query-store $db 'select user_version from pragma_user_version' | first
            assert equal $session.attached_at $case.expected $case.name
            assert equal $version.user_version 1 'the schema version is recorded'
        }
    }
}
