#!/usr/bin/env sh
set -eu

KEYRING="/usr/share/keyrings/litenova-archive-keyring.gpg"
SOURCES="/etc/apt/sources.list.d/litenova.sources"

if [ "$(id -u)" -ne 0 ]; then
  echo "Please run this script with sudo: curl -fsSL https://packages.litenova.solutions/apt/setup.sh | sudo sh" >&2
  exit 1
fi

install -d -m 0755 /usr/share/keyrings /etc/apt/sources.list.d
curl -fsSL https://packages.litenova.solutions/gpg.asc | gpg --dearmor --yes -o "$KEYRING"
chmod 0644 "$KEYRING"

ARCH="$(dpkg --print-architecture)"
cat << EOF > "$SOURCES"
Types: deb
URIs: https://packages.litenova.solutions/apt
Suites: stable
Components: main
Architectures: $ARCH
Signed-By: $KEYRING
EOF
chmod 0644 "$SOURCES"

apt-get update
echo "LiteNova Solutions APT repository is configured. Install EscMark with: sudo apt install escmark"
