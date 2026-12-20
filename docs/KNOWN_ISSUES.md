# Known Issues

| ID | Severity | Area | Description | Status |
|---|---|---|---|---|
| KI-001 | High (test gap) | Installer | A real Debian 13 installation has not been executed: the agent sandbox cannot reach `cdimage.debian.org`/`deb.debian.org`. | Open |
| KI-002 | Medium (test gap) | VM tests | No KVM in the sandbox; QEMU tests use slow TCG emulation. | Open |
