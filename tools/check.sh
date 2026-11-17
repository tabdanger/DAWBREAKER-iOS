#!/bin/sh
# Run the standalone regression checks in order, keeping each check's complete output.
# Usage: sh tools/check.sh [--swiftc PATH] [--log-dir DIR] [--list] [CHECK ...]
# With no CHECK names, run every tools/*/check.sh. Names are the directory names.
set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(dirname "$here")
compiler=${SWIFTC:-swiftc}
compiler_set=${SWIFTC:+yes}
log_dir=
list_only=no
checks=

usage() {
    cat <<'HELP'
Usage: sh tools/check.sh [--swiftc PATH] [--log-dir DIR] [--list] [CHECK ...]

Run all standalone checks sequentially, or name checks such as waveform headerknobs.
  --swiftc PATH   Swift compiler (defaults to SWIFTC, then swiftc on PATH).
  --log-dir DIR   Keep per-check logs and summary.txt in DIR (default: a fresh temp folder).
  --list          List the selected checks without running them.
  --help          Show this help.

Every selected check runs even if an earlier check fails. Any failure returns a nonzero status.
HELP
}

error() { printf 'check: %s\n' "$*" >&2; exit 2; }

add_check() {
    case "$1" in ''|*[!A-Za-z0-9_-]*) error "invalid check name: $1" ;; esac
    [ -f "$here/$1/check.sh" ] || error "unknown check: $1 (use --list)"
    case " $checks " in *" $1 "*) ;; *) checks="${checks:+$checks }$1" ;; esac
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --swiftc)
            [ "$#" -ge 2 ] && [ -n "$2" ] || error "--swiftc needs a compiler path"
            compiler=$2; compiler_set=yes; shift 2 ;;
        --log-dir)
            [ "$#" -ge 2 ] && [ -n "$2" ] || error "--log-dir needs a directory"
            log_dir=$2; shift 2 ;;
        --list) list_only=yes; shift ;;
        --help|-h) usage; exit 0 ;;
        --) shift; for name do add_check "$name"; done; break ;;
        -*) error "unknown option: $1" ;;
        *) add_check "$1"; shift ;;
    esac
done

if [ -z "$checks" ]; then
    for script in "$here"/*/check.sh; do
        [ -f "$script" ] || continue
        add_check "$(basename "$(dirname "$script")")"
    done
fi
[ -n "$checks" ] || error "no check scripts found"
if [ "$list_only" = yes ]; then
    for name in $checks; do printf '%s\n' "$name"; done
    exit 0
fi

# Resolve before a check changes directory. Older checks accept the compiler only as their
# first argument; newer ones read SWIFTC. Supplying both keeps them on the same toolchain.
if resolved=$(command -v "$compiler" 2>/dev/null); then
    case "$resolved" in /*) compiler=$resolved ;; *) compiler="$(pwd)/$resolved" ;; esac
    # Some checks also use the toolchain's swift driver or launch nested swiftc commands.
    PATH="$(dirname "$compiler"):$PATH"
    export PATH
elif [ "${compiler_set:-}" = yes ]; then
    error "Swift compiler is not executable: $compiler"
fi
SWIFTC=$compiler
export SWIFTC

if [ -n "$log_dir" ]; then
    mkdir -p "$log_dir" || error "cannot create log directory: $log_dir"
    log_dir=$(CDPATH= cd -- "$log_dir" && pwd) || exit 2
else
    log_dir=$(mktemp -d "${TMPDIR:-/tmp}/dawbreaker-check.XXXXXX") || exit 2
fi
summary="$log_dir/summary.txt"
: > "$summary" || error "cannot write summary: $summary"
printf 'Compiler: %s\nLogs: %s\n' "$compiler" "$log_dir"
cd "$root" || exit 2
total=0
for name in $checks; do total=$((total + 1)); done
passed=0
failed=0
index=0
failed_names=
started=$(date +%s)
for name in $checks; do
    index=$((index + 1))
    printf '[%s/%s] RUN %s\n' "$index" "$total" "$name"
    check_started=$(date +%s)
    if sh "$here/$name/check.sh" "$compiler" > "$log_dir/$name.log" 2>&1; then
        passed=$((passed + 1))
        result="PASS $name ($(( $(date +%s) - check_started ))s)"
    else
        status=$?
        failed=$((failed + 1))
        failed_names="${failed_names:+$failed_names }$name"
        result="FAIL $name (exit $status, $(( $(date +%s) - check_started ))s)"
        tail -n 20 "$log_dir/$name.log"
    fi
    printf '%s\n' "$result" | tee -a "$summary"
done
printf '\n%s passed, %s failed, %s total (%ss)\n' "$passed" "$failed" "$total" "$(( $(date +%s) - started ))" | tee -a "$summary"
if [ "$failed" -gt 0 ]; then
    printf 'Failed checks: %s\n' "$failed_names" | tee -a "$summary"
fi
printf 'Logs: %s\n' "$log_dir"
[ "$failed" -eq 0 ]
