# nu-lint-ignore-file: block_brace_spacing

use config.nu [get-config]
use lib.nu [fail get-display-path warn]
use server.nu [get-status-check]
use store.nu [list-recent-sessions]

const PROJECT_DEPTH = 4
const ZOXIDE_LIMIT = 5

# Return the icon of a row source, or the directory icon.
def get-icon [source: string]: record<running: string, stored: string, directory: string> -> string {
    let icons = $in
    $icons | get --optional $source | default $icons.directory
}

# Return the label of a row: its icon, its path, and the zoxide tag.
def get-label [options: record<icons: record<running: string, stored: string, directory: string>, roots: list<string>>]: record<path: string, source: string> -> string {
    let row = $in
    let icon = $options.icons | get-icon $row.source
    let target = $row.path | path expand

    let root = $options.roots | where {|candidate|
        let prefix = if $candidate == '/' { '/' } else { $'($candidate)/' }
        $target != $candidate and ($target | str starts-with $prefix)
    } | get --optional 0

    let path = if $root == null {
        $row.path | get-display-path
    } else {
        let offset = ($root | str length) + (if $root == '/' { 0 } else { 1 })
        $target | str substring $offset..
    }

    let suffix = if $row.source == zoxide { ' [Z]' } else { '' }

    $"($icon) ($path)($suffix)"
}

# Return the scope from the argument or from `NSM_SCOPE`, or an empty string.
def get-scope []: string -> string {
    let scope = $in
    let scope = if ($scope | is-not-empty) {
        $scope
    } else {
        $env.NSM_SCOPE?
    }

    if ($scope | is-empty) {
        ''
    } else {
        $scope | path expand
    }
}

# Return the directories that zoxide knows, most used first.
def list-zoxide []: nothing -> list<string> {
    if (which zoxide | is-empty) {
        warn 'zoxide is missing. nsm hides the recent directories.'
        return []
    }

    zoxide query --list | lines
}

# Check whether an expanded path is inside an expanded scope, or keep it when the scope is empty.
def in-scope [scope: string]: string -> bool {
    let path = $in
    if ($scope | is-empty) {
        return true
    }

    let prefix = if $scope == '/' { '/' } else { $"($scope)/" }
    $path == $scope or ($path | str starts-with $prefix)
}

# Return the picker rows of the sessions, without the excluded name.
def list-session-rows [exclude: string, options: record<icons: record<running: string, stored: string, directory: string>, roots: list<string>>]: nothing -> table<label: string, name: oneof<string, nothing>, path: string, source: string> {
    let check = get-status-check
    list-recent-sessions
    | where name != $exclude
    | insert source {|session| if (do $check $session.socket) { 'running' } else { 'stored' } }
    | insert label {|session| $session | get-label $options }
    | select label name path source
}

# Return the picker rows of directories that are not sessions.
def make-directory-rows [source: string, options: record<icons: record<running: string, stored: string, directory: string>, roots: list<string>>]: list<string> -> table<label: string, name: oneof<string, nothing>, path: string, source: string> {
    uniq
    | wrap path
    | insert name null
    | insert source $source
    | insert label {|row| $row | get-label $options }
    | select label name path source
}

# Return the session name of a picker row, or its directory when the row has no session.
export def get-pick-target []: record<name: oneof<string, nothing>, path: string> -> string {
    let row = $in
    let name = $row.name

    if ($name | is-empty) {
        $row.path
    } else {
        $name
    }
}

# Pick a row with a fuzzy list, and return its session name, its directory, or nothing on cancel.
export def pick-candidate [--exclude: string = '', --sessions, --scope: string = '']: nothing -> oneof<string, nothing> {
    let candidates = list-candidates --exclude $exclude --sessions=$sessions --scope $scope

    if ($candidates | is-empty) {
        fail 'There is nothing to pick. Start a session with `nsm new <name>`.'
    }

    let picked = $candidates | input list --fuzzy --display label --no-footer 'nsm> '

    if $picked == null {
        return null
    }

    $picked | get-pick-target
}

# Return the git repositories below expanded project roots.
export def list-projects []: list<string> -> list<string> {
    let roots = $in
    $roots
    | each {|root|
        if ($root | path exists) {
            glob --depth $PROJECT_DEPTH $"($root)/**/.git" | path dirname
        } else {
            []
        }
    }
    | flatten
    | uniq
}

# Return the picker rows as a stream, one source at a time.
export def list-candidates [--exclude: string = '', --sessions, --scope: string = '']: nothing -> table<label: string, name: oneof<string, nothing>, path: string, source: string> {
    let config = get-config
    let roots = $config.projects | each { path expand } | uniq
    let options = {
        icons: $config.icons
        roots: ($roots | sort-by {|root| $root | str length } | reverse)
    }
    let scope = $scope | get-scope

    let known = list-session-rows $exclude $options

    if $sessions {
        return ($known | where (($it.path | path expand) | in-scope $scope))
    }

    let sources = [
        {|| $known }
        {||
            $roots
            | list-projects
            | where { ($in | path exists) and $in not-in $known.path }
            | make-directory-rows directory $options
        }
        {||
            list-zoxide
            | where {
                let path = $in
                let target = $path | path expand
                ($path | path exists) and $path not-in $known.path and (not ($roots | any {|root| $target | in-scope $root }))
            }
            | first $ZOXIDE_LIMIT
            | make-directory-rows zoxide $options
        }
    ]

    $sources
    | each --flatten {|source| do $source }
    | where (($it.path | path expand) | in-scope $scope)
}
