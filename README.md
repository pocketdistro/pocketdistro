<p align="center"><img src="docs/icon.png" width="112" alt="Pocket Distro icon"></p>
<h1 align="center">Pocket Distro: real Linux on iPhone</h1>
<p align="center"><b>Eight unmodified Linux distributions on a normal, non-jailbroken iPhone and iPad, from the App Store.</b><br>
Debian 13 comes with the app; Ubuntu, Alpine Linux, Fedora, AlmaLinux, Rocky Linux, openSUSE and Arch Linux ARM are one tap away. Real apt, dnf, zypper, pacman and apk; Python, git, SSH and tmux; more than 30 developer tools, Claude Code and Codex among them, in one tap; web servers started with systemctl; servers that open in a built-in browser; commands from Shortcuts and Siri. The terminal, every distribution and the command-line programs are free, with no ads, and all of the source is here.</p>
<p align="center">
<a href="https://apps.apple.com/app/id6838355342"><img src="docs/app-store-badge.svg" height="48" alt="Download on the App Store"></a>
</p>
<p align="center"><b>Using it already?</b> A <a href="https://apps.apple.com/app/id6838355342?action=write-review">rating on the App Store</a> helps other people find Pocket Distro, and a ⭐ here helps developers find it.</p>
<p align="center">
<a href="https://github.com/pocketdistro/pocketdistro/actions/workflows/ci.yml"><img src="https://github.com/pocketdistro/pocketdistro/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
<img src="https://img.shields.io/badge/license-GPL--3.0--or--later-blue" alt="License: GPL-3.0-or-later">
<img src="https://img.shields.io/badge/iOS-17%2B-black" alt="iOS 17+">
</p>
<p align="center">
<img src="docs/screens/v110-iphone-1.jpg" width="150" alt="A terminal on iPhone and the Desktop on iPad">
<img src="docs/screens/v110-iphone-2.jpg" width="150" alt="A spreadsheet and a web page in windows">
<img src="docs/screens/v110-iphone-4.jpg" width="150" alt="An iPhone on its side with two windows">
<img src="docs/screens/v110-iphone-5.jpg" width="150" alt="Claude Code in the terminal">
<img src="docs/screens/v110-iphone-6.jpg" width="150" alt="The Distributions list">
</p>
<p align="center">
<a href="https://pocketdistro.com"><img src="docs/screens/desktop.jpg" width="640" alt="Pocket Distro Desktop on an iPad: a spreadsheet, a shell, Python and a web page in windows"></a><br>
<sub>Pocket Distro Desktop on an iPad. There is a video on <a href="https://pocketdistro.com">pocketdistro.com</a>.</sub>
</p>

Website: https://pocketdistro.com · Pocket Distro was called **LxTerm** until November 2026.
Status: 1.2.0 is on the App Store. See [`CHANGELOG.md`](CHANGELOG.md).

## Distributions

| Distribution | Package manager | Where it comes from | Checked by |
|---|---|---|---|
| Debian 13 | apt | bundled in the app (`debian:trixie-slim` plus a few packages, installed by apt) | image digests at build time |
| Ubuntu 26.04 LTS | apt | official image `ubuntu:26.04`, downloaded on demand | manifest and layer SHA-256 |
| Alpine Linux | apk | official image `alpine:latest` | manifest and layer SHA-256 |
| Fedora | dnf | official image `fedora:latest` | manifest and layer SHA-256 |
| AlmaLinux 10 | dnf | official image `almalinux:10` | manifest and layer SHA-256 |
| Rocky Linux 10 | dnf | official image `rockylinux/rockylinux:10` | manifest and layer SHA-256 |
| openSUSE Tumbleweed | zypper | official image `opensuse/tumbleweed` | manifest and layer SHA-256 |
| Arch Linux ARM | pacman | its own repositories, package by package, as pacstrap does | repository SHA-256, then pacman's signature checks |

None is modified. Each runs in its own tabs and colours; pick a default, repair, reset or remove any of them in Settings › Distributions.

## What you get

- **A real system:** the distributions' own arm64 programs, their package managers with maintainer scripts and hooks, Python and pip (compiled wheels included), git, ssh, tmux, job control (Ctrl-C, Ctrl-Z, `fg`, `bg`).
- **Programs:** Claude Code, Node.js, Go, Rust, Deno, uv, GitHub CLI, Neovim and more, over 30 command-line tools in one tap, unchanged from their projects' official releases and checked with SHA-256 before they are installed.
- **Desktop:** fifteen Linux programs with windows, LibreOffice Writer, Gnumeric, Thonny, Geany, LibreCAD and FileZilla among them, VS Code (code-server) and a Codex chat in windows you move, resize and put side by side, on the device or on an external monitor. A graphical program you start in a terminal (pygame, Tkinter, Matplotlib) gets a window there by itself, and programs you install with apt appear with their icon; not every one works. In the App Store version the Desktop, saved SSH servers and backups are an optional one-time purchase; their source is here like the rest.
- **Services:** `systemctl start/stop/enable` for programs such as httpd and nginx (a small systemctl of the app's own, no init system); enabled services start again when a tab opens.
- **Servers:** servers you start (`python3 -m http.server`, Flask, Jupyter) are listed with the program that opened them and open in a built-in browser.
- **Shortcuts and Siri:** run a command or a saved command, pass text in, send the output to other apps, run it every day with an automation. Seven ready-made tools: weather where you are, is a site up, your network, exchange rates, a strong password, a word's definition, Hacker News.
- **Files:** `/root/Files` is in the Files app (Locations), shared by every distribution; any file can be opened in Pocket Distro. Linked Folders put a folder from the Files app under `/mnt`, the same files on both sides; files dragged in from other apps are copied where you drop them.
- **Made for the phone:** a key row with Esc, Ctrl, Tab, arrows and F keys, hardware keyboard shortcuts, saved commands, search in the output, two terminals side by side on iPad and in landscape, themes, fonts, light and dark that follow the iPhone if you like; the screen stays on while a command runs.

## Speed

iOS lets no app generate machine code, so every program is interpreted. Four things make the package tools fast anyway; measured on an iPhone with AlmaLinux 10:

| `dnf --version` | Time |
|---|---:|
| interpreter only | 4.2 s |
| + host libc string functions, hardware AES/SHA, DNS fix | 3.8 s |
| + libraries translated ahead of time | 2.0 s |
| + fast start (a saved dnf process) | **0.39 s** |

Details, CI numbers for every workload and how to reproduce them: [`docs/PERFORMANCE.md`](docs/PERFORMANCE.md). How the pieces fit: [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

## How it works

```mermaid
flowchart TD
    subgraph App["Pocket Distro app (SwiftUI)"]
        Tabs["Tabs, key row, themes"]
        Intents["Shortcuts and Siri (App Intents)"]
        Ports["Servers and built-in browser"]
        Files["Files app (File Provider)"]
        Desk["Desktop: windows, VS Code"]
    end
    subgraph Core["core/ (C, in-process)"]
        CPU["AArch64 interpreter, no JIT"]
        AOT["Libraries translated ahead of time (AlmaLinux's dnf stack)"]
        Fast["Fast start: dnf resumes a saved process"]
        Sys["Linux system-call layer: processes, signals, terminals, sockets, files"]
    end
    Roots[("Distribution roots: Debian, Ubuntu, Alpine, Fedora, AlmaLinux, Rocky, openSUSE, Arch Linux ARM")]
    Tabs --> Core
    Intents --> Core
    Core --> Roots
    Ports -. "listening sockets" .-> Core
    Files -. "/root/Files" .-> Roots
    Desk --> Core
```

Pocket Distro brings its own AArch64 interpreter (`core/cpu.c`, `core/simd.c`) and a Linux system-call layer on top of Darwin (`core/proc.c`, `core/tty.c`): `fork` copies the address space, `execve` replaces it in place, and processes, groups, signals, terminals with Linux's line discipline, sockets and files behave as the distributions expect. Every program, from `bash` to `dnf`, is the distribution's own binary, run inside the app's sandbox; the app's own code, including the translated libraries, is fixed at build time.

| Path | What it is |
|---|---|
| `core/` | the interpreter and the Linux layer (`core/UPSTREAM` names the core commit it was copied from) |
| `lxios/LxTerm/` | the iOS app: SwiftUI and SwiftTerm, sessions, distributions (`Distros.swift`, `Pacstrap.swift`), Ports, App Intents, systemctl |
| `lxios/LxTermFiles/` | the File Provider extension (Files app) |
| `lxios/web/`, `lxios/webjs/` | an experiment: the core built for WebAssembly, run in a hidden web view; no longer offered to new users |
| `tools/` | `aotgen.c` and `aot-build.sh`: the ahead-of-time translation, built in CI for the AlmaLinux image the app downloads |
| `scripts/`, `tests/` | building the bundled Debian, screenshots, host tests |

## How it is tested

- **Every change to the core** runs its Linux test suite on arm64: Debian and Alpine checks, real package installs with apt (Debian, Ubuntu), dnf (Fedora, AlmaLinux, Rocky Linux), zypper (openSUSE) and pacman (Arch Linux ARM, bootstrapped from its repositories with signature checks), Jupyter serving a page, dnf's fast start, and a differential test of the interpreter against a reference CPU.
- **The translated libraries** are only shipped when every check command gives the interpreter's output byte for byte (`tools/aot-build.sh`); otherwise the app is built without them.
- **This repository's CI** builds the app and runs it in the iOS simulator; `services.yml` starts httpd and nginx through systemctl.
- **TestFlight** (`testflight.yml`) builds the bundled root on Linux, the translation tables on arm64 Linux, signs on macOS and uploads; releases are tried on a real iPhone through TestFlight first.

## Limits, honestly

- **Speed:** still an interpreter. Shell work, editors, git, package managers and small Python scripts feel fine; heavy computing is several times slower than native. The speed-ups can be turned off in Settings to compare.
- **No init system, no Docker.** Graphical programs open on the Desktop without a GPU. Services run through the app's systemctl; programs that need systemd itself, or kernel features iOS does not give an app (namespaces, cgroups), do not run. MariaDB does not start yet.
- **One core per process:** processes run in parallel, the threads of one process take turns. No GPU.
- **In the background:** iOS suspends apps that are not on screen. On iOS 26 a command that is still working (an install, a download, a build) can carry on, with its progress in the Live Activity; servers keep running only while the app is open.

## Questions

**Can I run Linux on an iPhone without a jailbreak?** Yes: install Pocket Distro from the App Store. No jailbreak, no sideloading, no cloud machine.

**How is it different from iSH and a-Shell?** iSH emulates a 32-bit x86 PC (Alpine); a-Shell offers commands ported to iOS. Pocket Distro runs the distributions' own 64-bit ARM binaries, from their official images and mirrors.

**Can I run Claude Code on an iPhone?** Yes, in the terminal, with your own account: install it from Programs (the box button) or as its own instructions say.

**Can I run LibreOffice or VS Code on an iPhone?** Yes, on the Desktop. They run on the device without a GPU, so large programs take longer to open than on a computer.

**Can I use pip?** Yes: `apt install python3-pip` in Debian (or the distribution's equivalent); pip installs Linux packages from PyPI, including compiled ones such as polars.

## Build

- Host (Linux, arm64): `make build/lxrun`, `sh tests/linux/fetch-alpine.sh ~/alpine`, `build/lxrun -i ~/alpine /bin/sh -l`; checks in `tests/linux/`.
- The app: `xcodegen generate`, then build the `LxTerm` scheme in Xcode (see `.github/workflows/ci.yml` for the exact steps, including the bundled root and the WebAssembly engine).

## Contributing, security, conduct

[`CONTRIBUTING.md`](CONTRIBUTING.md) · [`SECURITY.md`](SECURITY.md) (report vulnerabilities privately) · [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md) · contact: hello@pocketdistro.com

## License

GPL-3.0-or-later (`LICENSE`); contributions are accepted on the terms in `CONTRIBUTING.md` (which also let the official builds ship in the App Store). Third-party notices in `NOTICE.md`. Debian is a registered trademark of Software in the Public Interest, Inc.; AlmaLinux, Fedora, Rocky Linux, Ubuntu, openSUSE, Alpine Linux and Arch Linux are trademarks of their owners. Pocket Distro is not affiliated with or endorsed by any of these projects.

Other apps by the same author: [Tuple](https://heyobi.github.io/pgnotebook/) (PostgreSQL on iPhone).
