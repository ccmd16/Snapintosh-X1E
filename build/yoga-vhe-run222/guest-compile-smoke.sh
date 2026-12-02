# SPDX-License-Identifier: MIT
# Sourced as a function by the observer. The caller supplies its private work directory.
yoga_compile_smoke() (
    set -eu
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
    work=$1
    printf 'YOGA_CC phase=toolchain\n'
    if ! clang=$(/usr/bin/xcrun --find clang 2>"$work/cc-error") || [[ ! -x $clang ]]; then
        printf 'YOGA_CC status=NO_CLANG\n'
        /usr/bin/head -c 512 "$work/cc-error" || :
        exit 2
    fi
    if ! sdk=$(/usr/bin/xcrun --sdk macosx --show-sdk-path 2>"$work/cc-error") ||
       [[ ! -f $sdk/usr/include/stdio.h ]]; then
        printf 'YOGA_CC status=NO_SDK\n'
        /usr/bin/head -c 512 "$work/cc-error" || :
        exit 3
    fi
    /bin/cat >"$work/hello.c" <<'YOGA_HELLO_C'
#include <stdio.h>

int main(void)
{
    puts("YOGA_C_HELLO");
    return 0;
}
YOGA_HELLO_C
    printf 'YOGA_CC phase=compile\n'
    if ! "$clang" -isysroot "$sdk" -Wall -Wextra -Werror -O2 "$work/hello.c" -o "$work/hello" \
         >"$work/cc-error" 2>&1; then
        printf 'YOGA_CC status=COMPILE_FAILED\n'
        /usr/bin/head -c 512 "$work/cc-error" || :
        exit 4
    fi
    printf 'YOGA_CC phase=execute\n'
    if ! result=$("$work/hello" 2>"$work/cc-error") || [[ $result != YOGA_C_HELLO ]]; then
        printf 'YOGA_CC status=EXEC_FAILED\n'
        /usr/bin/head -c 512 "$work/cc-error" || :
        exit 5
    fi
    printf 'YOGA_CC status=PASS\n'
)
