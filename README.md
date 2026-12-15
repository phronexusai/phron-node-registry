# phron-node-registry

Public index and GitHub Release assets for prebuilt **Phron** node binaries (`phron`) on supported platforms. This tree is the catalog plus published archives, not the node source.

## Install

Run without sudo on Linux:

```bash
curl --proto '=https' --proto-redir '=https' -fsSL https://raw.githubusercontent.com/phronexusai/phron-node-registry/main/scripts/install.sh | bash
```

Enter your Nexus HTTPS address and the registration code from **Nodes → New node**. The installer then lets you choose **Your account** (recommended) or **This machine**, select model storage, and confirm. Confirmed choices remain visible in the terminal. Administrator access is requested only for a system service.

For automation, pass `--url`, `--code`, and `--mode user|system` (for a piped command, use `| bash -s --` followed by these flags). The hidden registration-code prompt avoids terminal echo and shell history. Codes are passed to the Nexus installer as command-line arguments and may briefly appear in process listings; run on a trusted machine. Use `--models-dir` for external model storage. For a self-signed Nexus CA, pass `--ca-sha256` with the 64-character SHA-256 fingerprint provided by your Nexus administrator through a trusted channel.

An older Nexus installer without service-mode selection is rejected; update Nexus before retrying.

To download binaries without registration or service setup:

```bash
curl --proto '=https' --proto-redir '=https' -fsSL https://raw.githubusercontent.com/phronexusai/phron-node-registry/main/scripts/install.sh | bash -s -- --download-only
```

Use `--download-only --version <version>` to select a particular release.

## Index

[`versions.json`](./versions.json) — version list (`os`, `arch`, `filename`, `sha256`).

```
https://raw.githubusercontent.com/phronexusai/phron-node-registry/main/versions.json
```

Releases: https://github.com/phronexusai/phron-node-registry/releases

## Current packages

[`versions.json`](./versions.json) is the source of truth. In download-only mode, `install.sh` picks the newest
version listed for your OS and architecture (numeric comparison, any entry order), using
`jq` when present and plain `awk` otherwise (python3 is not needed), and always verifies
the archive's sha256. It prints the version it chose.

## Requirements (Linux)

- x86_64, glibc-based distribution. Alpine / musl is not supported (the installer says so and stops).
- The embedded engine (Lemonade `lemond`) needs **glibc 2.38+** (Ubuntu 24.04+, Debian 13+)
  and `libdrm_amdgpu.so.1` even on CPU-only machines (`sudo apt-get install -y libdrm-amdgpu1`).
  The installer checks the engine with `ldd` and prints the exact packages to install.
- Interactive service setup requires Bash, curl, and systemd. Your Nexus server supplies the enrollment installer and release selection.
- Without systemd (containers, WSL without systemd), use `--download-only`, then `phron enroll` to register the node and
  you keep `phron run --config ~/.local/share/phron/config.toml` running in the foreground.

Manual install from an archive:

```bash
tar -xzf phron-linux-x86_64.tar.gz
./phron --help
```
