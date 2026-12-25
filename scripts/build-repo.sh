#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-$ROOT_DIR/dist}"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

: "${GPG_FINGERPRINT:?GPG_FINGERPRINT must be set}"
: "${GPG_PASSPHRASE:?GPG_PASSPHRASE must be set}"

rm -rf "$OUT_DIR"
mkdir -p \
  "$OUT_DIR/apt/pool/main" \
  "$OUT_DIR/apt/dists/stable/main/binary-amd64" \
  "$OUT_DIR/apt/dists/stable/main/binary-arm64" \
  "$OUT_DIR/rpm/x86_64" \
  "$OUT_DIR/rpm/aarch64"

MAX_RELEASES="$(jq -r '.maxReleasesPerRepo // 5' "$ROOT_DIR/repos.json")"
REPOS="$(jq -r '.repositories[]' "$ROOT_DIR/repos.json")"

AUTH_HEADER=()
if [ -n "${GITHUB_TOKEN:-}" ]; then
  AUTH_HEADER=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

DEB_COUNT=0
RPM_COUNT=0

for REPO in $REPOS; do
  echo "Fetching releases for ${REPO} (up to ${MAX_RELEASES})..."
  RELEASES_JSON="$WORK_DIR/$(echo "$REPO" | tr '/' '_').json"
  curl -fsSL \
    -H "Accept: application/vnd.github+json" \
    "${AUTH_HEADER[@]}" \
    "https://api.github.com/repos/${REPO}/releases?per_page=20" \
    > "$RELEASES_JSON"

  # Select non-draft, non-prerelease releases up to MAX_RELEASES
  URLS=$(jq -r --argjson max "$MAX_RELEASES" '
    [ .[] | select(.draft == false and .prerelease == false) ][0:$max]
    | .[].assets[]
    | select(.name | endswith(".deb") or endswith(".rpm"))
    | "\(.name)\t\(.browser_download_url)"
  ' "$RELEASES_JSON")

  while IFS=$'\t' read -r NAME URL; do
    [ -z "$NAME" ] && continue
    echo "  Downloading ${NAME}..."
    TMP_FILE="$WORK_DIR/$NAME"
    curl -fsSL "${AUTH_HEADER[@]}" -o "$TMP_FILE" "$URL"

    if [ "${SKIP_ATTESTATION_VERIFY:-0}" != "1" ]; then
      echo "  Verifying GitHub SLSA attestation for ${NAME}..."
      gh attestation verify "$TMP_FILE" --repo "$REPO"
    fi

    if [[ "$NAME" == *.deb ]]; then
      PKG_NAME="$(dpkg-deb -f "$TMP_FILE" Package)"
      PREFIX="${PKG_NAME:0:1}"
      DEST_DIR="$OUT_DIR/apt/pool/main/${PREFIX}/${PKG_NAME}"
      mkdir -p "$DEST_DIR"
      cp "$TMP_FILE" "$DEST_DIR/$NAME"
      DEB_COUNT=$((DEB_COUNT + 1))
    elif [[ "$NAME" == *.rpm ]]; then
      if [[ "$NAME" == *arm64*.rpm || "$NAME" == *aarch64*.rpm ]]; then
        cp "$TMP_FILE" "$OUT_DIR/rpm/aarch64/$NAME"
      else
        cp "$TMP_FILE" "$OUT_DIR/rpm/x86_64/$NAME"
      fi
      RPM_COUNT=$((RPM_COUNT + 1))
    fi
  done <<< "$URLS"
done

echo "Collected ${DEB_COUNT} .deb package(s) and ${RPM_COUNT} .rpm package(s)."

# Generate APT metadata
pushd "$OUT_DIR/apt" >/dev/null
for ARCH in amd64 arm64; do
  PKG_DIR="dists/stable/main/binary-${ARCH}"
  dpkg-scanpackages --multiversion --arch "$ARCH" pool/main > "${PKG_DIR}/Packages"
  gzip -9c "${PKG_DIR}/Packages" > "${PKG_DIR}/Packages.gz"
  mkdir -p "${PKG_DIR}/by-hash/SHA256"
  cp "${PKG_DIR}/Packages" "${PKG_DIR}/by-hash/SHA256/$(sha256sum "${PKG_DIR}/Packages" | awk '{print $1}')"
  cp "${PKG_DIR}/Packages.gz" "${PKG_DIR}/by-hash/SHA256/$(sha256sum "${PKG_DIR}/Packages.gz" | awk '{print $1}')"
done

cat > "$WORK_DIR/apt-release.conf" << 'EOF'
APT::FTPArchive::Release {
  Origin "LiteNova Solutions";
  Label "LiteNova Solutions";
  Suite "stable";
  Codename "stable";
  Architectures "amd64 arm64";
  Components "main";
  Acquire-By-Hash "yes";
  Description "Official signed APT repository for LiteNova Solutions Linux packages";
};
EOF

apt-ftparchive -c "$WORK_DIR/apt-release.conf" release dists/stable > dists/stable/Release

gpg --batch --no-tty --yes --pinentry-mode loopback \
  --passphrase-fd 3 \
  --local-user "$GPG_FINGERPRINT" \
  --digest-algo SHA256 \
  -abs -o dists/stable/Release.gpg dists/stable/Release 3<<<"$GPG_PASSPHRASE"

gpg --batch --no-tty --yes --pinentry-mode loopback \
  --passphrase-fd 3 \
  --local-user "$GPG_FINGERPRINT" \
  --digest-algo SHA256 \
  --clearsign -o dists/stable/InRelease dists/stable/Release 3<<<"$GPG_PASSPHRASE"
popd >/dev/null

# Sign individual RPM packages and generate signed RPM metadata
if command -v createrepo_c >/dev/null 2>&1; then
  if [ "$RPM_COUNT" -gt 0 ]; then
    if ! command -v rpmsign >/dev/null 2>&1; then
      echo "rpmsign is required to sign RPM packages (install the rpm package)." >&2
      exit 1
    fi

    PASSPHRASE_FILE="$WORK_DIR/gpg-passphrase"
    (umask 077 && printf '%s' "$GPG_PASSPHRASE" > "$PASSPHRASE_FILE")

    GPG_DIR="${GNUPGHOME:-$HOME/.gnupg}"
    mkdir -p "$GPG_DIR"
    chmod 700 "$GPG_DIR"
    GPG_CONF_BACKUP="$WORK_DIR/gpg.conf.bak"
    if [ -f "$GPG_DIR/gpg.conf" ]; then
      cp "$GPG_DIR/gpg.conf" "$GPG_CONF_BACKUP"
    fi
    cat >> "$GPG_DIR/gpg.conf" << EOF
batch
no-tty
pinentry-mode loopback
passphrase-file ${PASSPHRASE_FILE}
digest-algo SHA256
EOF

    RPM_MACROS_BACKUP="$WORK_DIR/rpmmacros.bak"
    if [ -f "$HOME/.rpmmacros" ]; then
      cp "$HOME/.rpmmacros" "$RPM_MACROS_BACKUP"
    fi
    cat > "$HOME/.rpmmacros" << EOF
%_signature gpg
%_gpg_path ${GPG_DIR}
%_gpg_name ${GPG_FINGERPRINT}
EOF

    RPM_DB_DIR="$WORK_DIR/rpmdb"
    mkdir -p "$RPM_DB_DIR"
    rpm --dbpath "$RPM_DB_DIR" --import "$ROOT_DIR/gpg.asc"

    for ARCH in x86_64 aarch64; do
      for RPM_FILE in "$OUT_DIR/rpm/$ARCH"/*.rpm; do
        [ -e "$RPM_FILE" ] || continue
        echo "Signing $(basename "$RPM_FILE")..."
        rpmsign --addsign "$RPM_FILE"
        rpm --dbpath "$RPM_DB_DIR" --checksig "$RPM_FILE"
      done
    done

    if [ -f "$GPG_CONF_BACKUP" ]; then
      mv "$GPG_CONF_BACKUP" "$GPG_DIR/gpg.conf"
    else
      rm -f "$GPG_DIR/gpg.conf"
    fi
    if [ -f "$RPM_MACROS_BACKUP" ]; then
      mv "$RPM_MACROS_BACKUP" "$HOME/.rpmmacros"
    else
      rm -f "$HOME/.rpmmacros"
    fi
  fi

  for ARCH in x86_64 aarch64; do
    createrepo_c "$OUT_DIR/rpm/$ARCH"
    gpg --batch --no-tty --yes --pinentry-mode loopback \
      --passphrase-fd 3 \
      --local-user "$GPG_FINGERPRINT" \
      --digest-algo SHA256 \
      --detach-sign --armor \
      -o "$OUT_DIR/rpm/$ARCH/repodata/repomd.xml.asc" \
      "$OUT_DIR/rpm/$ARCH/repodata/repomd.xml" 3<<<"$GPG_PASSPHRASE"
  done
fi

# Static site assets, public key, helper scripts, and custom domain CNAME
cp "$ROOT_DIR/gpg.asc" "$OUT_DIR/gpg.asc"
cp "$ROOT_DIR/site/index.html" "$OUT_DIR/index.html"
cp "$ROOT_DIR/site/apt-setup.sh" "$OUT_DIR/apt/setup.sh"
cp "$ROOT_DIR/site/litenova.repo" "$OUT_DIR/rpm/litenova.repo"
chmod 644 "$OUT_DIR/gpg.asc" "$OUT_DIR/index.html" "$OUT_DIR/rpm/litenova.repo"
chmod 755 "$OUT_DIR/apt/setup.sh"
printf 'packages.litenova.solutions\n' > "$OUT_DIR/CNAME"
touch "$OUT_DIR/.nojekyll"

echo "Built signed repository output in $OUT_DIR"
