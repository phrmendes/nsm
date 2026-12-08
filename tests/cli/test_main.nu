# nu-lint-ignore-file: catch_builtin_error_try, contains_to_regex_op, redundant_nu_subprocess, unused_helper_functions

use std/assert
use ./fixtures.nu [get-bash in-root make-dir run-tests write-text]

const FIXTURES = path self fixtures.nu
const TEST_RUNNER = path self tests.nu
const PROJECT_RUNNER = path self ../../scripts/test.nu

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

def "test runner-reports-a-failing-test-file" []: nothing -> nothing {
    in-root {|root|
        let runner = $root | path join tests.nu
        cp $TEST_RUNNER $runner
        write-text ($root | path join test_failure.nu) 'error make {msg: "test failed"}'
        let result = nu --no-config-file $runner | complete
        assert ($result.exit_code != 0) 'the test runner fails when a test file fails'
        assert ($result.stderr | str contains 'test failed') $result.stderr
    }
}

def "test project-runner-stops-when-a-suite-fails" []: nothing -> nothing {
    for failed in [cli lua go] {
        in-root {|root|
            let scripts = $root | path join scripts
            let cli = $root | path join tests cli
            let bin = $root | path join bin
            let marker = $root | path join commands
            make-dir $scripts
            make-dir $cli
            make-dir $bin
            make-dir ($root | path join launcher)
            cp $PROJECT_RUNNER ($scripts | path join test.nu)
            write-text ($cli | path join tests.nu) (if $failed == cli { 'error make {msg: "cli failed"}' } else { 'print "cli passed"' })
            write-text ($bin | path join nvim) ([$'#!(get-bash)' 'echo nvim >> "$RUNNER_MARKER"' (if $failed == lua { 'exit 1' } else { 'exit 0' })] | str join (char nl))
            write-text ($bin | path join go) ([$'#!(get-bash)' 'echo "go $1" >> "$RUNNER_MARKER"' (if $failed == go { '[ "$1" != test ]' } else { 'exit 0' })] | str join (char nl))
            chmod +x ($bin | path join nvim) ($bin | path join go)
            let result = with-env {PATH: ($env.PATH | prepend $bin), RUNNER_MARKER: $marker} {
                nu --no-config-file ($scripts | path join test.nu) | complete
            }
            assert ($result.exit_code != 0) $'($failed) failure stops the runner'
            let commands = if ($marker | path exists) { open --raw $marker | lines } else { [] }
            if $failed == cli { assert equal $commands [] 'Lua and Go tests do not run after a CLI failure' }
            if $failed == lua { assert equal $commands [nvim] 'Go tests do not run after a Lua failure' }
            if $failed == go { assert equal $commands [nvim 'go test'] 'Go vet does not run after a Go test failure' }
        }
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
