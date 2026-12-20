# Test Results

Results are labelled by tier (ADR-014): `static`, `unit-mocked`, `container`,
`vm-proxy`, `vm-debian`, `physical`. Only tests that were actually executed
are listed as passed.

## Test environment (agent sandbox, 2026-12-20)

- Ubuntu 24.04 container, Linux 6.18, 4 vCPU, 15 GiB RAM.
- No `/dev/kvm`: QEMU runs with TCG software emulation only.
- PID 1 is not systemd.
- Egress allow-list: Docker Hub and Ubuntu archives reachable;
  `deb.debian.org` and `cdimage.debian.org` blocked (no Debian ISO, no Debian
  package installs inside containers).
- Tools: shellcheck 0.9.0, bats 1.10.0, Python 3.13, pytest 9, ruff, black,
  QEMU 8.2, OVMF 2024.02, xorriso 1.5.6, Docker 29.

## Results

_No results recorded yet._
