#!/bin/sh
# Runs the compiler's test suites: every package under src/ that has tests,
# or only the packages named on the command line.
#
#   ./test.sh                 run every suite
#   ./test.sh lexer parser    run only these
#
# Prints one line per package and the full output of any package that fails.
# Exits with 0 if every suite passed and 1 otherwise. Test binaries go to
# .test-bin/, which git ignores.

cd "$(dirname "$0")" || exit 1

if [ "$#" -gt 0 ]; then
	packages="$*"
else
	packages=""
	for dir in src/*/; do
		pkg=$(basename "$dir")
		if ls "$dir"*_test.odin >/dev/null 2>&1; then
			packages="$packages $pkg"
		fi
	done
fi

mkdir -p .test-bin
failed=""
for pkg in $packages; do
	if [ ! -d "src/$pkg" ]; then
		printf '%-10s no such package: src/%s\n' "$pkg" "$pkg"
		failed="$failed $pkg"
		continue
	fi

	output=$(odin test "src/$pkg" -out:".test-bin/$pkg" 2>&1)
	status=$?
	summary=$(printf '%s\n' "$output" | grep '^Finished' | tail -n 1)

	if [ "$status" -eq 0 ] && [ -n "$summary" ]; then
		printf '%-10s %s\n' "$pkg" "$summary"
	else
		printf '%-10s FAILED\n' "$pkg"
		printf '%s\n\n' "$output" | sed 's/^/    /'
		failed="$failed $pkg"
	fi
done

if [ -n "$failed" ]; then
	echo "failed:$failed"
	exit 1
fi
echo "all suites passed"
