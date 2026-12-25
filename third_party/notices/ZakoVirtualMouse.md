# Zako Virtual Mouse integration notice

The Windows HID client implementation in `src/platform/windows/virtual_mouse.cpp` is adapted from the Zako Virtual Mouse integration in Apollo, which in turn credits Foundation Sunshine (https://github.com/AlkaidLab/foundation-sunshine). The client-side integration source is distributed under GPL-3.0. This project retains the Zako Virtual Mouse name and the upstream project identity; it is not an official release of Zako Virtual Mouse.

Upstream driver project: https://github.com/AlkaidLab/ZakoVirtualMouse

The separately distributed Zako Virtual Mouse v1.3.2 driver is proprietary binary software. Its upstream license permits redistribution of the unmodified pre-built binary with a host software package. The INF, CAT, CER, and DLL files are downloaded from the upstream release and SHA-256 verified during the Windows AMD64 build. No driver binary, signature, or proprietary notice is modified.

The installer helper nefcon v1.18.74 is distributed under the MIT License; its license is included in the installer.
