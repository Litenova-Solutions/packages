# LiteNova Solutions Package Repository

Official GPG-signed APT (Debian, Ubuntu, Kubuntu) and RPM (Fedora, RHEL) package repository hosted at `https://packages.litenova.solutions`.

## Ubuntu, Kubuntu, and Debian (APT)

```bash
curl -fsSL https://packages.litenova.solutions/apt/setup.sh | sudo sh
sudo apt install escmark
```

Manual setup:

```bash
curl -fsSL https://packages.litenova.solutions/gpg.asc \
  | sudo gpg --dearmor -o /usr/share/keyrings/litenova-archive-keyring.gpg

cat << 'EOF' | sudo tee /etc/apt/sources.list.d/litenova.sources
Types: deb
URIs: https://packages.litenova.solutions/apt
Suites: stable
Components: main
Architectures: amd64 arm64
Signed-By: /usr/share/keyrings/litenova-archive-keyring.gpg
EOF

sudo apt update
sudo apt install escmark
```

## Fedora and RHEL (DNF)

```bash
sudo curl -fsSL https://packages.litenova.solutions/rpm/litenova.repo \
  -o /etc/yum.repos.d/litenova.repo
sudo dnf install escmark
```

## Signing and Provenance

- Public key: `https://packages.litenova.solutions/gpg.asc`
- Fingerprint: `89FDE4B9534B37A8D22CBC11774733266CAADEAF`
- Provenance verification: Every `.deb` and `.rpm` downloaded from GitHub Releases is verified with `gh attestation verify` against the source repository before being published.
- Signatures: APT `InRelease`/`Release.gpg` metadata, individual `.rpm` package headers (`gpgcheck=1`), and RPM `repomd.xml.asc` metadata (`repo_gpgcheck=1`) are signed with SHA-256.

## Adding a New LiteNova Product

1. Add the repository slug (for example `Litenova-Solutions/MyTool`) to `repos.json`.
2. Ensure its GitHub Releases attach `.deb` and `.rpm` packages with GitHub build provenance attestations (`actions/attest-build-provenance`).
3. The workflow in `.github/workflows/publish.yml` automatically syncs releases on schedule, manual dispatch, or `repository_dispatch` (`publish-release`).
