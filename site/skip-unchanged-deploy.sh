#!/usr/bin/env bash
# Vercel runs this in site/ before each deployment: exit 0 skips it, exit 1 builds it.
# When the comparison can't be made, build, so a site change is never left out.
repository=https://github.com/gustavscirulis/snapwell.git

if [ -n "${VERCEL_GIT_PREVIOUS_SHA:-}" ]; then
  # The branch's last successful deployment, so skipped commits in between are still compared.
  base=$VERCEL_GIT_PREVIOUS_SHA
elif [ "${VERCEL_ENV:-}" = preview ]; then
  # Nothing is deployed for this branch yet, so compare with the live site's branch.
  base=main
else
  echo "No earlier deployment to compare with. Building."
  exit 1
fi

# Vercel's clone holds only the last few commits and may not include the one to compare with.
if ! git cat-file -e "$base^{commit}" 2>/dev/null || [ "$base" = main ]; then
  git fetch --quiet --depth=1 "$repository" "$base" || { echo "Couldn't fetch $base. Building."; exit 1; }
  base=FETCH_HEAD
fi

if git diff --quiet "$base" HEAD -- .; then
  echo "The site hasn't changed. Skipping."
  exit 0
fi
echo "The site has changed, or couldn't be compared. Building."
exit 1
