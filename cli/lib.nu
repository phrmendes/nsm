# nu-lint-ignore-file: error_make_for_non_fatal, exit_only_in_main

# Exit code of a command that refused a change because of unsaved buffers.
export const EXIT_UNSAVED = 3

# Return the exit code that a caught error carries, or 1.
def get-exit-code []: record -> int {
    let err = $in
    let code = $err.details?.code?

    if $code == null or not ($code =~ '^nsm::exit::[0-9]+$') {
        return 1
    }

    $code | str replace nsm::exit:: '' | into int
}

# Stop with an error message and the exit code that the CLI reports.
export def fail [message: string, --code(-c): int = 1]: oneof<nothing, record> -> error {
    $in | ignore

    error make {
        msg: $message
        code: $"nsm::exit::($code)"
        labels: [
            {
                text: 'Failure message'
                span: (metadata $message).span
            }
        ]
    }
}

# Print a warning with a yellow `[W]` tag to stderr.
export def warn [message: string]: nothing -> nothing {
    print --stderr $"(ansi yellow)[W](ansi reset) ($message)"
}

# Run a closure and print its failure with a red `[E]` tag, without a stack trace.
export def report-error [body: closure]: nothing -> nothing {
    try {
        do $body
    } catch {|err|
        print --stderr $"(ansi red)[E](ansi reset) ($err.msg)"
        exit ($err | get-exit-code)
    }
}

# Remove a file or a directory when it exists.
export def remove-path []: string -> nothing {
    let path = $in
    try {
        rm --force --recursive $path
    } catch {|err|
        fail $"Cannot remove ($path): ($err.msg)"
    }
}

# Return a path with the home directory written as a tilde.
@example 'a tilde replaces the home' { with-env {HOME: /h} { '/h/code' | get-display-path } } --result '~/code'
export def get-display-path []: string -> string {
    let path = $in
    let home = $env.HOME | str trim --right --char /

    if $path == $home {
        return '~'
    }

    if ($path | str starts-with $"($home)/") {
        return $"~($path | str substring ($home | str length)..)"
    }

    $path
}
