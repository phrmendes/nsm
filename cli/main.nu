use completions.nu [get-completions]
use lib.nu [EXIT_UNSAVED fail report-error warn]
use picker.nu [list-candidates pick-candidate]
use render.nu [format-sessions]
use server.nu [
    connect-session
    create-and-connect
    get-dirty-sessions
    get-status-check
    has-unsaved-changes
    is-alive
    start-session
    stop-session
]
use names.nu [check-name]
use store.nu [
    create-store
    get-previous-session-name
    get-session
    list-session-names
    list-sessions
    touch-session
    touch-socket
]
use version.nu [VERSION]

$env.config = ($env.config | upsert error_style short)

# Run a closure against the session store, and report its failure.
def run-command [body: closure]: nothing -> nothing {
    report-error {
        create-store
        do $body
    }
}

# Stop every session, and refuse sessions with unsaved changes unless `force` is set.
def kill-all [force: bool]: nothing -> nothing {
    let sessions = list-sessions

    if ($sessions | is-empty) {
        warn 'No sessions.'
        return
    }

    if not $force {
        let dirty = $sessions | get-dirty-sessions

        if ($dirty | is-not-empty) {
            fail $'These sessions have unsaved changes: ($dirty | str join ", "). Save them, or run `nsm kill --all --force`.' --code $EXIT_UNSAVED
        }
    }

    for session in $sessions {
        $session.name | stop-session --force=$force
    }
}

# Stop one session, and refuse it with unsaved changes unless `force` is set.
def kill-one [force: bool]: string -> nothing {
    let target = $in
    let session = $target | get-session

    if not $force and ($session.socket | is-alive) and ($target | has-unsaved-changes) {
        fail $'The session ($target) has unsaved changes. Save them, or run `nsm kill --force ($target)`.' --code $EXIT_UNSAVED
    }

    $target | stop-session --force=$force
}

# Return the `main` commands of this file with their short forms and parameters.
def get-commands []: nothing -> table<name: string, short: oneof<string, nothing>, parameters: list<record<name: string, kind: string, shape: oneof<string, nothing>, short: oneof<string, nothing>, optional: bool>>> {
    let aliases = scope aliases | where name starts-with 'main '

    scope commands
    | where name starts-with 'main '
    | each {|command|
        let short = $aliases | where expansion == $command.name | get --optional 0.name

        {
            name: ($command.name | str replace 'main ' '')
            short: ($short | if $in == null { null } else { str replace 'main ' '' })
            parameters: (
                $command.signatures
                | values
                | first
                | where parameter_type in [positional named switch]
                | each {|parameter|
                    {
                        name: $parameter.parameter_name
                        kind: $parameter.parameter_type
                        shape: $parameter.syntax_shape
                        short: $parameter.short_flag
                        optional: $parameter.is_optional
                    }
                }
            )
        }
    }
}

# Pick another session and open it.
#
# The picker does not list the current session.
def "main switch" [
    --scope: string = '' # Only pick sessions under this directory
]: nothing -> nothing {
    run-command {
        if $env.NSM_SESSION? == null {
            pick-candidate --scope $scope
        } else {
            pick-candidate --exclude $env.NSM_SESSION --scope $scope
        } | connect-session
    }
}

# Record an attachment time in Unix nanoseconds for an existing canonical socket.
def "main touch" [socket: string, timestamp: int]: nothing -> nothing {
    run-command {
        $socket | touch-socket $timestamp
    }
}

# Return to the session that you opened before the current one.
def "main last" [
    --print # Print the socket of the session and do not open it
]: nothing -> nothing {
    run-command {
        let previous = get-previous-session-name

        if $previous == null {
            fail 'There is no previous session.'
        }

        if not $print {
            $previous | connect-session
            return
        }

        let session = $previous | start-session

        $session.name | touch-session
        print $session.socket
    }
}

# Create or attach to a session.
#
# The target is a session name or a directory. Without a target, pick one.
def "main attach" [
    target?: string # A session name or a directory
    --scope: string = '' # Only pick sessions under this directory
]: nothing -> nothing {
    run-command {
        $target | default {|| pick-candidate --scope $scope } | connect-session
    }
}

# Create a named session for a directory, and open it.
def "main new" [
    name: string # The name of the session
    path?: path # The directory of the project, the current directory by default
]: nothing -> nothing {
    run-command {
        $name | check-name

        let directory = $path | default $env.PWD | path expand

        if ($directory | path type) != dir {
            fail $'($directory) is not a directory.'
        }

        create-and-connect $name $directory
    }
}

# Print the sessions in a table.
#
# The table shows the name, the status, the path, and the time of the last attach.
# The status is `active` or `inactive`.
def "main list" [
    --json # Print the sessions as JSON
]: nothing -> nothing {
    run-command {
        let check = get-status-check
        list-sessions
        | insert active {|session| do $check $session.socket }
        | format-sessions --json=$json
        | print
    }
}

# Print the rows of the picker as JSON for the Neovim plugin.
def "main pick" [
    --sessions # Only list sessions, not directories
    --scope: string = '' # Only list rows under this directory
]: nothing -> nothing {
    run-command {
        let exclude = $env.NSM_SESSION? | default {|| '' }
        list-candidates --exclude $exclude --sessions=$sessions --scope $scope
        | to json
    }
}

# Start the server of a session and print its socket.
#
# The session counts as attached.
def "main start" [
    target: string # A session name or a directory
]: nothing -> nothing {
    run-command {
        let session = $target | start-session

        $session.name | touch-session
        print $session.socket
    }
}

# Stop the server of a session and forget the session.
#
# Without a name, pick one of the sessions.
# The command refuses a session with unsaved changes, and a server that does not answer.
# Use `--force` to stop it anyway.
def "main kill" [
    name?: string # The session to stop
    --all (-a) # Stop every session
    --force (-f) # Stop a session even when it has unsaved changes or does not answer
    --scope: string = '' # Only pick sessions under this directory
]: nothing -> nothing {
    run-command {
        if $all {
            kill-all $force
            return
        }

        let target = $name | default {|| pick-candidate --sessions --scope $scope }

        if $target != null {
            $target | kill-one $force
        }
    }
}

# Print the session names, one per line.
def "main names" []: nothing -> nothing {
    run-command {
        list-session-names | to text | print --no-newline
    }
}

# Print the script that completes nsm in a shell.
#
# The shell is `bash`, `zsh`, or `nu`.
def "main completions" [
    shell: string # The shell to complete for
]: nothing -> nothing {
    report-error {
        get-commands | get-completions $shell | print
    }
}

# Print the version with `--version`.
def main [
    --version (-v) # Print the version
]: nothing -> nothing {
    if $version {
        print $'nsm ($VERSION)'
    }
}

alias "main s" = main switch
alias "main l" = main last
alias "main a" = main attach
alias "main n" = main new
alias "main ls" = main list
alias "main k" = main kill
