# phron-node-registry

Public index and GitHub Release assets for prebuilt **Phron** node binaries (`phron`) on supported platforms. This tree is the catalog plus published archives, not the node source.

## Install

Linux (detects the platform, verifies the archive, seeds Phron’s folders):

```bash
curl -fsSL https://raw.githubusercontent.com/phronexusai/phron-node-registry/main/scripts/install.sh | bash
```

## Index

[`versions.json`](./versions.json) — version list (`os`, `arch`, `filename`, `sha256`).

```
https://raw.githubusercontent.com/phronexusai/phron-node-registry/main/versions.json
```

Releases: https://github.com/phronexusai/phron-node-registry/releases

## Current packages

[`versions.json`](./versions.json) is the source of truth. `install.sh` picks the newest
version listed for your OS and architecture (numeric comparison, any entry order), using
`jq` when present and plain `awk` otherwise (python3 is not needed), and always verifies
the archive's sha256. It prints the version it chose.

## Requirements (Linux)

- x86_64, glibc-based distribution. Alpine / musl is not supported (the installer says so and stops).
- The embedded engine (Lemonade `lemond`) needs **glibc 2.38+** (Ubuntu 24.04+, Debian 13+)
  and `libdrm_amdgpu.so.1` even on CPU-only machines (`sudo apt-get install -y libdrm-amdgpu1`).
  The installer checks the engine with `ldd` and prints the exact packages to install.
- Without systemd (containers, WSL without systemd), `phron enroll` registers the node and
  you keep `phron run --config ~/.local/share/phron/config.toml` running in the foreground.

Manual install from an archive:

```bash
tar -xzf phron-linux-x86_64.tar.gz
./phron --help
```
