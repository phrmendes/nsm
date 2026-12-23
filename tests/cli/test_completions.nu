# nu-lint-ignore-file: catch_builtin_error_try, redundant_nu_subprocess, unused_helper_functions

use std/assert
use ./fixtures.nu [in-root run-tests write-text]

def main []: nothing -> nothing { run-tests $env.CURRENT_FILE }

def "test bash-completion-selects-commands-and-session-names" []: nothing -> nothing {
    in-root {|root|
        let generated = nu --no-config-file cli/main.nu completions bash | complete

        assert equal $generated.exit_code 0 $generated.stderr

        let file = $root | path join nsm.bash

        write-text $file $generated.stdout

        let script = [
            'source "$1"'
            'COMP_WORDS=(nsm a)'
            'COMP_CWORD=1'
            '_nsm'
            'printf "%s\n" "${COMPREPLY[@]}"'
            'nsm() { printf "work\nother\n"; }'
            'COMP_WORDS=(nsm kill w)'
            'COMP_CWORD=2'
            '_nsm'
            'printf "%s\n" "${COMPREPLY[@]}"'
        ] | str join (char nl)

        let result = bash -c $script -- $file | complete

        assert equal $result.exit_code 0 $result.stderr
        assert equal ($result.stdout | lines) [attach a work]
    }
}

def "test zsh-completion-lists-commands-and-aliases" []: nothing -> nothing {
    let result = nu --no-config-file cli/main.nu completions zsh | complete

    assert equal $result.exit_code 0 $result.stderr

    let words = $result.stdout | parse --regex 'commands=\((?<names>[^)]*)\)' | get --optional 0.names

    assert ($words != null) 'zsh lists command names'

    let names = $words | split row ' '

    for name in [
        attach
        a
        kill
        k
        list
        ls
    ] {
        assert ($name in $names) $'zsh offers ($name)'
    }

    assert ($result.stdout =~ '_values "shell" bash zsh nu') 'zsh offers the supported shells'
}

def "test nushell-completion-exports-commands-and-aliases" []: nothing -> nothing {
    in-root {|root|
        let generated = nu --no-config-file cli/main.nu completions nu | complete

        assert equal $generated.exit_code 0 $generated.stderr

        let file = $root | path join nsm.nu

        write-text $file $generated.stdout

        let script = 'source ' + ($file | to nuon) + '; scope commands | where name in ["nsm attach" "nsm a" "nsm kill" "nsm k"] | get name | sort | to nuon'
        let result = nu --no-config-file --commands $script | complete

        assert equal $result.exit_code 0 $result.stderr
        assert equal ($result.stdout | from nuon) ['nsm a' 'nsm attach' 'nsm k' 'nsm kill']
        assert ($generated.stdout | str contains 'target?: string@"nu-complete nsm sessions"') 'the session completer is attached'
        assert ($generated.stdout | str contains '--all(-a)') 'the short flag is included'
    }
}

def "test completions-rejects-an-unsupported-shell" []: nothing -> nothing {
    let result = nu --no-config-file cli/main.nu completions fish | complete

    assert equal $result.exit_code 1 $result.stderr
    assert ($result.stderr =~ 'Unknown shell fish') $result.stderr
}
