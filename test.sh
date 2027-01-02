#!/bin/sh
# Runs the compiler's test suites: every package under src/ that has tests,
# or only the packages named on the command line.
#
#   ./test.sh                 run every suite
#   ./test.sh lexer parser    run only these
#   ./test.sh --allow-skips   don't fail because tests were skipped
#
# Prints one line per package and the full output of any package that fails.
# Exits with 0 if every suite passed and no test was skipped, and 1 otherwise.
# Test binaries go to .test-bin/, which git ignores.
#
# Odin's test runner has no skipping: a test that can't run logs a warning that
# starts with "skipped" and returns, and the runner counts it as passed. So the
# skipped tests are counted here, by the test names in those warnings.

cd "$(dirname "$0")" || exit 1

allow_skips=false
packages=""
for arg in "$@"; do
	case "$arg" in
	--allow-skips) allow_skips=true ;;
	-*)
		echo "unknown option: $arg" >&2
		exit 1
		;;
	*) packages="$packages $arg" ;;
	esac
done

if [ -z "$packages" ]; then
	for dir in src/*/; do
		pkg=$(basename "$dir")
		if ls "$dir"*_test.odin >/dev/null 2>&1; then
			packages="$packages $pkg"
		fi
	done
fi

# On Windows, Odin wants the name of a program to end in .exe.
exe=""
if [ "$OS" = Windows_NT ]; then
	exe=.exe
fi

mkdir -p .test-bin
failed=""
skipped_total=0
for pkg in $packages; do
	if [ ! -d "src/$pkg" ]; then
		printf '%-10s no such package: src/%s\n' "$pkg" "$pkg"
		failed="$failed $pkg"
		continue
	fi

	output=$(odin test "src/$pkg" -out:".test-bin/$pkg$exe" 2>&1)
	status=$?
	summary=$(printf '%s\n' "$output" | grep '^Finished' | tail -n 1)

	skipped=$(printf '%s\n' "$output" |
		sed -n 's/.*\[WARN \].*:\([A-Za-z0-9_]*\)()\].* *skipped.*/\1/p' | sort -u | grep -c .)
	skipped_total=$((skipped_total + skipped))
	note=""
	if [ "$skipped" -gt 0 ]; then
		note=" ($skipped skipped)"
	fi

	if [ "$status" -eq 0 ] && [ -n "$summary" ]; then
		printf '%-10s %s%s\n' "$pkg" "$summary" "$note"
	else
		printf '%-10s FAILED\n' "$pkg"
		printf '%s\n\n' "$output" | sed 's/^/    /'
		failed="$failed $pkg"
	fi
done

echo "skipped tests: $skipped_total"
if [ -n "$failed" ]; then
	echo "failed:$failed"
	exit 1
fi
if [ "$skipped_total" -gt 0 ] && [ "$allow_skips" = false ]; then
	echo "failed: tests were skipped (is ilasm, dotnet or ilverify missing?); --allow-skips accepts that"
	exit 1
fi
echo "all suites passed"
