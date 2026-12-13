#!/usr/bin/env bash
# Prints two outputs to $GITHUB_OUTPUT for the workflows to skip their jobs on. GitHub counts a
# skipped job as passed, so a required check never waits on it. Needs a checkout with the full
# history.
#   code=true  the change touches a file that is not Markdown, outside .github/ or in
#              .github/workflows/ or .github/scripts/ (CI itself): every job runs.
#   docs=true  the change touches a README.md: the terraform-docs check runs, since a README
#              holds generated tables.
#
# When the change cannot be worked out (a manual run, a new branch, a commit the checkout does
# not have), both are true: every job runs.
set -euo pipefail

out=${GITHUB_OUTPUT:-/dev/stdout}
zero=0000000000000000000000000000000000000000

case "${EVENT:?}" in
pull_request) range="${BASE:?}...${HEAD:?}" ;;
merge_group) range="${BASE:?}..${HEAD:?}" ;;
push)
	if [ "${BASE:-$zero}" = "$zero" ]; then
		printf 'code=true\ndocs=true\n' >>"$out"
		exit 0
	fi
	range="${BASE}..${HEAD:?}"
	;;
*)
	printf 'code=true\ndocs=true\n' >>"$out"
	exit 0
	;;
esac

if ! files=$(git diff --name-only "$range"); then
	echo "::warning::cannot list the files changed in $range: running every job"
	printf 'code=true\ndocs=true\n' >>"$out"
	exit 0
fi

echo "Changed files in $range:"
printf '%s\n' "$files"
code=false
if grep -qvE '(^\.github/|\.md$)' <<<"$files" || grep -qE '^\.github/(workflows|scripts)/' <<<"$files"; then
	code=true
fi
docs=false
if grep -qE '(^|/)README\.md$' <<<"$files"; then
	docs=true
fi
echo "code=$code docs=$docs"
printf 'code=%s\ndocs=%s\n' "$code" "$docs" >>"$out"
