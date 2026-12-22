#!/bin/sh
# Rutile installer — the documented path in README "Install".
#
# What it does, in order: detects OS and architecture, downloads the release's
# SHA256SUMS, picks the one package for this platform (or the RUTILE_VERSION
# pin), downloads that package, verifies its sha256, installs it under the user
# path, and runs `rutile --version` to prove the installed binary answers. A
# second run with the same version installed answers "already installed" and
# downloads nothing.
#
# Pure POSIX sh (dash on Linux, /bin/sh on macOS). Needs curl, tar and a sha256
# tool; Linux also needs zstd to unpack the archive.
#
# Environment overrides (all optional):
#   RUTILE_RELEASE_BASE_URL  release asset directory
#                            (default: the GitHub "latest release" download URL)
#   RUTILE_VERSION           install exactly this version instead of the only one listed
#   RUTILE_INSTALL_DIR       Linux install root (default: ~/.local/opt/rutile)
#   RUTILE_BIN_DIR           directory for the `rutile` launcher (default: ~/.local/bin)
#   RUTILE_YES=1             macOS: install into /Applications without the prompt
set -eu
umask 022

PRODUCT=rutile
BASE_URL=${RUTILE_RELEASE_BASE_URL:-https://github.com/KyaniteLabs/rutile/releases/latest/download}
PIN=${RUTILE_VERSION:-}
INSTALL_DIR=${RUTILE_INSTALL_DIR:-"$HOME/.local/opt/$PRODUCT"}
BIN_DIR=${RUTILE_BIN_DIR:-"$HOME/.local/bin"}

die() { printf '%s-install: %s\n' "$PRODUCT" "$*" >&2; exit 1; }
note() { printf '%s-install: %s\n' "$PRODUCT" "$*"; }
need() { command -v "$1" >/dev/null 2>&1 || die "needs $1 ($2)"; }

# version_of <executable>: prints the version `--version` reports, or nothing.
version_of() {
  [ -x "$1" ] || return 0
  out=$("$1" --version 2>/dev/null) || return 0
  case "$out" in
    "Rutile "*) printf '%s\n' "$out" | awk '{print $2}' ;;
  esac
}

# launcher_note <bin dir>: says so when that directory is not on PATH.
launcher_note() {
  case ":$PATH:" in
    *":$1:"*) ;;
    *) note "add $1 to PATH to run $PRODUCT from a terminal." ;;
  esac
}

# ---------------------------------------------------------------- 1. platform
case $(uname -s) in
  Linux) os=linux ;;
  Darwin) os=darwin ;;
  *) die "unsupported operating system: $(uname -s)" ;;
esac
case $(uname -m) in
  x86_64 | amd64) arch=x86_64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) die "unsupported architecture: $(uname -m)" ;;
esac
case "$os/$arch" in
  linux/x86_64) suffix=-linux-x86_64.tar.zst ;;
  darwin/arm64 | darwin/x86_64) suffix=-macos-$arch.app.zip ;;
  *) die "no package for $os/$arch" ;;
esac
note "platform: $os/$arch (package *$suffix)"

need curl "https://curl.se"
need tar "tar"
if [ "$os" = linux ]; then need zstd "sudo apt install zstd"; fi
if [ "$os" = darwin ]; then need unzip "part of macOS"; fi
if command -v sha256sum >/dev/null 2>&1; then
  sha256_of() { sha256sum "$1" | awk '{print $1}'; }
elif command -v shasum >/dev/null 2>&1; then
  sha256_of() { shasum -a 256 "$1" | awk '{print $1}'; }
else
  die "needs sha256sum or shasum"
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/$PRODUCT-install.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ------------------------------------------------------- 2. checksum manifest
if ! curl -fsSL "$BASE_URL/SHA256SUMS" -o "$work/SHA256SUMS"; then
  die "could not download $BASE_URL/SHA256SUMS"
fi
# Rows are `<sha256>  <asset name>` (sha256sum -c format). Keep the ones for
# this platform, honouring an exact version pin when given.
rows=$(awk -v suffix="$suffix" -v pin="$PIN" '
  NF == 2 && length($1) == 64 && substr($2, length($2) - length(suffix) + 1) == suffix {
    if (pin == "" || index($2, "-" pin "-") > 0) print $1, $2
  }' "$work/SHA256SUMS")
count=$(printf '%s\n' "$rows" | grep -c . || true)
if [ "$count" -eq 0 ]; then
  die "no package for $os/$arch in SHA256SUMS. Listed assets: $(awk '{print $2}' "$work/SHA256SUMS" | tr '\n' ' ')"
fi
if [ "$count" -gt 1 ]; then
  die "several packages match; set RUTILE_VERSION to one of: $(printf '%s\n' "$rows" | awk '{print $2}' | tr '\n' ' ')"
fi
expected_sha=${rows% *}
asset=${rows#* }
version=$(printf '%s\n' "$asset" | awk -v pre="Rutile-" -v suffix="$suffix" '
  { name = substr($0, length(pre) + 1); print substr(name, 1, length(name) - length(suffix)) }')
[ -n "$version" ] || die "could not read a version from the asset name $asset"
note "release: $version ($asset)"

# ----------------------------------------------- 3. already installed? done.
case "$os" in
  linux) installed_exe="$INSTALL_DIR/$version/bin/$PRODUCT" ;;
  darwin) installed_exe="/Applications/Rutile.app/Contents/MacOS/Rutile" ;;
esac
if [ "$(version_of "$installed_exe")" = "$version" ]; then
  if [ "$os" = linux ]; then
    mkdir -p "$BIN_DIR"
    ln -sfn "$installed_exe" "$BIN_DIR/$PRODUCT"
    launcher_note "$BIN_DIR"
  fi
  note "Rutile $version is already installed at $installed_exe; nothing to do."
  exit 0
fi

# ------------------------------------------------- 4. download and verify
if ! curl -fSL "$BASE_URL/$asset" -o "$work/$asset"; then
  die "could not download $BASE_URL/$asset"
fi
actual_sha=$(sha256_of "$work/$asset")
if [ "$actual_sha" != "$expected_sha" ]; then
  die "checksum mismatch for $asset: expected $expected_sha, got $actual_sha"
fi
note "checksum ok: $actual_sha  $asset"

# ------------------------------------------------------------- 5. install
case "$os" in
  linux)
    target="$INSTALL_DIR/$version"
    mkdir -p "$target"
    zstd -dc "$work/$asset" | tar -x -C "$target" --strip-components=1
    exe="$target/bin/$PRODUCT"
    [ -x "$exe" ] || die "package $asset did not contain bin/$PRODUCT"
    ;;
  darwin)
    unzip -q "$work/$asset" -d "$work"
    [ -d "$work/Rutile.app" ] || die "package $asset did not contain Rutile.app"
    dest="$HOME/Applications"
    if [ -w /Applications ]; then
      consent=0
      if [ "${RUTILE_YES:-0}" = 1 ]; then
        consent=1
      else
        printf 'Install Rutile.app into /Applications? [y/N] '
        read -r answer || answer=
        case "$answer" in y | Y | yes | YES) consent=1 ;; esac
      fi
      [ "$consent" = 1 ] && dest=/Applications
    fi
    mkdir -p "$dest"
    rm -rf "$dest/Rutile.app"
    cp -R "$work/Rutile.app" "$dest/Rutile.app"
    exe="$dest/Rutile.app/Contents/MacOS/Rutile"
    ;;
esac

# ------------------------------------------------------------ 6. it answers
got=$(version_of "$exe")
if [ -z "$got" ]; then
  "$exe" --version || true
  case "$os" in
    linux) die "the installed binary did not answer --version. It needs the runtime libraries libgtk-3.so.0, libgtksourceview-4.so.0, libwebkit2gtk-4.1.so.0 and libjavascriptcoregtk-4.1.so.0 (Debian/Ubuntu: libgtk-3-0 libgtksourceview-4-0 libwebkit2gtk-4.1-0 libjavascriptcoregtk-4.1-0)." ;;
    *) die "the installed binary did not answer --version (see the message above)." ;;
  esac
fi
[ "$got" = "$version" ] || die "the installed binary reports '$got', expected '$version'"
note "verified: $exe --version prints 'Rutile $got'"

# ------------------------------------------------------ 7. launcher + tidy
if [ "$os" = linux ]; then
  mkdir -p "$BIN_DIR"
  ln -sfn "$exe" "$BIN_DIR/$PRODUCT"
  launcher_note "$BIN_DIR"
  # Remove older versions this installer owns; keep the one just verified.
  for other in "$INSTALL_DIR"/*/; do
    [ "${other%/}" != "$target" ] || continue
    [ -x "${other}bin/$PRODUCT" ] || continue
    rm -rf "${other%/}"
  done
  # Launcher entry so the application menu lists Rutile (freedesktop.org).
  apps=${XDG_DATA_HOME:-"$HOME/.local/share"}/applications
  if mkdir -p "$apps" 2>/dev/null && [ -w "$apps" ]; then
    printf '%s\n' \
      '[Desktop Entry]' \
      'Type=Application' \
      'Name=Rutile' \
      'GenericName=Markdown Editor' \
      'Comment=A local-first writing studio by Kyanite.' \
      "Exec=$BIN_DIR/$PRODUCT %f" \
      "TryExec=$BIN_DIR/$PRODUCT" \
      "Icon=$PRODUCT" \
      'Terminal=false' \
      'Categories=Office;TextEditor;' \
      'MimeType=text/markdown;text/x-markdown;' \
      > "$apps/$PRODUCT.desktop"
    note "launcher entry: $apps/$PRODUCT.desktop"
  fi
  note "PATH launcher: $BIN_DIR/$PRODUCT -> $exe"
fi
note "installed Rutile $version. Run: $PRODUCT"
