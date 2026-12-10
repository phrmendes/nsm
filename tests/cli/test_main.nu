# nu-lint-ignore-file: contains_to_regex_op, redundant_nu_subprocess, unused_helper_functions

use std/assert
use ./fixtures.nu [run-tests]

def main []: nothing -> nothing { run-tests $env.CURRENT_FILE }

def "test failure-identifies-the-message-source" []: nothing -> nothing {
    let script = 'use cli/lib.nu [fail]; fail "the message" --code 3'
    let result = nu --no-config-file --commands $script | complete

    assert ($result.exit_code != 0) 'the command fails'
    assert ($result.stderr | str contains nsm::exit::3) 'the error retains its exit code'
    assert ($result.stderr | str contains 'Failure message') 'the error identifies the message source'
}
