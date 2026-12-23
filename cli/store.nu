# nu-lint-ignore-file: block_brace_spacing, max_positional_params, redundant_ignore

use lib.nu [fail remove-path warn]

const STORE_VERSION = 1

# Return the directory of the nsm state.
def get-state-dir []: nothing -> string {
    $env.XDG_STATE_HOME? | default {|| $env.HOME | path join .local/state } | path join nsm
}

# Return the path of the sessions database.
def get-db-file []: nothing -> string {
    get-state-dir | path join sessions.db
}

# Run SQL with named parameters against the sessions database.
def run-sql [--params: record = {}, --file: path]: string -> table {
    let query = $in
    let database = $file | default {|| get-db-file }
    try {
        open $database | query db $query --params $params
    } catch {|err|
        fail $'Cannot query the sessions: ($err.msg)'
    }
}

# Return the current time in nanoseconds since the epoch.
def get-time []: nothing -> int {
    date now | into int
}

# Create a complete current-format database at a new path.
def new-store [file: path]: nothing -> nothing {
    [[seed]; [0]] | into sqlite $file --table-name seed

    for query in [
        'create table sessions (
            name text primary key,
            path text not null,
            socket text not null,
            created_at integer not null,
            attached_at integer
        )'
        'create table session_locks (
            name text primary key,
            owner integer not null,
            token text not null
        )'
        'drop table seed'
        $'pragma user_version = ($STORE_VERSION)'
    ] {
        $query | run-sql --file $file | ignore
    }
}

# Return the socket path of a new session.
def make-socket-path []: string -> string {
    let name = $in
    get-state-dir | path join $'($name).sock'
}

# Return the session with a name, or nothing.
export def find-session []: string -> oneof<record<name: string, path: string, socket: string>, nothing> {
    let name = $in
    'select name, path, socket from sessions where name = :name'
    | run-sql --params {name: $name}
    | get --optional 0
}

# Return the session that uses a directory, or nothing.
export def find-session-by-path []: string -> oneof<record<name: string, path: string>, nothing> {
    let path = $in
    'select name, path from sessions where path = :path'
    | run-sql --params {path: $path}
    | get --optional 0
}

# Return the name of every session.
export def list-session-names []: nothing -> list<string> {
    'select name from sessions' | run-sql | get name
}

# Open only the current format, or publish a complete new store atomically.
export def create-store []: nothing -> nothing {
    try {
        mkdir (get-state-dir)
    } catch {|err|
        fail $"Cannot create (get-state-dir): ($err.msg)"
    }

    if not (get-db-file | path exists) {
        let temporary = mktemp --directory --tmpdir-path (get-state-dir) store.XXXXXX

        try {
            let file = $temporary | path join sessions.db
            new-store $file
            let published = ^link $file (get-db-file) | complete
            if $published.exit_code != 0 and not (get-db-file | path exists) {
                fail $'Cannot publish the sessions database: ($published.stderr | str trim)'
            }
        } catch {|err|
            try {
                $temporary | remove-path
            } catch {|cleanup|
                warn $'Cannot remove temporary store: ($cleanup.msg)'
            }
            error make $err
        }

        $temporary | remove-path
    }

    let version = 'select user_version from pragma_user_version' | run-sql | first | get user_version

    if $version != $STORE_VERSION {
        fail $'Unsupported session database format ($version). Expected ($STORE_VERSION).'
    }
}

# Claim a lock when it has no owner, and return its current owner.
export def claim-lock [name: string, owner: int, token: string]: nothing -> oneof<record<owner: int, token: string>, nothing> {
    'insert into session_locks (name, owner, token) values (:name, :owner, :token)
        on conflict (name) do nothing' | run-sql --params {name: $name, owner: $owner, token: $token} | ignore

    'select owner, token from session_locks where name = :name' | run-sql --params {name: $name} | get --optional 0
}

# Release a lock only when its token still matches.
export def release-lock [name: string, token: string]: nothing -> nothing {
    'delete from session_locks where name = :name and token = :token' | run-sql --params {name: $name, token: $token} | ignore
}

# Return the session with a name, or fail.
export def get-session []: string -> record<name: string, path: string, socket: string> {
    let name = $in
    let session = $name | find-session

    if $session == null {
        fail $'No session is named ($name).'
    }

    $session
}

# Create a session, or update its directory, and return it.
export def save-session [name: string, path: path]: nothing -> record<name: string, path: string, socket: string> {
    let upsert = 'insert into sessions (name, path, socket, created_at)
        values (:name, :path, :socket, :now)
        on conflict (name) do update set path = excluded.path'

    $upsert | run-sql --params {
        name: $name
        path: $path
        socket: ($name | make-socket-path)
        now: (get-time)
    } | ignore

    $name | get-session
}

# Return the sessions ordered by name.
export def list-sessions []: nothing -> table<name: string, path: string, socket: string, attached_at: oneof<int, nothing>> {
    'select name, path, socket, attached_at from sessions order by name' | run-sql
}

# Return the sessions ordered by the most recent attach.
export def list-recent-sessions []: nothing -> table<name: string, path: string, socket: string> {
    'select name, path, socket from sessions order by attached_at desc' | run-sql
}

# Return the name of the session that was attached before the current one.
export def get-previous-session-name []: nothing -> oneof<string, nothing> {
    'select name from sessions where attached_at is not null
        order by attached_at desc limit 1 offset 1'
    | run-sql
    | get --optional 0.name
}

# Record a newer attachment for an existing canonical socket.
export def touch-socket [timestamp: int]: string -> nothing {
    let socket = $in
    'update sessions set attached_at = :timestamp where socket = :socket
        and (attached_at is null or attached_at < :timestamp)'
    | run-sql --params {timestamp: $timestamp, socket: $socket}
    | ignore
}

# Record that a session is attached now.
export def touch-session []: string -> nothing {
    let name = $in
    'update sessions set attached_at = :now where name = :name
        and (attached_at is null or attached_at < :now)' | run-sql --params {
        now: (get-time)
        name: $name
    } | ignore
}

# Remove a session from the database.
export def delete-session []: string -> nothing {
    let name = $in
    'delete from sessions where name = :name' | run-sql --params {name: $name} | ignore
}
