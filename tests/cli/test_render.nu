# nu-lint-ignore-file: catch_builtin_error_try, unused_helper_functions

use std/assert
use ./fixtures.nu [run-tests]
use ../../cli/render.nu [format-sessions]

def main []: nothing -> nothing { run-tests $env.CURRENT_FILE }

def "test renderer-formats-session-json" []: nothing -> nothing {
    let sessions = [
        {
            name: work
            path: /home/person/work
            socket: /tmp/work.sock
            attached_at: 1_700_000_000_000_000_000
            active: true
        }
        {
            name: spare
            path: /home/person/spare
            socket: /tmp/spare.sock
            attached_at: null
            active: false
        }
    ]

    let result = $sessions | format-sessions --json | from json

    assert equal $result [
        {
            name: work
            path: /home/person/work
            socket: /tmp/work.sock
            status: active
            attached_at: '2023-11-14T22:13:20+00:00'
        }
        {
            name: spare
            path: /home/person/spare
            socket: /tmp/spare.sock
            status: inactive
            attached_at: null
        }
    ]
}

def "test renderer-accepts-table-rows-without-a-socket" []: nothing -> nothing {
    let sessions = [
        {
            name: work
            path: /home/person/work
            attached_at: null
            active: false
        }
    ]

    let result = with-env {HOME: /home/person, COLUMNS: '120', NO_COLOR: '1'} {
        $sessions | format-sessions | ansi strip
    }

    assert ($result =~ '~/work') 'the table uses a display path'
    assert ($result =~ '○ inactive') 'the table shows the inactive status'
    assert ($result =~ never) 'the table shows an absent attachment'
}
