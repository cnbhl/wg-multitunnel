#!/bin/zsh -f
# wg-multitunnel installer. Run as your normal user; it asks for your password once.
#   ./install.sh [export.zip | folder | file.conf ...]   install or update, optionally import profiles
#   ./install.sh --uninstall                             remove everything except /etc/wireguard
emulate -R zsh
setopt err_exit no_unset pipe_fail extended_glob
cd ${0:A:h}
OPT=/opt/wg-multitunnel RULE=/etc/sudoers.d/wg-multitunnel APP=~/Applications/Multitunnel.app
die() { print -u2 -r -- "install.sh: $*"; exit 1 }

if [[ ${1:-} == --root ]]; then  # second stage, started via sudo below: BIN CONFDIR
  export PATH=/usr/bin:/bin:/usr/sbin:/sbin
  U=${SUDO_USER:-}
  [[ $U == [A-Za-z0-9._-]## && $U != root ]] || die "run as your normal user, without sudo"
  [[ ! -e /opt || -z $(find /opt -maxdepth 0 \( ! -user root -o -perm +022 \)) ]] || die "/opt must belong to root"
  [[ -x $OPT/bin/wgctl ]] && $OPT/bin/wgctl down-all  # the old version stops its own tunnels
  install -d -m 755 -o root -g wheel $OPT $OPT/bin
  install -m 755 -o root -g wheel $2/wg(:A) $2/wireguard-go(:A) wgctl $OPT/bin/
  for b in $OPT/bin/wg $OPT/bin/wireguard-go; do  # root must never load user-writable libraries
    l=$(otool -L $b | tail -n +2) && [[ -n $l && -z $(grep -Ev $'^\t/(usr/lib|System/Library)/' <<< $l) ]] ||
      { rm -f $OPT/bin/wg $OPT/bin/wireguard-go; die "${b:t} links non-system libraries" }
  done
  install -d -m 700 -o root -g wheel /etc/wireguard
  for f in $3/*.conf(N); do  # never replace a profile: it holds the only copy of its private key
    if [[ -e /etc/wireguard/${f:t} ]]; then print -r -- "  ${f:t:r} exists in /etc/wireguard, not replaced"
    else install -m 600 -o root -g wheel $f /etc/wireguard/; fi
  done
  r=$(mktemp)
  print -r -- "$U ALL=(root) NOPASSWD: $OPT/bin/wgctl" > $r
  visudo -cqf $r || die "sudoers rule rejected by visudo"
  install -m 440 -o root -g wheel $r $RULE
  rm -f $r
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

# Build the app
C=$T/Multitunnel.app/Contents
mkdir -p $C/MacOS $T/conf
swiftc -O -swift-version 5 -target $(uname -m)-apple-macos13.0 Multitunnel.swift -o $C/MacOS/Multitunnel
cat > $C/Info.plist <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.cnbhl.wg-multitunnel</string>
  <key>CFBundleName</key><string>Multitunnel</string>
  <key>CFBundleExecutable</key><string>Multitunnel</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
codesign -fs - $T/Multitunnel.app 2>/dev/null

# Collect profiles: name = file name in lower case, a-z 0-9 - _, max. 15 characters; the original
# name is kept as "# Name:" for the menu
files=()
for src in "$@"; do
  if [[ $src == *.zip ]]; then ditto -x -k $src $T/zip; files+=($T/zip/**/*.conf(N))
  elif [[ -d $src ]]; then files+=($src/*.conf(N))
  else files+=($src); fi
done
for f in $files; do
  n=${${${${${f:t:r}:l}//[^a-z0-9_-]/-}//-##/-}##-#}; n=${n:-tunnel} b=${n[1,13]} i=1
  n=${n[1,15]}
  while [[ -e $T/conf/$n.conf ]]; do n=$b-$((++i)); done
  { grep -q '^# Name:' $f || print -r -- "# Name: ${f:t:r}"; cat $f } > $T/conf/$n.conf
  print -r -- "  ${f:t} -> $n"
done

print "Administrator password for the setup in $OPT, /etc/wireguard and $RULE:"
sudo /bin/zsh -f ${0:A} --root $BIN $T/conf

pkill -x Multitunnel || true
rm -rf $APP
mkdir -p ${APP:h}
ditto $T/Multitunnel.app $APP
print "Tunnels:"
sudo -n $OPT/bin/wgctl list | awk -F'\t' '{ printf "  %-15s %-5s %s (%s)\n", $1, $2, $3, $4 }'
open $APP || true
print "Done. Multitunnel is in the menu bar."
