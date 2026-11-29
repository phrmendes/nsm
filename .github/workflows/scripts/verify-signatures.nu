#!/usr/bin/env nu
# nu-lint-ignore-file: catch_builtin_error_try, unhandled_external_error

let range = if $env.BASE == '0000000000000000000000000000000000000000' {
    [$env.HEAD]
} else {
    git rev-list $'($env.BASE)..($env.HEAD)' | lines
}

let unsigned = $range
| each {|sha|
    gh api $'repos/($env.GITHUB_REPOSITORY)/commits/($sha)' | from json
}
| where ($it.author.type? != Bot and not $it.commit.verification.verified)
| each {|commit| $commit.sha }

if ($unsigned | is-not-empty) {
    error make {
        msg: $'These commits are not signed: ($unsigned | str join ", ")'
        labels: [
            {
                text: 'Unsigned commits'
                span: (metadata $unsigned).span
            }
        ]
    }
}
