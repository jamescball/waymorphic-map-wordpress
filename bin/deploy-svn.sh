#!/usr/bin/env bash
# Uploads the version of the last commit to the plugin directory of WordPress, which is an
# SVN repository: bin/deploy-svn.sh v1.0.0
#
# The script makes one SVN commit:
#   trunk/          the files of the plugin zip (bin/build-zip.sh)
#   tags/VERSION/   an SVN copy of trunk/
#   assets/         the files of .wordpress-org/ (icon, banner, screenshots)
# A version that is in tags/ already does not change.
#
# Environment variables:
#   SVN_USERNAME  The user name on WordPress.org. Upper and lower case letters are different.
#   SVN_PASSWORD  The SVN password of the account. It is not the password of WordPress.org.
#                 Without it, svn asks for the password. svn does not keep the password.
#   SVN_URL       The SVN repository. The default is the repository of the plugin.
#   DRY_RUN       1: do all the steps but the commit, and show the changes.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
slug="waymorphic-map"
tag="${1:?Usage: bin/deploy-svn.sh v1.0.0}"
svn_url="${SVN_URL:-https://plugins.svn.wordpress.org/$slug}"
svn_url="${svn_url%/}"
cd "$root"

command -v svn >/dev/null || { echo "Subversion (the svn command) is not installed." >&2; exit 1; }
if [ -n "${SVN_PASSWORD:-}" ] && [ -z "${SVN_USERNAME:-}" ]; then
	echo "SVN_PASSWORD is set, but SVN_USERNAME is not." >&2
	exit 1
fi

# The zip of the last commit. The build stops if the version numbers and the tag do not agree.
"$root/bin/build-zip.sh" "$tag"
version="${tag#v}"
commit="$(git rev-parse --short HEAD)"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
unzip -q "$root/build/$slug.zip" -d "$work/zip"
files="$work/zip/$slug"

# A working copy of the repository. trunk/ and assets/ come with their files, and tags/ comes
# with the names of the released versions only.
echo "Reading $svn_url"
svn checkout --quiet --non-interactive --depth immediates "$svn_url" "$work/svn"
cd "$work/svn"
for folder in trunk tags assets; do
	[ -d "$folder" ] || { echo "The SVN repository has no $folder folder." >&2; exit 1; }
done
svn update --quiet --non-interactive --set-depth infinity trunk assets
svn update --quiet --non-interactive --set-depth immediates tags
# All the folders are at the same revision before the changes.
svn update --quiet --non-interactive

if [ -e "tags/$version" ]; then
	svn export --quiet --non-interactive "$svn_url/tags/$version" "$work/released"
	if diff -r "$work/released" "$files" >/dev/null; then
		echo "Version $version is in the plugin directory already, with the same files. There is nothing to upload."
		exit 0
	fi
	echo "Version $version is in the plugin directory already, with different files (released, zip):" >&2
	( cd "$work" && diff -rq released "zip/$slug" >&2 ) || true
	echo "A released version must not change. Give the plugin a new version number." >&2
	exit 1
fi

# trunk/ gets the files of the zip, and assets/ gets the files of .wordpress-org/. The files
# that the folders have now go out first: thus svn sees the files that do not come back.
find trunk assets -mindepth 1 -maxdepth 1 ! -name .svn -exec rm -rf {} +
cp -R "$files/." trunk/
git -C "$root" archive --format=tar "HEAD:.wordpress-org" | tar -x -f - -C assets
# svn removes the files and the folders that did not come back ("!" in the status), and the
# ones that came back as a different type, a file for a folder or a folder for a file ("~").
# The status gives a folder before its contents: when the folder goes, its contents go too.
gone="$(svn status trunk assets | sed -n 's/^[!~] *//p')"
last=""
while IFS= read -r path; do
	[ -n "$path" ] || continue
	case "$path" in
		"$last"/*) continue ;;
	esac
	# The @ at the end: svn must not read an @ in the name of a file as a revision.
	svn remove --quiet --keep-local "$path@"
	last="$path"
done <<< "$gone"
# --no-ignore: svn adds each file, also a file with a name that svn usually ignores (*.so, *.a).
svn add --quiet --force --no-ignore trunk assets

# The browser must show the pictures of assets/ on the page of the plugin, not download them.
for file in assets/*; do
	case "$file" in
		*.png) type="image/png" ;;
		*.jpg | *.jpeg) type="image/jpeg" ;;
		*.gif) type="image/gif" ;;
		*.svg) type="image/svg+xml" ;;
		*) continue ;;
	esac
	svn propset --quiet svn:mime-type "$type" "$file@"
done

svn copy --quiet trunk "tags/$version"

# Before the commit: trunk/ and the tag have the files of the zip and no other files, and svn
# has each file of the three folders.
unknown="$(svn status --no-ignore trunk assets "tags/$version" | grep -E '^[?!I~C]' || true)"
if [ -n "$unknown" ] || ! diff -r -x .svn "$files" trunk >/dev/null || ! diff -r -x .svn "$files" "tags/$version" >/dev/null; then
	echo "The SVN folders do not agree with the zip. Nothing was uploaded." >&2
	[ -z "$unknown" ] || printf '%s\n' "$unknown" >&2
	diff -rq -x .svn "$files" trunk >&2 || true
	diff -rq -x .svn "$files" "tags/$version" >&2 || true
	exit 1
fi

echo "The changes for version $version:"
svn status

if [ "${DRY_RUN:-}" = "1" ]; then
	echo "Dry run: no commit."
	exit 0
fi

message="Version $version (git commit $commit)"
if [ -n "${SVN_PASSWORD:-}" ]; then
	# svn reads the password from its standard input: the password is not in the list of the
	# processes, and svn does not keep it.
	printf '%s' "$SVN_PASSWORD" | svn commit --non-interactive --no-auth-cache --username "$SVN_USERNAME" --password-from-stdin -m "$message"
else
	# svn asks for the password, and does not keep it. Without a terminal, svn cannot ask.
	options=( --no-auth-cache )
	[ -t 0 ] || options+=( --non-interactive )
	[ -z "${SVN_USERNAME:-}" ] || options+=( --username "$SVN_USERNAME" )
	svn commit "${options[@]}" -m "$message"
fi
echo "Version $version is in $svn_url"
