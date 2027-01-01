# Changelog

Pocket Distro was called LxTerm until November 2026. Versions are App Store versions;
builds in between go to TestFlight first.

## Next (in TestFlight)

- Claude Code or Codex was working when the app was ended: its tab offers to go on with the conversation.
- A microphone key beside Paste while Claude Code runs: tap to talk, tap again to send.
- iPhone Duo: windows on the Desktop keep to one side of the fold. Half open like a laptop, the lower half is a trackpad for Linux programs. Lying flat, the terminal uses the whole display.
- Fixed: after moving to a new iPhone, or restoring a backup, scripts in Debian and VS Code said "Permission denied": files had lost their execute permission on the way. The app gives it back, once, and makes SSH keys private again.
- Fixed: LibreOffice closed without a word on a new iPhone if it had been open on the old one.
- A program that did not open shows its last lines.

## 1.2.0

- A graphical program started in a terminal gets a window on the Desktop by itself: pygame, Tkinter, Matplotlib, xterm.
- Programs you install yourself (`apt install kcalc`) appear on the Desktop with their icon. Not every program works; the ones in Programs are tested.
- Arrow keys, Enter, Esc and Space on the screen for games and programs that need them.
- Appearance: follow the iPhone, always light, or always dark.
- Dictation in Claude Code: type `/voice tap`, then tap Space to start talking and Space again to send. `arecord` and `rec` record with the iPhone's microphone, after iOS has asked you.
- Programs with windows open sooner.
- Report a Problem (Settings, and where something went wrong): an email you see before it goes, with the app's version, the device, the error and iOS's crash report. Nothing is sent by itself.
- A download without an internet connection says so. One that ends while the app is closed is kept, and used when you ask for the program again.
- Installing a ready-made program leaves packages alone that `apt upgrade` has already brought to a newer version.
- Claude Code 2.1.358, Codex 0.180.0.
- From [@TheD0ubleC](https://github.com/TheD0ubleC), ten contributions (#7 to #16): a faster interpreter and faster translated code, quicker process starts, file lookups and terminal output, less work in the background, and large folders in the Files app listed page by page. Also stricter checks when archives are unpacked, terminal sessions that end cleanly, and more tests.
- Fixed: `timeout` waited until its command ended.
- Fixed: Claude Code's own port is no longer listed under Servers, and the tabs no longer show through the built-in browser's bar.

## 1.1.0

- **Pocket Distro Desktop (an optional one-time purchase):** Linux programs, VS Code (code-server) and shells in windows, on iPhone, iPad and an external monitor. Everything that was free stays free.
- Fifteen programs with windows, LibreOffice Writer, Gnumeric, Thonny, Geany, LibreCAD and FileZilla among them, ready-made so that they install quickly.
- Codex as a chat, with your own OpenAI account (part of the same purchase).
- Linked Folders: a folder from the Files app inside Linux, the same files on both sides.
- Drag files from other apps into the terminal or the Desktop.
- Selected text stays selected until you copy it.
- A newer Claude Code, and updates for the other programs.
- Fixed: a crash when a tab was closed while a program was still printing; an empty terminal after `clear` following long output.

## 1.0.3 to 1.0.5

- Programs: Claude Code, Node.js, Go, Rust, Deno, uv, GitHub CLI, Neovim and more, over 30 command-line tools in one tap, unchanged from their official releases and checked before install.
- Claude Code starts about twice as fast.
- Downloads and long commands carry on in the background, with progress on the Lock Screen and in the Dynamic Island.
- More Rust and Go programs run, and many smaller fixes for compatibility with Linux.

## 1.0.2

**Faster AlmaLinux** (measured on an iPhone, AlmaLinux 10; details in [`docs/PERFORMANCE.md`](docs/PERFORMANCE.md))
- `dnf --version` 4.2 s → 0.39 s; `dnf makecache` 2 min 22 s → 33.6 s (in TestFlight after 1.0.2: the XML parser translated too).
- Fast start: dnf and yum continue from a process saved after dnf's imports instead of starting Python for every command. The snapshot renews itself when dnf, Python or a library it uses changes (an unrelated install keeps it).
- Libraries translated ahead of time: AlmaLinux's dnf stack (Python, libsolv, rpm, sqlite, OpenSSL and more) runs as code compiled into the app, built in CI for the image the app downloads and shipped only when every check command gives the interpreter's output byte for byte.
- Hardware AES and SHA instructions (they were up to a third of dnf's time), glibc's string functions on the host.
- Settings › Speed-ups turns the translated libraries and the fast start off, to compare.

**Services**
- `systemctl start/stop/restart/enable/status` and `journalctl`, the app's own (no init system): httpd and nginx start, serve and stop; enabled services start again when a tab opens.

**Reliability**
- Settings › Distributions › Repair: a fresh copy of a distribution that keeps `/root` and `/home`.
- DNS: the phone's servers are written again on every start and every new tab; lookups ask for IPv4 and IPv6 in turn (on some networks one of two parallel answers was lost, and every download waited out a timeout).
- Unpacking keeps files' modification times (Python recompiled every module on the first run after an install).
- The screen stays on while a command runs (Settings), so iOS does not pause a long install.
- Tabs show the distribution's name at the prompt in Debian too.

**Name**
- The app is now called Pocket Distro on the home screen, in Shortcuts and Siri, and in the Files app. The App Store listing changes with this release.

## 1.0.1

- Eight distributions: Debian (bundled), Ubuntu, Alpine Linux, Fedora, AlmaLinux, Rocky Linux, openSUSE Tumbleweed and Arch Linux ARM, from their official images and repositories, digests checked.
- Ports: listening servers with the program that opened them, a built-in browser.
- Shortcuts and Siri: run a command or a saved command; seven ready-made tools.
- The Files app: `/root/Files` under Locations, shared by every distribution.
- The accelerated engine (beta) for Debian tabs: the core as WebAssembly in WebKit.

## 1.0

- Debian 13 for arm64 on iPhone and iPad: apt, Python, git, ssh, tmux, job control, a key row for the terminal.
