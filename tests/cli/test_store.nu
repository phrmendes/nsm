# nu-lint-ignore-file: block_brace_spacing, catch_builtin_error_try, redundant_ignore, unused_helper_functions

use std/assert
use ./fixtures.nu [
    in-root
    in-store
    query-store
    run-tests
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

def "test new-store-contains-only-current-schema" []: nothing -> nothing {
    in-store {|root|
        let db = $root | path join nsm sessions.db
        let version = query-store $db 'select user_version from pragma_user_version' | first

        assert equal $version.user_version 1 'new stores declare the supported format'

        let objects = query-store $db "select name from sqlite_master where type in ('table', 'trigger') order by name"

        assert equal $objects.name [session_locks sessions] 'new stores contain no conversion machinery'
    }
}

def "test unsupported-store-formats-fail-without-modifying-data" []: nothing -> nothing {
    for version in [0 2] {
        in-store {|root|
            let db = $root | path join nsm sessions.db

            save-session work $root | ignore

            query-store $db 'update sessions set attached_at = 1700000000' | ignore
            query-store $db $'pragma user_version = ($version)' | ignore

            let before = open --raw $db | hash sha256

            let result = nu --no-config-file cli/main.nu names | complete

            assert equal $result.exit_code 1 $'format ($version) must be rejected'
            assert ($result.stderr =~ 'Unsupported session database format') $result.stderr
            assert equal (open --raw $db | hash sha256) $before 'rejection leaves the database unchanged'
        }
    }
}

def "test current-store-preserves-attachment-times" []: nothing -> nothing {
    let cases = [
        [label, attached];
        ['unattached session', null]
        ['small nanosecond timestamp', 10]
        ['nanosecond timestamp resembling seconds', 1700000000]
        ['current timestamp', 1_700_000_000_000_000_000]
    ]

    for case in $cases {
        in-store {|root|
            let db = $root | path join nsm sessions.db

            save-session work $root | ignore

            query-store $db 'update sessions set attached_at = :time where name = :name' --params {
                time: $case.attached
                name: work
            } | ignore

            let before = open --raw $db | hash sha256

            let listed = nu --no-config-file cli/main.nu list --json | complete

            assert equal $listed.exit_code 0 $listed.stderr

            let expected = if $case.attached == null { null } else { $case.attached | into datetime | format date %+ }

            assert equal ($listed.stdout | from json | first | get attached_at) $expected $case.label
            assert equal (open --raw $db | hash sha256) $before $case.label
        }
    }
}
