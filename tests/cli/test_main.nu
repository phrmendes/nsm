# nu-lint-ignore-file: catch_builtin_error_try, contains_to_regex_op, redundant_nu_subprocess, unused_helper_functions

use std/assert
use ./fixtures.nu [in-root make-dir run-tests write-text]

const FIXTURES = path self fixtures.nu
const TEST_RUNNER = path self tests.nu

def main []: nothing -> nothing { run-tests $env.CURRENT_FILE }

def "test runner-refuses-a-test-file-without-tests" []: nothing -> nothing {
    in-root {|root|
        let file = $root | path join empty.nu
        write-text $file 'def helper [] { 1 }'
        let script = 'use ' + ($FIXTURES | to nuon) + ' [run-tests]; run-tests ' + ($file | to nuon)
        let result = nu --no-config-file --commands $script | complete
        assert ($result.exit_code != 0) 'an empty test file fails'
        assert ($result.stderr | str contains 'No tests') $result.stderr
    }
}

def "test runner-refuses-an-empty-test-directory" []: nothing -> nothing {
    in-root {|root|
        let runner = $root | path join tests.nu
        cp $TEST_RUNNER $runner
        let result = nu --no-config-file $runner | complete
        assert ($result.exit_code != 0) 'an empty test directory fails'
        assert ($result.stderr | str contains 'No test files') $result.stderr
    }
}

def "test runner-executes-a-test-file-in-a-directory-with-spaces" []: nothing -> nothing {
    in-root {|root|
        let directory = $root | path join 'tests with spaces'
        let file = $directory | path join test_sample.nu
        let marker = $root | path join executed
        make-dir $directory
        write-text $file ('def "test sample" [] { "ok" | save --force ' + ($marker | to nuon) + ' }')

        run-tests $file
        assert equal (open --raw $marker) ok 'the nested test runs'
    }
}

def "test failure-identifies-the-message-source" []: nothing -> nothing {
    let script = 'use cli/lib.nu [fail]; fail "the message" --code 3'
    let result = nu --no-config-file --commands $script | complete

    assert ($result.exit_code != 0) 'the command fails'
    assert ($result.stderr | str contains nsm::exit::3) 'the error retains its exit code'
    assert ($result.stderr | str contains 'Failure message') 'the error identifies the message source'
}

def "test main-version-follows-the-release-version" []: nothing -> nothing {
    let expected = $'nsm (open .cz.toml | get tool.commitizen.version)'
    let result = nu --no-config-file cli/main.nu --version | complete

    assert equal $result.exit_code 0 $result.stderr
    assert equal ($result.stdout | str trim) $expected 'the version matches .cz.toml'
}
