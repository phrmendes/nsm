# Run every test file in its own process.
def main []: nothing -> nothing {
    let directory = $env.CURRENT_FILE | path dirname
    let files = glob $"($directory)/test_*.nu" | sort

    if ($files | is-empty) {
        error make {
            msg: $"No test files in ($directory)."
            labels: [
                {
                    text: 'Test directory'
                    span: (metadata $directory).span
                }
            ]
        }
    }

    for file in $files {
        print $"🧪 ($file | path basename)"

        nu --no-config-file $file
    }

    print '✅ Tests completed successfully'
}
