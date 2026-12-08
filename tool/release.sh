#!/usr/bin/env bash
# Releases packages to pub.dev through the Publish workflow.
#
#   tool/release.sh                    # every package whose version is untagged
#   tool/release.sh synclane_drift     # specific packages
#   tool/release.sh --dry-run          # show the tags without pushing them
#
# Tags are pushed one at a time, in dependency order, waiting for each publish
# to succeed: GitHub starts no workflow when more than three tags are pushed
# at once, and a package can only be published once its dependencies are.
set -euo pipefail

order=(synclane synclane_test synclane_drift synclane_dio synclane_flutter synclane_inspector)

dry_run=false
requested=()
for arg in "$@"; do
  case "$arg" in
    --dry-run) dry_run=true ;;
    -*) echo "Unknown option: $arg" >&2; exit 2 ;;
    *) requested+=("$arg") ;;
  esac
done

cd "$(git rev-parse --show-toplevel)"

for package in "${requested[@]}"; do
  if [[ ! " ${order[*]} " =~ " $package " ]]; then
    echo "Unknown package: $package (expected one of: ${order[*]})" >&2
    exit 2
  fi
done

if [[ "$(git rev-parse --abbrev-ref HEAD)" != main ]]; then
  echo "Release from main." >&2
  exit 1
fi
if [[ -n "$(git status --porcelain)" ]]; then
  echo "The working tree has uncommitted changes." >&2
  exit 1
fi
git fetch --quiet --tags origin main
if [[ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]]; then
  echo "Local main differs from origin/main; pull or push first." >&2
  exit 1
fi

tags=()
for package in "${order[@]}"; do
  if (( ${#requested[@]} )) && [[ ! " ${requested[*]} " =~ " $package " ]]; then
    continue
  fi
  version="$(sed -n 's/^version: *//p' "packages/$package/pubspec.yaml")"
  tag="$package-v$version"
  if git rev-parse --quiet --verify "refs/tags/$tag" >/dev/null; then
    if (( ${#requested[@]} )); then
      echo "$tag already exists: bump the version in packages/$package/pubspec.yaml." >&2
      exit 1
    fi
    continue # already released
  fi
  tags+=("$tag")
done

if (( ${#tags[@]} == 0 )); then
  echo "Nothing to release: every package version is already tagged."
  exit 0
fi

echo "Releasing, in order: ${tags[*]}"
if $dry_run; then
  exit 0
fi

for tag in "${tags[@]}"; do
  package="${tag%-v*}"
  git tag -a "$tag" -m "$package ${tag##*-v}"
  git push --quiet origin "$tag"
  echo "Pushed $tag; waiting for the Publish workflow..."

  run_id=""
  for _ in $(seq 1 30); do
    run_id="$(gh run list --workflow publish.yml --event push --limit 20 \
      --json databaseId,headBranch \
      --jq ".[] | select(.headBranch == \"$tag\") | .databaseId" | head -n 1)"
    [[ -n "$run_id" ]] && break
    sleep 5
  done
  if [[ -z "$run_id" ]]; then
    echo "No Publish run started for $tag. Check the Actions tab." >&2
    exit 1
  fi

  if ! gh run watch "$run_id" --exit-status; then
    echo "Publishing $tag failed: https://github.com/$(gh repo view --json nameWithOwner --jq .nameWithOwner)/actions/runs/$run_id" >&2
    echo "Later tags were not pushed." >&2
    exit 1
  fi
  echo "Published $tag."
done
