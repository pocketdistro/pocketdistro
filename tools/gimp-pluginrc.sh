#!/bin/bash
# GIMP's list of its plug-ins (pluginrc), made natively from the ready-made archive: without it the
# first start asks some 150 plug-ins one by one. usage: gimp-pluginrc.sh ROOT OUT (as root)
R=$1; O=$2; mkdir -p "$O"
mount -t proc proc "$R/proc"; mount --bind /dev "$R/dev"; chmod 1777 "$R/tmp"
run() { chroot "$R" /usr/bin/env -i PATH=/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LANG=C.UTF-8 NO_AT_BRIDGE=1 DISPLAY=:9 "$@"; }
run /bin/sh -c 'ldconfig; glib-compile-schemas /usr/share/glib-2.0/schemas; gtk-update-icon-cache -q -f /usr/share/icons/hicolor' 2> /dev/null
run Xtigervnc :9 -geometry 800x600 -SecurityTypes None > /tmp/x.log 2>&1 & sleep 2
# (its main window: 640 pixels or wider, not the splash)
start() { t=$(date +%s%N); run /usr/bin/gimp > "$O/$1.log" 2>&1 &
  for i in $(seq 400); do sleep 0.2; run xwininfo -root -tree 2>/dev/null | grep -E '"GNU Image Manipulation Program"' | grep -q ' [6-9][0-9][0-9]x' && break; done
  echo "$1: window after $(( ($(date +%s%N) - t) / 1000000 )) ms, plug-ins asked: $(grep -c . "$O/$1.log")"
  sleep 4; run xwininfo -root -tree | grep -i gimp | head -4; pkill -9 gimp; sleep 1; }
start first; ls -la "$R/root/.config/GIMP/3.0/"; cp "$R/root/.config/GIMP/3.0/pluginrc" "$O/" ; wc -c "$O/pluginrc"; gzip -9 -k "$O/pluginrc"; ls -l "$O"
start second
rm -rf "$R/root/.config/GIMP" "$R/root/.cache"; mkdir -p "$R/root/.config/GIMP/3.0"; cp "$O/pluginrc" "$R/root/.config/GIMP/3.0/"; start only-pluginrc
cmp "$O/pluginrc" "$R/root/.config/GIMP/3.0/pluginrc" && echo "PASS used as it is"
find "$R/usr/lib/aarch64-linux-gnu/gimp" -newermt "$(date -d yesterday +%F)" -type f | head -3; head -c 700 "$O/pluginrc"
cat "$R/root/.config/GIMP/3.0/gimprc" | grep -v '^#' | head -20
rm -rf "$R/root/.config/GIMP"; mkdir -p "$R/root/.config/GIMP/3.0"; cp "$O/pluginrc" "$R/root/.config/GIMP/3.0/"
printf '(config-version "3.0.4")\n(show-welcome-dialog no)\n' > "$R/root/.config/GIMP/3.0/gimprc"; start no-welcome; cat "$O/no-welcome.log"
umount -l "$R/dev" "$R/proc"
