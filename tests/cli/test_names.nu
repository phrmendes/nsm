# nu-lint-ignore-file: unused_helper_functions

use std/assert
use ./fixtures.nu [
    in-root
    in-store
    make-dir
    run-tests
    with-shim-env
]

def main []: nothing -> nothing { run-tests $env.CURRENT_FILE }

def "test new-rejects-invalid-session-names" []: nothing -> nothing {
    in-store {|root|
        let project = $root | path join project

        make-dir $project

        let cases = [
            [name, value];
            [empty, '']
            [space, 'a b']
            [slash, a/b]
            [colon, a:b]
            [backslash, a\b]
            ['unicode letter', café]
        ]

        for case in $cases {
            let result = nu --no-config-file cli/main.nu new $case.value $project | complete

            assert equal $result.exit_code 1 $case.name
            assert ($result.stderr | str contains 'A session name may only hold letters, digits, dots, dashes and underscores.') $case.name
        }

        let names = nu --no-config-file cli/main.nu names | complete

        assert equal $names.exit_code 0 $names.stderr
        assert equal ($names.stdout | str trim) '' 'invalid names do not create sessions'
    }
}

def "test start-names-real-projects-and-resolves-collisions" []: nothing -> nothing {
    in-root {|root|
        let repository = $root | path join 'my repo'
        let nested = $repository | path join src nested
        let outside = $root | path join 'my project!'
        let bin = $root | path join bin

        make-dir $nested
        make-dir $outside
        make-dir $bin

        let initialized = with-env {
            HOME: $root
            XDG_CONFIG_HOME: $root
            GIT_CONFIG_GLOBAL: /dev/null
            GIT_CONFIG_NOSYSTEM: '1'
        } {
            git init --quiet $repository | complete
        }

        assert equal $initialized.exit_code 0 $initialized.stderr

        with-shim-env $root $bin {
            for path in [$repository $nested $outside] {
                let result = nu --no-config-file cli/main.nu start $path | complete

                assert equal $result.exit_code 0 $result.stderr
            }

            let result = nu --no-config-file cli/main.nu names | complete

            assert equal $result.exit_code 0 $result.stderr
            assert equal ($result.stdout | lines | sort) [my-project- my-repo my-repo-2]
        }
    }
}
