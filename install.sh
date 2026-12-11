#!/bin/zsh -f
# wg-multitunnel installer. Run as your normal user; it asks for your password once.
#   ./install.sh [export.zip | folder | file.conf ...]   install or update, optionally import profiles
#   ./install.sh --uninstall                             remove everything except /etc/wireguard
emulate -R zsh
setopt err_exit no_unset pipe_fail extended_glob
D=${0:A:h}
OPT=/opt/wg-multitunnel RULE=/etc/sudoers.d/wg-multitunnel APP=~/Applications/Multitunnel.app
die() { print -u2 -r -- "install.sh: $*"; exit 1 }

if [[ ${1:-} == --root ]]; then  # second stage, started via sudo below: BIN keep|restart [PROFILE...]
  export PATH=/usr/bin:/bin:/usr/sbin:/sbin
  U=${SUDO_USER:-}
  [[ $U == [A-Za-z0-9._-]## && $U != root ]] || die "run as your normal user, without sudo"
  [[ ${3:-} == (keep|restart) ]] || die "usage: --root BIN keep|restart [PROFILE...]"
  [[ ! -e /opt || -z $(find /opt -maxdepth 0 \( ! -user root -o -perm +022 \)) ]] || die "/opt must belong to root"
  # keep: running tunnels go on with the old wireguard-go ("install" writes new files, it does not
  # overwrite running ones); this needs an unchanged state format in /var/run/wg-multitunnel.
  # restart: the old version stops its tunnels, they are reconnected at the end.
  up=()
  if [[ -x $OPT/bin/wgctl && $3 != keep ]]; then
    up=(${(f)"$($OPT/bin/wgctl list | awk -F'\t' '$2 == "up" { print $1 }')"}) || up=()
    $OPT/bin/wgctl down-all
  fi
  install -d -m 755 -o root -g wheel $OPT $OPT/bin
  install -m 755 -o root -g wheel $2/wg(:A) $2/wireguard-go(:A) $D/wgctl $OPT/bin/
  for b in $OPT/bin/wg $OPT/bin/wireguard-go; do  # root must never load user-writable libraries
    l=$(otool -L $b | tail -n +2) && [[ -n $l && -z $(grep -Ev $'^\t/(usr/lib|System/Library)/' <<< $l) ]] ||
      { rm -f $OPT/bin/wg $OPT/bin/wireguard-go; die "${b:t} links non-system libraries" }
  done
  w=$OPT/bin/wgctl
  (( $# < 4 )) || $w import ${@:4}
  r=$(mktemp)  # without password: everything except "import"
  print -r -- "$U ALL=(root) NOPASSWD: $w list, $w up *, $w down *, $w down-all, $w renew *" > $r
  visudo -cqf $r || die "sudoers rule rejected by visudo"
  install -m 440 -o root -g wheel $r $RULE
  rm -f $r
  for n in $up; do $w up $n || print -u2 -r -- "install.sh: $n not reconnected"; done
  exit 0
fi

(( EUID != 0 )) || die "run as your normal user, without sudo"

if [[ ${1:-} == --uninstall ]]; then
  sudo /bin/zsh -f -c "[[ -x $OPT/bin/wgctl ]] && $OPT/bin/wgctl down-all; rm -rf $OPT $RULE /var/run/wg-multitunnel"
  pkill -x Multitunnel || true
  rm -rf $APP
  print "Removed. Your profiles are still in /etc/wireguard."
  exit 0
fi

BIN=""
for d in /opt/homebrew/bin /usr/local/bin; do [[ -x $d/wg && -x $d/wireguard-go ]] && { BIN=$d; break }; done
[[ -n $BIN ]] || die "wg and wireguard-go not found: brew install wireguard-tools"
xcrun --find swiftc >/dev/null 2>&1 || die "Swift compiler not found: xcode-select --install"

T=$(mktemp -d)
trap 'rm -rf $T' EXIT
trap 'exit 1' INT TERM HUP   # $T holds profiles unpacked from a zip: remove it after Ctrl-C too

# Build the app
C=$T/Multitunnel.app/Contents
mkdir -p $C/MacOS $C/Resources
swiftc -O -swift-version 5 -target $(uname -m)-apple-macos13.0 $D/Multitunnel.swift -o $C/MacOS/Multitunnel
$C/MacOS/Multitunnel --iconset $T/AppIcon.iconset
iconutil -c icns $T/AppIcon.iconset -o $C/Resources/AppIcon.icns
cat > $C/Info.plist <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.cnbhl.wg-multitunnel</string>
  <key>CFBundleName</key><string>Multitunnel</string>
  <key>CFBundleExecutable</key><string>Multitunnel</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.3.1</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 cnbhl · MIT License</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
codesign -fs - $T/Multitunnel.app 2>/dev/null

# Collect profiles; "wgctl import" names them and copies them to /etc/wireguard
files=() z=0
for src in "$@"; do
  if [[ $src == *.zip ]]; then ditto -x -k $src $T/zip$((++z)); files+=($T/zip$z/**/*.conf(N))
  elif [[ -d $src ]]; then files+=($src/*.conf(N:A))
  else files+=(${src:A}); fi
done

# Connected tunnels keep running unless the user answers "n"; without a terminal they keep running
mode=keep
up=(${(f)"$(sudo -n $OPT/bin/wgctl list 2>/dev/null | awk -F'\t' '$2 == "up" { print $1 }')"}) || up=()
if (( $#up )); then
  print -n "Keep the connected tunnels running (${(j:, :)up})? n: reconnect them with the new version [Y/n] "
  read -r ans || ans=
  [[ $ans != [nN]* ]] || mode=restart
fi

print "Administrator password for the setup in $OPT, /etc/wireguard and $RULE:"
sudo /bin/zsh -f ${0:A} --root $BIN $mode $files

pkill -x Multitunnel || true
rm -rf $APP
mkdir -p ${APP:h}
ditto $T/Multitunnel.app $APP
print "Tunnels:"
sudo -n $OPT/bin/wgctl list | awk -F'\t' '{ printf "  %-15s %-5s %s (%s)\n", $1, $2, $3, $4 }'
open $APP || true
print "Done. Multitunnel is in the menu bar."
