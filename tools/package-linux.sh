#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
bundle=$(realpath "${1:-$repo/build/linux/x64/release/bundle}")
output=$(realpath -m "${2:-$repo/build/packages}")
version=$(sed -n 's/^version: *\([^+[:space:]]*\).*/\1/p' "$repo/pubspec.yaml")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$ ]] || { echo 'Invalid application version' >&2; exit 1; }
name=${HFUT_LINUX_PACKAGE_NAME:-HFUTClassroom-$version-Linux-x64}
[[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]+$ ]] || { echo 'Invalid package name' >&2; exit 1; }
[[ -f "$bundle/hfut_live" && -f "$bundle/hfut_cli" ]] || { echo 'Build the GUI and CLI first.' >&2; exit 1; }
mkdir -p "$output"
package="$output/$name"
[[ ! -e "$package.deb" ]] || { echo 'Debian package already exists.' >&2; exit 1; }
if [[ "${HFUT_LINUX_RESUME:-0}" == 1 && -d "$package" ]]; then
  (cd "$package" && sha256sum -c manifest.sha256 >/dev/null)
else
[[ ! -e "$package" && ! -e "$package.tar.gz" ]] || { echo 'Package already exists; choose a new HFUT_LINUX_PACKAGE_NAME.' >&2; exit 1; }
mkdir -p "$package"
cp -a "$bundle/." "$package/"
cp "$repo/docs/PORTABILITY.md" "$package/README.md"
cp "$repo/docs/CLI.md" "$package/CLI.md"
cp -a "$repo/packaging/licenses" "$package/licenses"
cp -a "$repo/assets/licenses/." "$package/licenses/"
cat > "$package/start.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
directory=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
export LD_LIBRARY_PATH="$directory/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$directory/hfut_live" "$@"
SH
cat > "$package/hfut" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
directory=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
exec "$directory/hfut_cli" "$@"
SH
chmod +x "$package/start.sh" "$package/hfut" "$package/hfut_live" "$package/hfut_cli"
(cd "$package" && find . -type f ! -name manifest.sha256 -print0 | sort -z | xargs -0 sha256sum > manifest.sha256)
fi
tar --owner=0 --group=0 --numeric-owner --mode='go-w' -C "$output" -czf "$package.tar.gz" "$name"
if command -v dpkg-deb >/dev/null; then
  # DrvFS/NTFS mounts can report every directory as 0777. Debian control files
  # need real POSIX permissions, so prepare the package on a native filesystem.
  staging=$(mktemp -d /tmp/hfut-deb.XXXXXX)
  trap 'if [[ "$staging" == /tmp/hfut-deb.* ]]; then rm -rf -- "$staging"; fi' EXIT
  mkdir -p "$staging/DEBIAN" "$staging/opt/hfut-classroom" "$staging/usr/share/applications" "$staging/usr/share/icons/hicolor/scalable/apps" "$staging/usr/bin"
  cp -a "$package/." "$staging/opt/hfut-classroom/"
  cp "$repo/packaging/linux/hfut-live.desktop" "$staging/usr/share/applications/"
  cp "$repo/packaging/linux/hfut-live.svg" "$staging/usr/share/icons/hicolor/scalable/apps/"
  ln -s /opt/hfut-classroom/hfut "$staging/usr/bin/hfut"
  cat > "$staging/DEBIAN/control" <<'CONTROL'
Package: hfut-classroom
Version: 1.0.0
Architecture: amd64
Maintainer: HFUT Classroom contributors
Section: education
Priority: optional
Depends: libgtk-3-0t64, libwebkit2gtk-4.1-0, libmpv2, libsecret-tools, ffmpeg, xdg-utils, gnome-keyring | kwallet6
Recommends: fonts-noto-cjk
Description: HFUT classroom calendar, live video, recordings and transcripts
 Flutter desktop application with an independent agent CLI.
CONTROL
  sed -i "s/^Version: .*/Version: $version/" "$staging/DEBIAN/control"
  find "$staging" -type d -exec chmod 0755 {} +
  find "$staging" -type f -exec chmod 0644 {} +
  chmod 0755 "$staging/opt/hfut-classroom/hfut_live" "$staging/opt/hfut-classroom/hfut_cli" "$staging/opt/hfut-classroom/hfut" "$staging/opt/hfut-classroom/start.sh"
  dpkg-deb --root-owner-group --build "$staging" "$package.deb"
fi
for file in "$package.tar.gz" "$package.deb"; do
  if [[ -f "$file" ]]; then (cd "$output" && sha256sum "$(basename "$file")") > "$file.sha256"; fi
done
echo "$package"
