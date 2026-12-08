use lib.nu [fail get-display-path]

const DEFAULT_ICONS = {
    running: 🟢
    stored: ⚫
    directory: 📁
}

const DEFAULT_START = {
    environment: true
    timeout: 300
}

# Return the path of the configuration file.
def get-config-file []: nothing -> string {
    ($env.XDG_CONFIG_HOME? | default ($env.HOME | path join .config)) | path join .nsm.nuon
}

# Report an invalid configuration value with its file and key.
def invalid-config [file: path, key: string, expected: string]: nothing -> error {
    fail $'Invalid configuration in ($file | get-display-path): ($key) must be ($expected).'
}

# Check user configuration before merging defaults.
def check-config [file: path]: record -> nothing {
    let user = $in

    for key in [icons restore start] {
        if $key in $user and ($user | get --optional $key | describe --detailed | get type) != record {
            invalid-config $file $key 'a record'
        }
    }

    if projects in $user {
        if ($user.projects | describe --detailed | get type) != list {
            invalid-config $file projects 'a list of strings'
        }
        if not ($user.projects | all {|path| ($path | describe) == string }) {
            invalid-config $file projects 'a list of strings'
        }
    }

    let start = $user.start? | default {}
    if environment in $start and ($start.environment | describe) != bool {
        invalid-config $file start.environment 'a boolean'
    }

    if timeout in $start and (($start.timeout | describe) != int or $start.timeout <= 0) {
        (invalid-config
            $file
            start.timeout
            'a positive integer of seconds'
        )
    }

    let icons = $user.icons? | default {}
    for key in ($DEFAULT_ICONS | columns) {
        if $key in $icons and ($icons | get --optional $key | describe) != string {
            invalid-config $file $'icons.($key)' 'a string'
        }
    }

    let restore = $user.restore? | default {}
    if $restore.file? != null and ($restore.file | describe) != string {
        invalid-config $file restore.file 'a string or null'
    }
}

# Return the configuration, with the defaults for the missing keys.
export def get-config []: nothing -> record<projects: list<string>, icons: record<running: string, stored: string, directory: string>, restore: record<file: oneof<string, nothing>>, start: record<environment: bool, timeout: int>> {
    let file = get-config-file

    if not ($file | path exists) {
        return {
            projects: []
            icons: $DEFAULT_ICONS
            restore: {file: null}
            start: $DEFAULT_START
        }
    }

    let user = try {
        open $file
    } catch {|err|
        fail $'Cannot read ($file | get-display-path): ($err.msg)'
    }

    if ($user | describe --detailed | get type) != record {
        invalid-config $file configuration 'a record'
    }

    $user | check-config $file

    {
        projects: ($user.projects? | default [])
        icons: ($DEFAULT_ICONS | merge ($user.icons? | default {}))
        restore: {file: $user.restore?.file?}
        start: ($DEFAULT_START | merge ($user.start? | default {}))
    }
}
