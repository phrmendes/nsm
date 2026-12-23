# nu-lint-ignore-file: contains_to_regex_op, unused_helper_functions

use std/assert
use ./fixtures.nu [
    in-root
    make-dir
    run-tests
    with-shim-env
    write-shim
    write-text
]
use ../../cli/config.nu [get-config]

def main []: nothing -> nothing { run-tests $env.CURRENT_FILE }

def "test config-identifies-invalid-values-before-starting-a-server" []: nothing -> nothing {
    let cases = [
        {
            name: 'the root is not a record'
            value: []
            key: configuration
        }
        {name: 'the root is an integer', value: 42, key: configuration}
        {
            name: 'projects is not a list'
            value: {projects: /tmp}
            key: projects
        }
        {
            name: 'a root is not a string'
            value: {
                projects: [/tmp 42]
            }
            key: projects
        }
        {
            name: 'start is not a record'
            value: {start: true}
            key: start
        }
        {
            name: 'environment is not boolean'
            value: {
                start: {environment: yes}
            }
            key: start.environment
        }
        {
            name: 'timeout is zero'
            value: {
                start: {timeout: 0}
            }
            key: start.timeout
        }
        {
            name: 'timeout is negative'
            value: {
                start: {timeout: -1}
            }
            key: start.timeout
        }
        {
            name: 'timeout is fractional'
            value: {
                start: {timeout: 1.5}
            }
            key: start.timeout
        }
        {
            name: 'icons is not a record'
            value: {
                icons: []
            }
            key: icons
        }
        {
            name: 'an icon is not a string'
            value: {
                icons: {running: 1}
            }
            key: icons.running
        }
        {
            name: 'restore is not a record'
            value: {restore: false}
            key: restore
        }
        {
            name: 'restore file is not a string'
            value: {
                restore: {file: 1}
            }
            key: restore.file
        }
    ]

    in-root {|root|
        let config = $root | path join .nsm.nuon
        let bin = $root | path join bin
        let marker = $root | path join launched

        make-dir $bin

        write-shim ($bin | path join setsid) ['touch "$TEST_LAUNCHED"' 'exit 1']

        with-shim-env $root $bin {
            with-env {TEST_LAUNCHED: $marker} {
                for case in $cases {
                    write-text $config ($case.value | to nuon)

                    let result = nu --no-config-file cli/main.nu start $root | complete

                    assert equal $result.exit_code 1 $case.name
                    assert ($result.stderr | str contains '.nsm.nuon') $result.stderr
                    assert ($result.stderr | str contains $case.key) $result.stderr
                    assert (not ($marker | path exists)) $'($case.name): no launcher runs'
                }
            }
        }
    }
}

def "test partial-config-keeps-defaults-and-accepts-null-restore" []: nothing -> nothing {
    in-root {|root|
        let file = $root | path join .nsm.nuon

        write-text $file ({
            projects: [~/code]
            icons: {running: '*'}
            start: {environment: false}
            restore: {file: null}
        } | to nuon)

        with-env {XDG_CONFIG_HOME: $root} {
            let config = get-config

            assert equal $config.projects [~/code]
            assert equal $config.icons.running '*'
            assert equal $config.start {environment: false, timeout: 300}
            assert equal $config.restore.file null
            assert equal $config.icons.directory 📁
        }
    }
}
