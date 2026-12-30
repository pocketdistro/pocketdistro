# Pocket Distro privacy policy

Pocket Distro was called LxTerm until November 2026; this policy covers both names.

Pocket Distro does not collect, store or share any personal data by itself. We receive only what you send us: an email, or a report you wrote (below).

- No accounts, no analytics, no advertising, no tracking.
- Linux (Debian, and any other distribution you download) runs entirely on your device, inside the app's own storage. Your files, installed packages and command history stay there; deleting the app deletes them.
- **Network.** The app contacts a server only when you ask it to download a distribution (Settings › Distributions): the official images come from Docker Hub (auth.docker.io, registry-1.docker.io and its download servers), Arch Linux ARM's packages from its mirrors (*.mirror.archlinuxarm.org). Programs you install in the app (Programs) come from their project's own site or GitHub, and the ready-made archives of programs with windows from this project's releases on GitHub. Like any download, those servers see your IP address; nothing else is sent. Programs you run in the terminal connect where you tell them to: for example `apt`, `dnf` or `pacman` download packages from their distribution's mirrors, `ssh` and `curl` reach the hosts you type. Those connections are yours, as on any computer.
- **Microphone.** Only programs you run in Linux record, and only after iOS has asked you: `arecord` and `rec`, which Claude Code uses when you dictate to it. What is recorded goes to that program on your device; the app sends it nowhere, the program may (Claude Code sends it to its own service).
- **Reports you send.** "Report a Problem" opens an email to us with your words, the app's version, the device's model and iOS version, the names of your distributions, the error shown, the app's last events and, after a crash, iOS's report of it. You see all of it and send it yourself, or not. It has nothing from your terminal and none of your files. We use it to fix the problem and to answer you.
- **Purchases.** Pocket Distro Pro and its trial are App Store purchases: Apple handles the payment, and the app asks the App Store on your device whether you own them. We get no name, address or payment details.
- **Servers you start** (for example `python3 -m http.server`) listen on your iPhone; the Servers list and the built-in browser only read which ports are open, on the device.
- **Shortcuts and Siri.** Commands run from the Shortcuts app run on the device, like commands typed in a tab; their output goes only to the shortcut that ran them.
- **Example tools.** The examples for Siri and the Shortcuts app and one saved command ask public services when you run them: wttr.in (weather) and ipinfo.io and ifconfig.me (your public address; the first two guess your place from it), api.frankfurter.app (exchange rates), api.dictionaryapi.dev (the word you look up) and hn.algolia.com (news). They are not run on their own.
- **Names on the network (DNS).** The DNS servers are read from your iPhone's settings so programs in the terminal can look up names. Where the iPhone gives fewer than three, Cloudflare's 1.1.1.1 is added behind them, and with none at all also Google's 8.8.8.8; those then see the names being looked up.

Questions: hello@pocketdistro.com, or open an issue at https://github.com/pocketdistro/pocketdistro/issues

Last updated: 29 December 2026
