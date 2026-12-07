[[ $# -eq 1 && -f "$1" ]] || fail 'Expected the signed upgrade archive.'
require_writable_data
[[ -d "$parent" && ! -L "$parent" && ! -L "$bundle" ]]
archive_digest=$(/usr/bin/shasum -a 256 <"$1" | /usr/bin/awk '{ print $1 }')
[[ "$archive_digest" == @ARCHIVE_SHA@ ]] || fail 'Upgrade archive hash mismatch.'

old_hash=@OLD_CDHASH@
new_hash=@NEW_CDHASH@
old_compiler_hash=$compiler_cdhash
new_compiler_hash=@NEW_COMPILER_CDHASH@
backup_dir=$parent/.yoga-a7xx-run@UPGRADE_RUN@-backup
backup=$backup_dir/AdrenoMetal.bundle
[[ ! -L "$backup_dir" && ! -L "$backup" ]]

verify_bundle() {
    [[ -d "$1" && ! -L "$1" ]]
    /usr/bin/codesign --verify --deep --strict "$1"
    check_signature "$1" "$2"
    check_signature "$1/Contents/Frameworks/libAdrenoCompiler.dylib" "$3"
}

# Recover an interruption between moving the previous bundle and activating the new one.
if [[ ! -e "$bundle" && -d "$backup" ]]; then
    verify_bundle "$backup" "$old_hash" "$old_compiler_hash"
    /bin/mv -n "$backup" "$parent/"
    [[ -d "$bundle" && ! -e "$backup" ]]
    /bin/sync
fi

current=$(/usr/bin/codesign -dvvv "$bundle" 2>&1 | /usr/bin/awk -F= '$1 == "CDHash" { print $2 }')
if [[ "$current" == "$new_hash" ]]; then
    verify_bundle "$bundle" "$new_hash" "$new_compiler_hash"
    verify_bundle "$backup" "$old_hash" "$old_compiler_hash"
    exit 0
fi
[[ "$current" == "$old_hash" && ! -e "$backup" ]] || fail 'Unexpected installed or backup bundle.'
verify_bundle "$bundle" "$old_hash" "$old_compiler_hash"

stage=$(/usr/bin/mktemp -d "$parent/.yoga-a7xx-upgrade.XXXXXXXX")
installed=0
committed=0
upgrade_cleanup() {
    local rc=$?
    trap - EXIT
    if (( !committed )) && [[ -d "$backup" ]]; then
        if (( installed )) && [[ -d "$bundle" && ! -L "$bundle" ]]; then
            /bin/mv -n "$bundle" "$stage/rejected" || rc=1
        fi
        if [[ ! -e "$bundle" && ! -L "$bundle" ]]; then
            /bin/mv -n "$backup" "$parent/" || rc=1
            /bin/sync
        fi
        [[ ! -e "$backup" && -d "$bundle" ]] || printf 'YOGA_A7XX_ROLLBACK_PENDING\n' >&2
    fi
    [[ "$stage" == "$parent"/.yoga-a7xx-upgrade.* ]] && /bin/rm -rf -- "$stage"
    exit "$rc"
}
trap upgrade_cleanup EXIT

/usr/bin/tar -xf "$1" -C "$stage" AdrenoMetal.bundle
candidate=$stage/AdrenoMetal.bundle
/usr/sbin/chown -R root:wheel "$candidate"
verify_bundle "$candidate" "$new_hash" "$new_compiler_hash"
/usr/bin/install -d -o root -g wheel -m 700 "$backup_dir"
/bin/mv -n "$bundle" "$backup_dir/"
[[ ! -e "$bundle" && -d "$backup" ]]
/bin/mv -n "$candidate" "$parent/"
[[ ! -e "$candidate" && -d "$bundle" ]]
installed=1
verify_bundle "$bundle" "$new_hash" "$new_compiler_hash"
/bin/sync
committed=1
printf 'YOGA_A7XX_UPGRADED %s\n' "$new_hash"
