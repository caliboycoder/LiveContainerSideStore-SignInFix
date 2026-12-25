#!/bin/bash
# usage: tests/run.sh [live]
set -euo pipefail
src=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# The fake keychain only interposes from an inserted library, so the tests live in one.
clang -fobjc-arc -Wall -Werror -dynamiclib "$src/SignInFix.m" "$src/IdentitySearch.m" \
    -framework Foundation -framework Security -o "$work/libfix.dylib"
clang -fobjc-arc -Wall -Werror -dynamiclib "$src/tests/test.m" "$work/libfix.dylib" \
    -framework Foundation -framework Security -o "$work/libtest.dylib"
printf 'int run_tests(int, char **);\nint main(int c, char **v) { return run_tests(c, v); }\n' > "$work/main.c"
clang "$work/main.c" "$work/libtest.dylib" -o "$work/tests"
DYLD_INSERT_LIBRARIES="$work/libtest.dylib" "$work/tests" "$@"
