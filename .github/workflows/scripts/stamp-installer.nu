#!/usr/bin/env nu
# nu-lint-ignore-file: catch_builtin_error_try

let line = $'VERSION=($env.VERSION)'

open --raw scripts/install.sh
| str replace --regex '(?m)^VERSION=latest$' $line
| save --force install.sh

let stamped = open --raw install.sh | lines | where $it == $line | is-not-empty

if not $stamped {
    error make {
        msg: 'The installer does not carry the version.'
        labels: [
            {
                text: 'Installer version'
                span: (metadata $env.VERSION).span
            }
        ]
    }
}
