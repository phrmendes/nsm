#!/usr/bin/env nu
# nu-lint-ignore-file: catch_builtin_error_try, dont_mix_different_effects

let section = open --raw CHANGELOG.md
| split row --regex '(?m)^## '
| where ($it | str starts-with $'($env.TAG) ')
| get --optional 0

let notes = if $section == null {
    ''
} else {
    $section | lines | skip 1 | str join (char nl) | str trim
}

if ($notes | is-empty) {
    error make {
        msg: 'The changelog has no section for the tag.'
        labels: [
            {
                text: 'Changelog tag'
                span: (metadata $env.TAG).span
            }
        ]
    }
}

print $notes
