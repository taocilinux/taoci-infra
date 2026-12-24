#!/usr/bin/env bash
# The part of build-package.sh and fetch-source.sh that runs in the container. Not run by hand.
set -euo pipefail
export LC_ALL=C.UTF-8 DEBIAN_FRONTEND=noninteractive
log() { printf '\n== %s\n' "$*"; }
die() { echo "error: $*" >&2; exit 1; }
trap '[ -z "$OWNER" ] || for d in /work /out; do [ ! -d "$d" ] || chown -R "$OWNER" "$d"; done' EXIT
KEYRING=/usr/share/keyrings/debian-archive-keyring.gpg
COMPS="main contrib non-free non-free-firmware"

# Highest source version the build suites ship for a source name, or else a binary name: "<source> <version>".
# With VERSION (source or binary, so 1.2-3+b1 finds source 1.2-3) only that one.
release_source() { # NAME [VERSION]
  local s v best=""
  while read -r s v; do
    [ -n "$best" ] && dpkg --compare-versions "$v" le "${best#* }" || best="$s $v"
  done < <(apt-get indextargets --format '$(FILENAME)' 'Created-By: Packages' | while read -r f; do
      /usr/lib/apt/apt-helper cat-file "$f"; echo
    done | awk -v n="$1" -v want="${2:-}" 'BEGIN{RS="";FS="\n"}
      { p=s=v=""
        for (i=1;i<=NF;i++) { if ($i ~ /^Package: /) p=substr($i,10); else if ($i ~ /^Version: /) v=substr($i,10)
                              else if ($i ~ /^Source: /) s=substr($i,9) }
        split(s=="" ? p : s, a, " "); sv = a[2]=="" ? v : substr(a[2],2,length(a[2])-2)
        if (want!="" && want!=v && want!=sv) next
        if (a[1]==n) src[a[1]" "sv]; else if (p==n) bin[a[1]" "sv] }
      END { k=0; for (x in src) { print x; k=1 } if (!k) for (x in bin) print x }')
  [ -n "$best" ] && echo "$best"
}

# apt for Debian's source indexes keeps its own state per index, so the build root's APT never sees Debian.
dapt() { local d=$1; shift; APT_CONFIG=$d/apt.conf "$@"; }
sources_index() { # DIR URL SUITE
  [ ! -d "$1" ] || return 0
  mkdir -p "$1/lists/partial"
  # Snapshots are past their Valid-Until by design; the signature is still checked.
  echo "deb-src [signed-by=$KEYRING check-valid-until=no] $2 $3 $COMPS" > "$1/sources.list"
  cat > "$1/apt.conf" <<CONF
Dir::Etc::SourceList "$1/sources.list";
Dir::Etc::SourceParts "/dev/null";
Dir::Etc::Parts "/dev/null";
Dir::State::Lists "$1/lists";
APT::Sandbox::User "root";
Acquire::Retries "3";
APT::Update::Error-Mode "any";
CONF
  dapt "$1" apt-get -qq update || { rm -rf "$1"; die "cannot read the source index of $2 $3"; }
}
# grep without -q: it stops reading at the first hit, and pipefail would then report the cut-off apt-cache as a failure.
has_version() { dapt "$1" apt-cache showsrc --only-source "$2" 2>/dev/null | grep -xF "Version: $3" >/dev/null; }

# Download SRC VER from Debian into DEST. Tried in turn: testing today, testing on the day the release was cut, and
# unstable (or testing-security) at the moment snapshot.debian.org first saw that version, for what testing has
# already replaced. Every index is signed, and apt checks each file against it. Returns 1 if none has it.
fetch_debian() { # SRC VER DEST
  local cut hit seen suite
  sources_index /debian/today https://deb.debian.org/debian "$DEBIAN_SUITE"
  if has_version /debian/today "$1" "$2"; then hit=/debian/today; else
    if [ "$SUITE" != testing ]; then
      eval "$(apt-config shell lists Dir::State::Lists/d)"
      cut=$(sed -n 's/^Date: //p' "$lists"/*_dists_"$SUITE"_InRelease | head -1)
      sources_index /debian/cut "https://snapshot.debian.org/archive/debian/$(date -u -d "$cut" +%Y%m%dT%H%M%SZ)" "$DEBIAN_SUITE"
    fi
    if [ -d /debian/cut ] && has_version /debian/cut "$1" "$2"; then hit=/debian/cut; else
      seen=$(first_seen "$1" "$2") || return 1
      if [ "${seen% *}" = debian-security ]; then suite=$DEBIAN_SUITE-security; else suite=sid; fi
      sources_index /debian/seen "https://snapshot.debian.org/archive/${seen% *}/${seen#* }" "$suite"
      has_version /debian/seen "$1" "$2" || return 1
      hit=/debian/seen
    fi
  fi
  echo "from $(cut -d' ' -f4,5 "$hit/sources.list"), checked against its signed index"
  mkdir -p "$3"; (cd "$3" && dapt "$hit" apt-get -qq source --download-only --only-source "$1=$2")
}
# "<archive> <timestamp>" of the first snapshot that holds the version's .dsc
first_seen() { # SRC VER
  local err
  if ! err=$(/usr/lib/apt/apt-helper -o APT::Sandbox::User=root download-file \
      "https://snapshot.debian.org/mr/package/$1/$2/srcfiles?fileinfo=1" /tmp/seen.json 2>&1); then
    case "$err" in *404*) return 1 ;; *) echo "$err" >&2; die "snapshot.debian.org did not answer" ;; esac
  fi
  perl -MJSON::PP -0777 -ne 'for my $l (values %{decode_json($_)->{fileinfo}}) { for (@$l) {
      push @s, "$_->{archive_name} $_->{first_seen}" if $_->{name} =~ /\.dsc$/ && $_->{archive_name} =~ /^debian(-security)?$/ } }
    print +(sort { (split / /, $a)[1] cmp (split / /, $b)[1] } @s)[0]' /tmp/seen.json | grep .
}

# A source that differs from Debian's must say so in its version, or apt could not tell the two apart.
check_suffix() { # SRC VER
  case "$2" in
    *+taoci*) [[ "$2" =~ ^[^+].*[^+]\+taoci[1-9][0-9]*$ ]] || die "version $2: the suffix is +taociN at the very end"; return ;;
    *taoci*) die "version $2: write the suffix as +taociN" ;;
  esac
  log "comparing $1 $2 with Debian's"
  if fetch_debian "$1" "$2" /ref; then
    dpkg-source -x /ref/*.dsc /ref/tree >/dev/null; dpkg-source -x /work/source/*.dsc /mine >/dev/null
    diff -r --no-dereference /ref/tree /mine > /tmp/diff ||
      { head -40 /tmp/diff; die "$1 is changed but still has Debian's version $2: add a changelog entry with $2+taoci1"; }
    rm -f /work/source/*; mv /ref/*.dsc /ref/*.tar.* /work/source/
    echo "unchanged, building Debian's own source package"
  elif for d in /debian/*/; do dapt "${d%/}" apt-cache showsrc --only-source "$1" 2>/dev/null; done | grep ^Package: >/dev/null; then
    die "Debian has $1 but not version $2: a changed Debian package is versioned <Debian version>+taociN"
  else echo "Debian has no source package $1, building it as Taoci's own"; fi
}

apt_offline_cache() { # both containers use the same lists and downloads, so the second one needs no network
  mkdir -p /work/apt/lists/partial /work/apt/archives/partial
  cat > /etc/apt/apt.conf.d/50build <<'CONF'
Dir::State::Lists "/work/apt/lists";
Dir::Cache::Archives "/work/apt/archives";
APT::Keep-Downloaded-Packages "true";
Dpkg::Use-Pty "0";
APT::Sandbox::User "root";
CONF
  # No fsync per file: the container is thrown away, and on the build host's disk it takes most of the time.
  echo force-unsafe-io > /etc/dpkg/dpkg.cfg.d/unsafe-io
}
install_build_deps() {
  apt-get -y -qq dist-upgrade
  apt-get -y -qq --no-install-recommends $([ "$BUILD" = binary ] || echo --arch-only) build-dep "$(ls /work/source/*.dsc)"
}

case "$1" in
fetch)
  apt-get -qq update
  name=${2%%=*}; ver=""; [ "$name" = "$2" ] || ver=${2#*=}
  if found=$(release_source "$name" "$ver"); then read -r name ver <<<"$found"
  elif [ -n "$ver" ]; then echo "note: $SUITE does not ship $name $ver"
  else die "$SUITE has no package $name"; fi
  log "$name $ver"
  fetch_debian "$name" "$ver" /src ||
    die "Debian never published source $name $ver (the source of Taoci's own packages is in taocilinux/taoci-gnu-linux)"
  cp /src/* /out/
  fver=${ver#*:}
  dpkg-source -x /src/*.dsc "/out/$name-${fver%-*}"
  echo "${name}_$fver" > /out/.name
  ;;
prepare)
  SRC=$2 VER=$3
  apt_offline_cache; apt-get -qq update
  if [ -d /tree ]; then
    cp -a /tree /tmp/tree; chown -R root:root /tmp/tree
    # The same checkout gives the same source package everywhere, whatever the local file times are.
    find /tmp/tree -exec touch -h -d "@$(dpkg-parsechangelog -l /tmp/tree/debian/changelog -S Timestamp)" {} +
    log "source package $SRC $VER"
    (cd /work/source && dpkg-source -i -I -b /tmp/tree)
  fi
  check_suffix "$SRC" "$VER"
  [ "$BUILD" = binary ] || ! grep -qx 'Architecture: all' /work/source/*.dsc ||
    die "$SRC has only architecture-independent packages, build it on amd64 without --arch-only"
  if have=$(release_source "$SRC") && dpkg --compare-versions "${have#* }" gt "$VER"; then
    echo "note: $SUITE ships $have, which apt prefers to this $VER"
  fi
  log "build dependencies"
  install_build_deps
  ;;
build)
  SRC=$2 VER=$3
  apt_offline_cache
  log "installing build dependencies (no network from here)"
  install_build_deps
  useradd --home-dir /nonexistent --shell /bin/bash builder
  # Debian's build daemons use this path. Some packages record it, and the same path makes rebuilds comparable.
  B=/build/reproducible-path; mkdir -p "$B"
  upver=${VER#*:}; tree=$B/$SRC-${upver%-*}
  cp /work/source/* "$B/"; dpkg-source -x "$B"/*.dsc "$tree"; chown -R builder:builder /build
  log "dpkg-buildpackage"
  export DEB_BUILD_OPTIONS="parallel=${JOBS:-$(nproc)}${DEB_BUILD_OPTIONS:+ $DEB_BUILD_OPTIONS}" HOME=/nonexistent
  (cd "$tree" && setpriv --reuid=builder --regid=builder --clear-groups --no-new-privs \
    dpkg-buildpackage --no-sign --build="$BUILD")
  find "$B" -maxdepth 1 -type f -exec cp {} /out/ \;
  # Debug symbols and installer udebs stay out of the list: stage-set.sh publishes what it names, and Taoci has no
  # debug or installer component.
  (cd /out && find . -maxdepth 1 -type f ! -name '*.log' ! -name '*.changes' ! -name '*-dbgsym_*' ! -name '*.udeb' ! -name SHA256SUMS \
    -printf '%f\n' | LC_ALL=C sort | xargs -d '\n' sha256sum -- > SHA256SUMS)
  log "SHA256SUMS"; cat /out/SHA256SUMS
  ;;
*) die "unknown step $1" ;;
esac
