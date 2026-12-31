import CryptoKit
import Foundation

/// The distributions a tab can run. Debian comes with the app; the others are each
/// project's official arm64 image, downloaded when chosen in Settings › Distributions:
/// from Docker Hub's registry, where the image manifest and every layer are
/// content-addressed and each is checked against its SHA-256 digest before it is used.
struct Distro: Identifiable, Hashable {
    let id: String
    let name: String
    let detail: String          // version and package manager, shown in Settings
    let repo: String            // registry repository ("library/ubuntu"); "" for the bundled one
    let tag: String
    let megabytes: Int          // about how much is downloaded

    static let debian = Distro(id: "debian", name: "Debian", detail: "13 · apt", repo: "", tag: "", megabytes: 0)
    static let all: [Distro] = [
        debian,
        Distro(id: "ubuntu", name: "Ubuntu", detail: "26.04 LTS · apt", repo: "library/ubuntu", tag: "26.04", megabytes: 40),
        Distro(id: "alpine", name: "Alpine Linux", detail: "apk", repo: "library/alpine", tag: "latest", megabytes: 4),
        Distro(id: "fedora", name: "Fedora", detail: "dnf", repo: "library/fedora", tag: "latest", megabytes: 65),
        Distro(id: "almalinux", name: "AlmaLinux", detail: "10 · dnf", repo: "library/almalinux", tag: "10", megabytes: 64),
        Distro(id: "rocky", name: "Rocky Linux", detail: "10 · dnf", repo: "rockylinux/rockylinux", tag: "10", megabytes: 66),
        Distro(id: "opensuse", name: "openSUSE Tumbleweed", detail: "zypper", repo: "opensuse/tumbleweed", tag: "latest", megabytes: 38),
        Distro(id: "arch", name: "Arch Linux ARM", detail: "pacman", repo: "archlinuxarm", tag: "", megabytes: 110),
    ]

    static let repairExplanation = String(localized: "A fresh copy of the system is installed and checked. Your files in /root and /home are kept; packages you installed and changes elsewhere are not. Its tabs are closed.")

    static func named(_ id: String?) -> Distro { all.first { $0.id == id } ?? debian }

    var builtIn: Bool { repo.isEmpty }
    static let dir = Store.support.appendingPathComponent("distros", isDirectory: true)
    var root: URL { builtIn ? Store.rootDir : Distro.dir.appendingPathComponent(id, isDirectory: true) }
    private var okFile: URL { root.appendingPathComponent(".lxterm-ok") }
    var installed: Bool { FileManager.default.fileExists(atPath: okFile.path) }

    static var installed: [Distro] { all.filter(\.installed) }

    /// Debian deleted by the user: not unpacked again at launch.
    static var debianRemoved: Bool {
        get { UserDefaults.standard.bool(forKey: "debianRemoved") }
        set { UserDefaults.standard.set(newValue, forKey: "debianRemoved") }
    }

    func remove() {
        if builtIn { Distro.debianRemoved = true }
        for u in [root, tmpRoot, aside("old"), aside("gone")] { Distro.discard(u) }
    }

    /// Deleted: out of the way at once, its many files in the background (or at the next start).
    static func discard(_ u: URL) {
        let fm = FileManager.default
        guard (try? fm.attributesOfItem(atPath: u.path)) != nil else { return }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let t = dir.appendingPathComponent(trash + UUID().uuidString, isDirectory: true)
        do { try fm.moveItem(at: u, to: t) } catch { try? fm.removeItem(at: u); return }
        bin.async { try? fm.removeItem(at: t) }
    }
    private static let trash = ".trash-"
    private static let bin = DispatchQueue(label: "pocketdistro.bin", qos: .utility)
    /// Waits until what was deleted has given its room back (not on the main thread).
    static func binEmptied() { bin.sync(flags: []) {} }

    /// The copy that was replaced: "old" while its /root and /home are still to be moved over
    /// (Repair), "gone" when it only has to be deleted.
    private func aside(_ what: String) -> URL { tmpRoot.deletingLastPathComponent().appendingPathComponent(".\(id)-\(what)", isDirectory: true) }

    /// A Repair that was cut off (the app ended in the middle): finished, before anything uses the
    /// distribution. The person's files are in one of the two copies all the time.
    func finishRepair() {
        let fm = FileManager.default, old = aside("old")
        if fm.fileExists(atPath: old.path) {
            if !fm.fileExists(atPath: root.path) { try? fm.moveItem(at: old, to: root) }
            else if Distro.moveUserFiles(from: old, to: root) { try? fm.moveItem(at: old, to: aside("gone")) }
        }
        let gone = aside("gone")
        if fm.fileExists(atPath: gone.path) { DispatchQueue.global(qos: .utility).async { try? fm.removeItem(at: gone) } }
    }

    /// Before anything looks at what is installed: a Repair that ended between its two moves
    /// left no distribution at its place, only the old one beside it.
    static func finishRepairs() {
        for d in all { d.finishRepair() }
        let left = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix(trash) }
        if !left.isEmpty { bin.async { for n in left { try? FileManager.default.removeItem(at: dir.appendingPathComponent(n)) } } }
    }

    /// Where a new copy is put together before it replaces `root` (a half-done download never
    /// becomes the distribution).
    private var tmpRoot: URL {
        (builtIn ? Store.rootDir.deletingLastPathComponent() : Distro.dir).appendingPathComponent(".\(id)-new", isDirectory: true)
    }

    /// The distribution a new tab runs (Settings › Default distribution), if it is installed.
    static var preferred: Distro? {
        let d = named(UserDefaults.standard.string(forKey: "defaultDistro"))
        return d.installed ? d : installed.first
    }

    /// Bytes used on this iPhone (slow for big trees: call off the main thread). Hard links
    /// (Ubuntu's coreutils are one program under a hundred names) count once.
    func diskUsage() -> Int64 {
        let path = root.path
        guard let e = FileManager.default.enumerator(atPath: path) else { return 0 }
        var n: Int64 = 0
        var seen = Set<UInt64>()
        while !Task.isCancelled, let rel = e.nextObject() as? String {
            var st = stat()
            guard lstat(path + "/" + rel, &st) == 0 else { continue }
            if st.st_nlink > 1, !seen.insert(UInt64(st.st_ino)).inserted { continue }
            n += Int64(st.st_blocks) * 512
        }
        return n
    }

    enum Failure: LocalizedError {
        case http(Int, String), noArm64, digest(String), format(String), unpack(String), noStart
        var errorDescription: String? {
            switch self {
            case .http(let c, let what): return String(localized: "The download failed (HTTP \(c), \(what)).")
            case .noArm64: return String(localized: "The image has no arm64 version.")
            case .digest(let what): return String(localized: "The checksum of \(what) does not match: the download was not used.")
            case .format(let t): return String(localized: "Unsupported image format: \(t)")
            case .unpack(let e): return String(localized: "Could not unpack: \(e)")
            case .noStart: return String(localized: "The new copy's shell did not start, so it was not used.")
            }
        }
    }

    /// Downloads, verifies and unpacks the image, checks that its shell starts, then puts it
    /// in place of `root`. keepUserFiles (Repair): /root and /home of the copy it replaces are
    /// moved into the new one. progress: 0...1.
    func install(keepUserFiles: Bool = false, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let tmpRoot = tmpRoot
        let bg = await BackgroundTime("distribution")
        defer { Task { @MainActor in bg.end() } }
        finishRepair()
        try? fm.removeItem(at: tmpRoot)
        try fm.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpRoot) }
        let image: String
        if builtIn {                                               // Debian again, from the app
            guard let tarball = Bundle.main.path(forResource: "rootfs-debian", ofType: "tar.gz") else { throw Failure.unpack("rootfs-debian.tar.gz") }
            if let err = Archives.untar(tarball, tmpRoot.path, { progress(0.95 * $0) }) { throw Failure.unpack(err) }
            image = "debian (included in the app)\n"
        } else if repo == "archlinuxarm" {                          // its own repositories (Pacstrap.swift)
            try await Pacstrap.install(into: tmpRoot, progress: progress)
            image = "archlinuxarm (packages from its repositories)\n"
        } else {
            let reg = Registry(repo: repo)
            defer { reg.close() }
            try await reg.login()
            let manifest = try await reg.arm64Manifest(tag: tag)
            let total = max(1, manifest.layers.reduce(0) { $0 + $1.size })
            try ProgramInstaller.needSpace(4 * total)
            var done: Int64 = 0
            for (index, layer) in manifest.layers.enumerated() {
                guard layer.mediaType.hasSuffix("gzip") else { throw Failure.format(layer.mediaType) }
                let base = done
                let file = try await reg.blob(layer.digest) { got in progress(0.95 * (Double(base) + 0.7 * Double(got)) / Double(total)) }
                defer { try? fm.removeItem(at: file) }
                guard try Distro.sha256(file) == layer.digest else { throw Failure.digest(String(layer.digest.prefix(19))) }
                let error = Archives.layer(file.path, tmpRoot.path, hasLower: index > 0) { f in
                    progress(0.95 * (Double(base) + (0.7 + 0.3 * f) * Double(layer.size)) / Double(total))
                }
                if let error { throw Failure.unpack(error) }
                done += layer.size
            }
            image = "\(repo):\(tag) \(manifest.digest)\n"
        }
        try Task.checkCancellation()
        progress(0.95)
        lx_engine_prepare_root(tmpRoot.path)
        Distro.installServiceTools(tmpRoot)
        guard await Distro.shellStarts(in: tmpRoot) else { throw Failure.noStart }
        try Task.checkCancellation()
        // Complete before it takes the old one's place, and nothing of the old one is deleted before
        // that; from here on it is not stopped (finishRepair goes on if the app ends).
        try Data(image.utf8).write(to: tmpRoot.appendingPathComponent(".lxterm-image"))
        try Data().write(to: tmpRoot.appendingPathComponent(".lxterm-ok"), options: .atomic)
        let old = aside(keepUserFiles ? "old" : "gone")
        try? fm.removeItem(at: aside("gone"))
        if fm.fileExists(atPath: root.path) { try fm.moveItem(at: root, to: old) }
        do { try fm.moveItem(at: tmpRoot, to: root) } catch { try? fm.moveItem(at: old, to: root); throw error }
        finishRepair()
        lx_engine_prepare_root(root.path)
        if keepUserFiles, fm.fileExists(atPath: old.path) { throw Failure.unpack(String(localized: "Your files could not be moved into the new copy. They are kept; start Pocket Distro again to finish.")) }
        if builtIn { Distro.debianRemoved = false }
        progress(1)
    }

    /// Whether a login shell in `root` starts and runs a command (a copy is only used if so,
    /// and a tab that cannot start offers Repair).
    static func shellStarts(in root: URL) async -> Bool {
        guard let out = try? await Headless.run("echo lxterm-shell-ok", root: root.path, seconds: 90) else { return false }
        return out.contains("lxterm-shell-ok")
    }

    /// LxTerm's systemctl and journalctl (systemctl.sh: the services packages install, run
    /// without systemd) in /usr/local/bin, first in a tab's PATH, and the hook that starts
    /// enabled services when a tab opens. Written when missing or changed; the
    /// distribution's own files are left as they are.
    static func installServiceTools(_ root: URL) {
        guard let src = Bundle.main.url(forResource: "systemctl", withExtension: "sh"), let data = try? Data(contentsOf: src) else { return }
        let fm = FileManager.default
        let bin = root.appendingPathComponent("usr/local/bin", isDirectory: true)
        try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let tool = bin.appendingPathComponent("systemctl")
        if (try? Data(contentsOf: tool)) != data {
            try? fm.removeItem(at: tool)
            fm.createFile(atPath: tool.path, contents: data, attributes: [.posixPermissions: 0o755])
        }
        let journal = bin.appendingPathComponent("journalctl")
        if (try? fm.destinationOfSymbolicLink(atPath: journal.path)) != "systemctl" {
            try? fm.removeItem(at: journal)
            try? fm.createSymbolicLink(atPath: journal.path, withDestinationPath: "systemctl")
        }
        // notify (an iPhone notification), pbcopy (the iPhone's clipboard): through the terminal,
        // so they work over ssh too; a program of the same name the person put there stays
        var helpers: [(String, String)] = [
            ("notify", "#!/bin/sh\n# Pocket Distro: an iPhone notification when the app is in the background. notify \"build done\"\n"
                + "msg=\"${*:-Done}\"\nprintf '\\033]9;%s\\007' \"$msg\" > /dev/tty 2>/dev/null || printf '\\033]9;%s\\007' \"$msg\"\n"),
            ("pbcopy", "#!/bin/sh\n# Pocket Distro: standard input to the iPhone's clipboard. echo hi | pbcopy\n"
                + "d=$(base64 | tr -d '\\n')\nprintf '\\033]52;c;%s\\007' \"$d\" > /dev/tty 2>/dev/null || printf '\\033]52;c;%s\\007' \"$d\"\n"),
            ("pbpaste", "#!/bin/sh\n# Pocket Distro: the iPhone's clipboard to standard output. pbpaste > notes.txt\n"
                + "[ -t 0 ] || exec < /dev/tty\nold=$(stty -g 2>/dev/null); stty -echo -icanon min 1 2>/dev/null\n"   // (-icanon: a line may be longer than 4 KB)
                + ": > /tmp/.lxterm-asks\nprintf '\\033]777;pbpaste\\007' > /dev/tty\nIFS= read -r line\n{ [ -n \"$old\" ] && stty \"$old\" 2>/dev/null; } || stty echo 2>/dev/null\n"
                + "printf '%s' \"$line\" | base64 -d\n"),
            ("xdg-open", "#!/bin/sh\n# Pocket Distro: a link opened on the iPhone (a server in Linux in the app, anything else in Safari)\n"
                + "case \"$1\" in http://*|https://*) : > /tmp/.lxterm-asks; printf '\\033]777;open;%s\\007' \"$1\" > /dev/tty 2>/dev/null || printf '\\033]777;open;%s\\007' \"$1\" ;;\n"
                + "*) echo \"Pocket Distro opens web links (http, https): $1\" >&2; exit 1 ;; esac\n"),
        ]
        // The iPhone's microphone (Microphone.swift), under the names programs look for: ALSA's arecord and
        // SoX's rec, 16-bit samples. Claude Code's voice dictation records with arecord.
        let mic = """
            #!/bin/sh
            # Pocket Distro: records with the iPhone's microphone, 16-bit. arecord -r 16000 -c 1 [-t raw|wav] [-d seconds] [file]
            r=16000; c=1; t=; d=0; out=-; me=${0##*/}
            while [ $# -gt 0 ]; do
                case $1 in
                    -l|-L|--list-devices|--list-pcms) echo "card 0: iPhone [iPhone microphone], device 0: Pocket Distro"; exit 0 ;;
                    --version) echo "$me: Pocket Distro"; exit 0 ;;
                    -r|--rate) r=$2; shift ;;  --rate=*) r=${1#*=} ;;
                    -c|--channels) c=$2; shift ;;  --channels=*) c=${1#*=} ;;
                    -t|--file-type) t=$2; shift ;;  --file-type=*) t=${1#*=} ;;
                    -d|--duration) [ $me = rec ] || { d=$2; shift; } ;;  --duration=*) d=${1#*=} ;;
                    -f|--format|-b|-e|-D|--device|--buffer|--buffer-size|--period-size|-B|-F) shift ;;
                    silence|trim) break ;;
                    -) out=- ;;  -*) ;;  *) out=$1 ;;
                esac
                shift
            done
            [ "$out" = - ] || exec > "$out" || exit 1
            f=/tmp/.pocket-mic-$$
            trap 'rm -f $f $f.on $f.no' EXIT; trap 'exit 0' INT TERM HUP PIPE
            rm -f $f.no; : > $f; : > $f.on; exec 3< $f; : > /tmp/.lxterm-asks
            { printf '\\033]777;mic;%s;%s;%s\\007' "$f" "$r" "$c" > /dev/tty; } 2> /dev/null || { echo "$me: the microphone needs a terminal of Pocket Distro" >&2; exit 1; }
            le() { v=$1; k=$2; while [ $k -gt 0 ]; do printf "\\\\$(printf %03o $((v & 255)))"; v=$((v >> 8)); k=$((k - 1)); done; }
            if [ "${t:-wav}" = wav ]; then            # (as arecord into a pipe: a length that is not known yet)
                printf RIFF; le 2147483684 4; printf 'WAVEfmt '; le 16 4; le 1 2; le $c 2; le $r 4; le $((r * c * 2)) 4; le $((c * 2)) 2; le 16 2; printf data; le 2147483648 4
            fi
            end=$(($(date +%s) + d))
            while [ -e $f ]; do
                cat <&3 || exit 0
                [ -e $f.no ] && { cat $f.no >&2; exit 1; }
                [ "$d" -gt 0 ] && [ $(date +%s) -ge $end ] && exit 0
                : > $f.on; sleep 0.1
            done

            """
        helpers += [("arecord", mic), ("rec", mic)]
        // (up to 1.1.0 these names said that graphical programs open from Programs only: every program
        // finds a display now, and one that is not installed says so itself)
        for name in ["firefox", "firefox-esr", "chromium", "chromium-browser", "google-chrome", "gimp", "libreoffice", "thunderbird"] {
            let f = bin.appendingPathComponent(name)
            if let old = try? String(contentsOf: f, encoding: .utf8), old.contains("# Pocket Distro: graphical programs need a display server") { try? fm.removeItem(at: f) }
        }
        // Linux programs with windows (Desktop, Programs): a display of their own (TigerVNC),
        // JWM keeping them full size, noVNC (websockify) for the window's page. Installed once.
        helpers.append(("pocket-x", """
            #!/bin/sh
            # Pocket Distro: a Linux program with a window, shown as a window on the Desktop.
            # pocket-x PORT 'packages' command [arguments]
            port=$1; pk=$2; shift 2
            n=$((port - 7000))
            base="tigervnc-standalone-server x11-utils jwm fonts-dejavu-core"
            [ -f /usr/share/novnc/vnc.html ] && [ -x /usr/bin/websockify ] || base="$base novnc python3-websockify"
            step=/tmp/pocket-x-$n.step                # (the window reads it: installing, starting, failed, ended)
            echo starting > $step
            # Settings > Appearance: dark programs in the dark (GTK's own dark look)
            if [ -z "$GTK_THEME" ] && grep -qs dark /var/lib/pocketdistro/appearance; then export GTK_THEME=Adwaita:dark ADW_DEBUG_COLOR_SCHEME=prefer-dark; fi
            # (their lists, not dpkg -s: seven programs started one after another at every opening)
            look() { missing=""; for p in $base $pk; do [ -e "/var/lib/dpkg/info/$p.list" ] || [ -e "/var/lib/dpkg/info/$p:arm64.list" ] || missing="$missing $p"; done; }
            look
            if [ -n "$missing" ]; then
                echo installing > $step
                DEBIAN_FRONTEND=noninteractive dpkg --configure -a   # (an install that was cut off: apt refuses to work until this is done)
                look
            fi
            if [ -n "$missing" ]; then
                echo "Installing$missing (the first time only; a few minutes)…"
                apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $missing || { echo "It could not be installed."; echo failed > $step; exit 1; }
                apt-get clean
            fi
            echo starting > $step
            todo=/var/lib/pocketdistro/post-needed
            if [ -f $todo ] || [ -f $todo.now ]; then   # ready-made archives just unpacked: the caches they share (.now: until done, even if cut off)
                [ -f $todo ] && mv -f $todo $todo.now
                ldconfig 2> /dev/null
                [ -d /usr/share/glib-2.0/schemas ] && glib-compile-schemas /usr/share/glib-2.0/schemas 2> /dev/null
                [ -d /usr/share/icons/hicolor ] && gtk-update-icon-cache -q -f /usr/share/icons/hicolor 2> /dev/null
                rm -f $todo.now
            fi
            rc=/root/.config/pocket-x/jwmrc
            mkdir -p /root/.config/pocket-x
            grep -qs F4 $rc || printf '%s\\n' '<?xml version="1.0"?><JWM><Group><Option>maximized</Option><Option>notitle</Option><Option>noborder</Option></Group><Tray autohide="invisible" height="1"/><Desktops width="1" height="1"/><FocusModel>click</FocusModel><Key mask="A" key="F4">close</Key></JWM>' > $rc
            lo=/root/.config/libreoffice/4/user/registrymodifications.xcu   # LibreOffice: no welcome and tip windows (wider than a phone)
            case "$1" in *libreoffice*) [ -f $lo ] || { mkdir -p "${lo%/*}"; printf '%s\\n' '<?xml version="1.0" encoding="UTF-8"?>' '<oor:items xmlns:oor="http://openoffice.org/2001/registry" xmlns:xs="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">' '<item oor:path="/org.openoffice.Office.Common/Misc"><prop oor:name="FirstRun" oor:op="fuse"><value>false</value></prop></item>' '<item oor:path="/org.openoffice.Office.Common/Misc"><prop oor:name="ShowTipOfTheDay" oor:op="fuse"><value>false</value></prop></item>' '<item oor:path="/org.openoffice.Setup/Product"><prop oor:name="ooSetupLastVersion" oor:op="fuse"><value>99.0</value></prop></item>' '</oor:items>' > $lo; };; esac
            if [ -S /tmp/.X11-unix/X$n ] && xdpyinfo -display :$n > /dev/null 2>&1; then
                export DISPLAY=:$n NO_AT_BRIDGE=1 GSK_RENDERER=cairo   # (GTK 4 drew with OpenGL in software: GHex took a minute to open and never rested)
                exec "$@"
            fi
            rm -f /tmp/.X$n-lock /tmp/.X11-unix/X$n
            size=$(cat /tmp/pocket-x-$n.size 2> /dev/null)   # (the window's)
            Xtigervnc :$n -geometry ${size:-1024x768} -depth 24 -SecurityTypes None -localhost yes -rfbport $((5900 + n)) -AlwaysShared > /tmp/pocket-x-$n.log 2>&1 &
            x=$!
            websockify --web /usr/share/novnc $port localhost:$((5900 + n)) > /dev/null 2>&1 &   # (Python: it starts while the display does)
            s=$!
            i=0; while [ ! -S /tmp/.X11-unix/X$n ] && [ $i -lt 600 ]; do sleep 0.05; i=$((i + 1)); done
            export DISPLAY=:$n NO_AT_BRIDGE=1 GSK_RENDERER=cairo
            jwm -f $rc > /dev/null 2>&1 &
            w=$!
            echo "$1 is on display :$n. Close its window, or press Ctrl-C here, to stop it."
            "$@"
            r=$?
            [ $r = 0 ] || echo "$1 ended with code $r."
            echo ended > $step
            kill $s $w $x 2> /dev/null
            rm -f /tmp/.X$n-lock /tmp/.X11-unix/X$n

            """))
        // On the display of a tab's programs (LinuxPrograms.swift) and of those the person installed: it
        // ends when nobody has a window there any more, and says how large the window must be.
        helpers.append(("pocket-x-screen", """
            #!/bin/bash
            # Pocket Distro: keeps a display while programs use it, and starts one there. pocket-x-screen [command [arguments]]
            n=${DISPLAY#:}; out=/tmp/pocket-x-$n.window; step=/tmp/pocket-x-$n.step
            rm -f $out; child=; seen=; open=; least='minimum size: ([0-9]+) by ([0-9]+)'
            if [ $# -gt 0 ]; then "$@" & child=$!; fi
            # (JWM makes the list; xprop -spy started before that never tells of it)
            for i in {1..50}; do case $(xprop -root _NET_CLIENT_LIST 2> /dev/null) in *"window id"*) break ;; esac; sleep 0.2; done
            exec 3< <(exec xprop -root -spy _NET_CLIENT_LIST 2> /dev/null)
            using() {   # (a program has windows here, shown or not, besides JWM's; or the one started here runs)
                [ -n "$child" ] && kill -0 $child 2> /dev/null && return 0
                local l own= all=
                while read -r l; do
                    [[ $l =~ ^0x([0-9a-f]+) ]] || continue
                    if [[ $l == *'"JWM"'* ]]; then own=$((16#${BASH_REMATCH[1]} >> 21)); else all="$all $((16#${BASH_REMATCH[1]} >> 21))"; fi
                done <<< "$(xwininfo -root -children 2> /dev/null)"
                for l in $all; do [ "$l" != "$own" ] && return 0; done
                return 1
            }
            size() {    # (the smallest its main window can be)
                local id w=0 h=0 t
                for id in ${1//,/ }; do
                    case $id in 0x*) ;; *) continue ;; esac
                    t=$(xprop -id $id WM_TRANSIENT_FOR WM_NORMAL_HINTS 2> /dev/null)
                    [[ $t == *"window id"* ]] && continue
                    if [[ $t =~ $least ]]; then
                        [ ${BASH_REMATCH[1]} -gt $w ] && w=${BASH_REMATCH[1]}
                        [ ${BASH_REMATCH[2]} -gt $h ] && h=${BASH_REMATCH[2]}
                    fi
                done
                echo ${w}x$h > $out.new && mv -f $out.new $out
            }
            heard() { case $1 in *0x*) open=1; seen=1; size "${1#*#}"; echo open > $step ;; *) [ -n "$open" ] && since=$SECONDS; open= ;; esac; }
            since=$SECONDS
            while :; do
                [ -n "$open" ] && t=30 || t=1
                read -r -t $t -u 3 line; rc=$?
                if [ $rc = 0 ]; then heard "$line"; continue; fi
                [ $rc -gt 128 ] || break                  # (the display is gone)
                heard "$(xprop -root _NET_CLIENT_LIST 2> /dev/null)"
                [ -n "$open" ] && continue
                if using; then [ -n "$seen" ] && most=60 || most=600
                elif [ -n "$seen" ]; then most=1
                else most=90; fi                          # (Matplotlib asks for a display, builds its font list, then opens)
                [ $((SECONDS - since)) -ge $most ] && break
            done
            [ -n "$child" ] && kill $child 2> /dev/null
            rm -f $out
            exit 0

            """))
        helpers += [("sensible-browser", "#!/bin/sh\n# Pocket Distro: links to the iPhone\nexec /usr/local/bin/xdg-open \"$@\"\n"),
                    ("www-browser", "#!/bin/sh\n# Pocket Distro: links to the iPhone\nexec /usr/local/bin/xdg-open \"$@\"\n")]
        for (name, text) in helpers {
            let f = bin.appendingPathComponent(name)
            let kind = (try? fm.attributesOfItem(atPath: f.path))?[.type] as? FileAttributeType   // (nil: nothing there; a link is a link)
            let old = kind == .typeRegular ? (try? String(contentsOf: f, encoding: .utf8)) : nil
            if kind == nil || (old.map { $0 != text && $0.contains("# Pocket Distro:") } ?? false) {
                try? fm.removeItem(at: f)
                fm.createFile(atPath: f.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o755])
            }
        }
        let profile = root.appendingPathComponent("etc/profile.d", isDirectory: true)
        try? fm.createDirectory(at: profile, withIntermediateDirectories: true)
        let hook = profile.appendingPathComponent("lxterm-services.sh")
        let text = "# Pocket Distro: services enabled with systemctl start again when a tab opens (/usr/local/bin/systemctl)\n"
            + "[ -z \"$LXTERM_SERVICE\" ] && [ -d /etc/lxterm/autostart ] && [ -x /usr/local/bin/systemctl ] && (/usr/local/bin/systemctl --lxterm-autostart >/dev/null 2>&1 &)\n"
        if (try? String(contentsOf: hook, encoding: .utf8)) != text { try? Data(text.utf8).write(to: hook) }
        // ~/.local/bin first in PATH even before it exists: `claude install` (Claude Code),
        // `pip install --user` and `npm` put programs there, and Debian's ~/.profile adds it
        // only if it already existed when the tab opened ("claude: command not found").
        let pathHook = profile.appendingPathComponent("pocketdistro-path.sh")
        let pathText = "# Pocket Distro: programs installed for this user (claude install, pip --user) are found at once\n"
            + "case \":$PATH:\" in *\":$HOME/.local/bin:\"*) ;; *) PATH=\"$HOME/.local/bin:$PATH\"; export PATH ;; esac\n"
            + "[ -n \"$BROWSER\" ] || export BROWSER=/usr/local/bin/xdg-open\n"
            + "# programs with windows (DISPLAY is a window on the Desktop): no sound device, drawing without a graphics chip\n"
            + "[ -n \"$DISPLAY\" ] && export SDL_AUDIODRIVER=${SDL_AUDIODRIVER:-dummy} NO_AT_BRIDGE=1 GSK_RENDERER=${GSK_RENDERER:-cairo}\n"
            + "[ -n \"$DISPLAY\" ] && [ -z \"$GTK_THEME\" ] && grep -qs dark /var/lib/pocketdistro/appearance && export GTK_THEME=Adwaita:dark ADW_DEBUG_COLOR_SCHEME=prefer-dark\n"
            + "# opencode's background server starts too slowly here for its interface: its own server instead\n"
            + "opencode() { case \"$1\" in \"\"|-c|--continue|-s|--session|-p|--prompt|--auto|.|/*|./*) command opencode --standalone \"$@\" ;; *) command opencode \"$@\" ;; esac; }\n"
        if (try? String(contentsOf: pathHook, encoding: .utf8)) != pathText { try? Data(pathText.utf8).write(to: pathHook) }
        nameInHosts(root)
        installFastStart(root)
        renameLeftovers(root)
        aptCache(root)
        tmpModes(root)
    }

    /// /tmp and /var/tmp are 1777 (anyone writes, only owners delete). The bundled Debian
    /// root was packed from a non-root unpack that left them 755.
    static func tmpModes(_ root: URL) {
        let fm = FileManager.default
        for dir in ["tmp", "var/tmp"] {
            let path = root.appendingPathComponent(dir).path
            guard let mode = (try? fm.attributesOfItem(atPath: path))?[.posixPermissions] as? Int, mode & 0o1777 != 0o1777 else { continue }
            try? fm.setAttributes([.posixPermissions: 0o1777], ofItemAtPath: path)
        }
    }

    /// Debian's and Ubuntu's Docker images ship apt.conf.d/docker-clean, which turns apt's
    /// package cache (pkgcache.bin) off and deletes it after every dpkg run: right for a
    /// throwaway container, but here every apt command then parsed all package lists again
    /// (about 20 s each on an iPhone). It is set aside (apt skips *.disabled files; renaming
    /// it back undoes this), and downloaded .debs are still not kept, as that file did.
    static func aptCache(_ root: URL) {
        let fm = FileManager.default
        let conf = root.appendingPathComponent("etc/apt/apt.conf.d", isDirectory: true)
        let clean = conf.appendingPathComponent("docker-clean"), aside = conf.appendingPathComponent("docker-clean.disabled")
        guard fm.fileExists(atPath: clean.path) || fm.fileExists(atPath: aside.path) else { return }   // (Docker images' apt only)
        let ours = conf.appendingPathComponent("zz-pocketdistro")
        if (try? String(contentsOf: ours, encoding: .utf8)) != aptConf {
            guard (try? Data(aptConf.utf8).write(to: ours, options: .atomic)) != nil else { return }
        }
        if fm.fileExists(atPath: clean.path) {
            try? fm.removeItem(at: aside)
            try? fm.moveItem(at: clean, to: aside)
        }
    }

    /// Read last (zz-), so it wins over the Docker image's settings. Package lists are fetched
    /// as .gz and kept uncompressed: decompressing .xz and recompressing to .lz4 (the image's
    /// GzipIndexes) cost a third of a first apt update here; apt still reads lists kept
    /// compressed by an earlier update.
    static let aptConf = """
        // Pocket Distro: apt's package cache stays on (docker-clean.disabled turned it off);
        // downloaded packages are not kept, as before; lists are fetched as .gz and kept as they are.
        APT::Keep-Downloaded-Packages "false";
        Binary::apt::APT::Keep-Downloaded-Packages "false";
        Acquire::GzipIndexes "false";
        Acquire::CompressionTypes::Order { "gz"; };
        // An interactive apt update pauses on "Reading package lists" while apt rebuilds its cache;
        // it looked stuck to people trying it, so apt says so first (apt-get, which scripts use, stays quiet).
        Binary::apt::APT::Update::Pre-Invoke { "echo 'Pocket Distro: apt update takes about half a minute here. After the download it rests on Reading package lists for a while; it is working.'"; };

        """

    /// Roots set up before the app was renamed still say LxTerm in two places a user sees:
    /// Debian's welcome (/etc/motd) and the comment on the machine's name in /etc/hosts.
    /// Only the exact old wording is replaced, so a file the user edited stays as it is.
    static func renameLeftovers(_ root: URL) {
        let edits = [("etc/motd", "Debian 13 on your iPhone, in LxTerm.", "Debian 13 on your iPhone, in Pocket Distro."),
                     ("etc/hosts", "\t# LxTerm: the name of this machine", "\t# Pocket Distro: the name of this machine")]
        for (path, old, new) in edits {
            let url = root.appendingPathComponent(path)
            guard let text = try? String(contentsOf: url, encoding: .utf8), text.contains(old) else { continue }
            try? Data(text.replacingOccurrences(of: old, with: new).utf8).write(to: url, options: .atomic)
        }
    }

    /// dnf's fast start: the core runs /usr/bin/dnf-3 through this script, which a saved process
    /// resumes after dnf's imports (engine.c, lx_engine_init; snapshots in /var/cache/lxzygote).
    static func installFastStart(_ root: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.appendingPathComponent("usr/bin/dnf-3").path),
              let src = Bundle.main.url(forResource: "zygote-dnf", withExtension: "py"), let data = try? Data(contentsOf: src) else { return }
        let dir = root.appendingPathComponent("usr/lib/lxzygote", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("zygote-dnf.py")
        if (try? Data(contentsOf: script)) != data {
            try? fm.removeItem(at: script)
            fm.createFile(atPath: script.path, contents: data, attributes: [.posixPermissions: 0o644])
        }
    }

    /// Every tab's machine is called "iphone" (the core's uname): /etc/hosts gets it as
    /// 127.0.0.1, as a container runtime does, so programs that look up their own name
    /// (httpd, sudo, Java) find it. 127.0.0.1 and not 127.0.1.1: iOS has only that one.
    static func nameInHosts(_ root: URL) {
        let hosts = root.appendingPathComponent("etc/hosts")
        let text = (try? String(contentsOf: hosts, encoding: .utf8)) ?? "127.0.0.1\tlocalhost\n::1\tlocalhost\n"
        let named = text.split(separator: "\n").contains { line in
            !line.hasPrefix("#") && line.split(whereSeparator: { $0 == " " || $0 == "\t" }).dropFirst().contains("iphone")
        }
        if named { return }
        let sep = text.isEmpty || text.hasSuffix("\n") ? "" : "\n"
        try? Data((text + sep + "127.0.0.1\tiphone\t# Pocket Distro: the name of this machine\n").utf8).write(to: hosts)
    }

    /// LxTerm just started: no service of the last run is alive (they ended with the app),
    /// so what systemctl noted about them goes - else a new process that got an old PID
    /// would pass for the service. Enabled services start again with the first tab.
    static func forgetServices(_ root: URL) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent("run/lxterm/units", isDirectory: true))
        try? FileManager.default.removeItem(at: root.appendingPathComponent("tmp/lxterm-setup.lock", isDirectory: true))   // (Pacstrap)
    }

    /// Repair: the user's own files (/root, with its dotfiles and history, and /home) go
    /// into the fresh copy.
    /// Whether all of them are there now. Can be done again: what was moved is not in the old one.
    static func moveUserFiles(from old: URL, to new: URL) -> Bool {
        let fm = FileManager.default
        var all = true
        for d in ["root", "home"] {
            let o = old.appendingPathComponent(d), n = new.appendingPathComponent(d)
            guard fm.fileExists(atPath: o.path) else { continue }
            try? fm.removeItem(at: n)
            do { try fm.moveItem(at: o, to: n) } catch { all = false }
        }
        return all
    }

    static func sha256(_ file: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var sha = SHA256()
        while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { sha.update(data: d) }
        return "sha256:" + sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func unpack(_ file: URL, into dir: URL, _ progress: @escaping (Double) -> Void = { _ in }) throws {
        if let err = Archives.untar(file.path, dir.path, progress) { throw Failure.unpack(err) }
    }

}

/// Docker Hub's registry (the OCI distribution API), anonymous pulls.
private final class Registry: NSObject, URLSessionDownloadDelegate {
    struct Layer: Decodable { let mediaType: String; let digest: String; let size: Int64 }
    struct Manifest { let digest: String; let layers: [Layer] }

    let repo: String
    private var token = ""
    private var onProgress: ((Int64) -> Void)?
    private var finished: CheckedContinuation<URL, Error>?
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    init(repo: String) { self.repo = repo }
    func close() { session.finishTasksAndInvalidate() }            // (it keeps its delegate until then)

    private var base: String { "https://registry-1.docker.io/v2/\(repo)" }

    func login() async throws {
        struct T: Decodable { let token: String }
        let url = URL(string: "https://auth.docker.io/token?service=registry.docker.io&scope=repository:\(repo):pull")!
        let (d, r) = try await URLSession.shared.data(from: url)
        try check(r, "token")
        token = try JSONDecoder().decode(T.self, from: d).token
    }

    private func get(_ path: String, accept: String) async throws -> (Data, String) {
        var req = URLRequest(url: URL(string: base + path)!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(accept, forHTTPHeaderField: "Accept")
        let (d, r) = try await URLSession.shared.data(for: req)
        try check(r, "manifest")
        return (d, (r as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "")
    }

    private func check(_ r: URLResponse, _ what: String) throws {
        let c = (r as? HTTPURLResponse)?.statusCode ?? 0
        if c != 200 { throw Distro.Failure.http(c, what) }
    }

    func arm64Manifest(tag: String) async throws -> Manifest {
        struct Entry: Decodable {
            struct P: Decodable { let architecture: String?; let os: String? }
            let digest: String; let mediaType: String?; let platform: P?
        }
        struct Index: Decodable { let manifests: [Entry]?; let layers: [Layer]? }
        let anyIndex = "application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json"
        let anyManifest = "application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json"
        let (d, _) = try await get("/manifests/\(tag)", accept: anyIndex + ", " + anyManifest)
        let idx = try JSONDecoder().decode(Index.self, from: d)
        guard let e = idx.manifests?.first(where: { $0.platform?.architecture == "arm64" && $0.platform?.os == "linux" }) else {
            throw Distro.Failure.noArm64
        }
        let (md, _) = try await get("/manifests/\(e.digest)", accept: e.mediaType ?? anyManifest)
        let got = "sha256:" + SHA256.hash(data: md).map { String(format: "%02x", $0) }.joined()
        guard got == e.digest else { throw Distro.Failure.digest("manifest") }
        let m = try JSONDecoder().decode(Index.self, from: md)
        return Manifest(digest: e.digest, layers: m.layers ?? [])
    }

    /// A layer, downloaded to a temporary file (the registry redirects to its CDN).
    func blob(_ digest: String, progress: @escaping (Int64) -> Void) async throws -> URL {
        var req = URLRequest(url: URL(string: base + "/blobs/\(digest)")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        onProgress = progress
        let task = session.downloadTask(with: req)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                finished = c
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite _: Int64) {
        onProgress?(w)
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let code = (t.response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { finished?.resume(throwing: Distro.Failure.http(code, "layer")); finished = nil; return }
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tar.gz")
        do { try FileManager.default.moveItem(at: location, to: keep); finished?.resume(returning: keep) }
        catch { finished?.resume(throwing: error) }
        finished = nil
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finished?.resume(throwing: error); finished = nil }
    }

    // the redirect to the CDN must not carry the registry's token
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        var n = newRequest
        if n.url?.host != "registry-1.docker.io" { n.setValue(nil, forHTTPHeaderField: "Authorization") }
        completionHandler(n)
    }
}

/// Downloads in progress and what is installed, for Settings › Distributions and "+".
@MainActor
final class DistroManager: ObservableObject {
    static let shared = DistroManager()
    private let catalog: [Distro]
    @Published private(set) var installed: [Distro]
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var repairing: Set<String> = []
    @Published var failure: String?
    @Published private(set) var sizes: [String: Int64] = [:]

    private var tasks: [String: Task<Void, Never>] = [:]           // (also a stopped one, until the next waited for it)
    private var runs: [String: UUID] = [:]                         // the one that counts

    init(catalog: [Distro] = Distro.all) {
        self.catalog = catalog
        installed = catalog.filter(\.installed)
    }

    /// Stops a download in progress (what was fetched so far is deleted).
    func cancel(_ d: Distro) {
        tasks[d.id]?.cancel()
        runs[d.id] = nil
        progress[d.id] = nil
        let repair = repairing.remove(d.id) != nil                 // (never deleted then: it has the person's files)
        if !repair, !d.installed { d.remove(); if d.builtIn { Distro.debianRemoved = true } }
        refresh()
    }

    func download(_ d: Distro, keepUserFiles: Bool = false) {
        guard progress[d.id] == nil else { return }
        progress[d.id] = 0
        invalidateSize(d)
        if keepUserFiles { repairing.insert(d.id) }
        let run = UUID(), before = tasks[d.id]
        runs[d.id] = run
        tasks[d.id] = Task.detached(priority: .userInitiated) {
            await before?.value                                    // (a stopped one works in the same folder until it notices)
            do {
                try Task.checkCancellation()
                try await d.install(keepUserFiles: keepUserFiles) { f in Task { @MainActor in if DistroManager.shared.runs[d.id] == run { DistroManager.shared.progress[d.id] = f } } }
                await MainActor.run { DistroManager.shared.finished(d, nil, run) }
            } catch {
                await MainActor.run { DistroManager.shared.finished(d, error, run) }
            }
        }
    }

    private func finished(_ d: Distro, _ e: Error?, _ run: UUID) {
        invalidateSize(d)
        guard runs[d.id] == run else {                             // (stopped; it may have been complete already)
            refresh()
            if runs[d.id] == nil { Store.shared?.distributionsChanged() }   // (a stopped Repair too: its tabs were closed)
            return
        }
        let cancelled = e is CancellationError || (e as? URLError)?.code == .cancelled
        runs[d.id] = nil
        tasks[d.id] = nil
        progress[d.id] = nil
        repairing.remove(d.id)
        if let e, !cancelled { failure = "\(d.name): \(e.localizedDescription)" }
        refresh()
        Store.shared?.distributionsChanged()                      // (the first one installed becomes the default)
    }

    func remove(_ d: Distro) {
        if progress[d.id] != nil { cancel(d) }
        if d.builtIn { WebEngine.resetRoot(); UserDefaults.standard.removeObject(forKey: "webEngine") }
        d.remove()
        refresh()
    }

    /// Starting a shell and opening Programs only need the installed list.
    func refresh() {
        let list = catalog.filter(\.installed)
        for d in installed where !list.contains(d) { invalidateSize(d) }
        if list != installed { installed = list }
        // Keep the cutoff fixed across this pass. A very slow second tree
        // must not cause a new scan of the first one indefinitely.
        sizeCutoff = Date().addingTimeInterval(-60)
        measureNext()
    }

    private var sizeViews = 0
    private var sizeCutoff = Date.distantPast
    private var measuredAt: [String: Date] = [:]
    private var measuring: String?
    private var measurement: Task<Void, Never>?
    private var generation = 0

    func showSizes() {
        sizeViews += 1
        refresh()
    }

    func hideSizes() {
        sizeViews = max(0, sizeViews - 1)
        if sizeViews == 0 { stopMeasurement() }
    }

    private func invalidateSize(_ d: Distro) {
        if d.id == measuring { stopMeasurement() }
        if sizes[d.id] != nil { sizes[d.id] = nil }
        measuredAt[d.id] = nil
    }

    private func stopMeasurement() {
        measurement?.cancel()
        measurement = nil
        measuring = nil
        generation += 1
    }

    /// One tree at a time. A cancelled scan cannot publish a partial count,
    /// even if a fresh copy with the same id has already been installed.
    private func measureNext() {
        guard sizeViews > 0, measurement == nil else { return }
        guard let d = installed.first(where: {
            !$0.builtIn && progress[$0.id] == nil && (measuredAt[$0.id] ?? .distantPast) < sizeCutoff
        }) else { return }
        measuring = d.id
        let token = generation
        measurement = Task.detached(priority: .utility) { [weak self] in
            let bytes = d.diskUsage()
            guard !Task.isCancelled else { return }
            await self?.measured(d, bytes, token)
        }
    }

    private func measured(_ d: Distro, _ bytes: Int64, _ token: Int) {
        guard token == generation, measuring == d.id else { return }
        measurement = nil
        measuring = nil
        sizes[d.id] = bytes
        measuredAt[d.id] = Date()
        measureNext()
    }
}
