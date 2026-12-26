# A release is a bundle for each architecture and a package for each distribution
# family. The bundle holds the module, the Lisp and the session files under usr,
# the recipe in distros wraps it into the package. One test is mapped over
# distributions: in a container of each, install its package and start the session.
#
#   nix run .#bundle-ARCH             leaves ewm-ARCH.tar.gz in the directory
#   nix run .#packages                reads ewm-x86_64.tar.gz from there, leaves the packages
#   nix run .#distro-test-NAME        reads the package of its family from there, Gentoo builds its own
#   nix run .#draft-release FILE...   attaches them to a draft release, in the workflow
#
# The aarch64 bundle is cross-compiled and never run, and has no packages.
#
# The container runs in a machine that lends it a seat and a GPU, as the
# session test does. It needs the network, KVM and a render node, run the
# driver outside the sandbox.
{
  lib,
  callPackage,
  curl,
  jq,
  testers,
  writeShellApplication,
  writeText,
  src,
}:
let
  version = lib.versions.majorMinor (lib.importTOML ../compositor/Cargo.toml).package.version;

  # Stable releases, a moving tag breaks a release for a reason outside of it. Arch has none,
  # hence an image of one day and the packages of the same day. The archive that holds them is slow
  # at times, where pacman would give up.
  images = {
    arch = "docker.io/library/archlinux:base-20261220.0.641360";
    debian = "docker.io/library/debian:trixie";
    fedora = "registry.fedoraproject.org/fedora:45";
    ubuntu = "docker.io/library/ubuntu:26.04";
    # Gentoo keeps neither an old tree nor the binaries of one.
    gentoo = "docker.io/gentoo/stage3:amd64-desktop-systemd";
  };
  archMirror = "echo 'Server = https://archive.archlinux.org/repos/2026/12/20/$repo/os/$arch' > /etc/pacman.d/mirrorlist";

  # A family is the file that its recipe makes of the bundle, the command that makes it in /out and
  # the command that installs it, with what the check of the screen cast needs and the package leaves out.
  # A recipe names its version, a stale one makes another file and the run fails.
  families = {
    arch = rec {
      file = "ewm-${version}-1-x86_64.pkg.tar.zst";
      # makepkg refuses to run as root.
      build = ''
        ${archMirror}
        pacman -Sy --noconfirm --disable-download-timeout fakeroot
        useradd build
        install -d -o build /build
        cp /distros/arch/PKGBUILD /build
        cp /ewm-x86_64.tar.gz /build/ewm-${version}-x86_64.tar.gz
        su build -c 'cd /build && makepkg -d'
        cp /build/*.pkg.tar.zst /out
      '';
      install = ''
        ${archMirror}
        pacman -Sy --noconfirm --disable-download-timeout wireplumber xdg-desktop-portal-gnome gst-plugin-pipewire
        pacman -U --noconfirm --disable-download-timeout /${file}
      '';
    };

    debian = rec {
      file = "ewm_${version}-1_amd64.deb";
      build = ''
        apt-get update
        mkdir /build
        tar -xzf /ewm-x86_64.tar.gz -C /build
        cp -r /distros/debian /build
        apt-get build-dep -y /build
        cd /build
        dpkg-buildpackage -b -us -uc
        cp /*.deb /out
      '';
      install = ''
        apt-get update
        apt-get install -y /${file}
        apt-get install -y --no-install-recommends xdg-desktop-portal-gnome gstreamer1.0-pipewire gstreamer1.0-tools
      '';
    };

    fedora = rec {
      file = "ewm-${version}-1.fc45.x86_64.rpm";
      build = ''
        dnf install -y rpm-build
        rpmbuild -bb --define "_sourcedir /" --define "_rpmdir /out" \
          --define "_build_name_fmt %%{NAME}-%%{VERSION}-%%{RELEASE}.%%{ARCH}.rpm" /distros/fedora/ewm.spec
      '';
      install = ''
        dnf install -y /${file} pipewire-gstreamer
      '';
    };
  };

  # Gentoo builds from source, its ebuild takes the tree of the run where it would fetch master.
  gentoo.install = ''
    # The console falls behind the machine under the lines of the compilers, and its last ones are lost.
    printf '%s\n' 'FEATURES="getbinpkg -ipc-sandbox -network-sandbox -pid-sandbox -sandbox -usersandbox"' \
      'MAKEOPTS="-j8"' 'EMERGE_DEFAULT_OPTS="--quiet-build"' >> /etc/portage/make.conf
    emerge-webrsync --quiet
    getuto
    mkdir -p /etc/portage/package.use /etc/portage/package.accept_keywords /etc/portage/repos.conf
    # The binary Mesa has no driver for the GPU of the machine.
    printf '%s\n' 'app-editors/emacs dynamic-loading gui gtk -X' 'media-video/pipewire gstreamer' \
      'media-libs/mesa VIDEO_CARDS: -* virgl' > /etc/portage/package.use/ewm
    echo 'gui-wm/ewm **' > /etc/portage/package.accept_keywords/ewm

    repo=/var/db/repos/local
    mkdir -p $repo/gui-wm/ewm $repo/metadata $repo/profiles
    echo local > $repo/profiles/repo_name
    echo 'masters = gentoo' > $repo/metadata/layout.conf
    printf '%s\n' '[local]' "location = $repo" > /etc/portage/repos.conf/local.conf
    cp /src/distros/gentoo/* $repo/gui-wm/ewm
    ebuild $repo/gui-wm/ewm/ewm-9999.ebuild manifest

    emerge --oneshot dev-vcs/git
    cp -r /src /tmp/ewm
    cd /tmp/ewm
    git init -q
    git add -A
    git -c user.name=test -c user.email=test@localhost commit -qm tree
    chown -R portage:portage /tmp/ewm
    EGIT_OVERRIDE_REPO_EZEMTSOV_EWM=file:///tmp/ewm emerge gui-wm/ewm media-libs/mesa media-video/wireplumber media-libs/gstreamer
    # Gentoo leaves the start of PipeWire to the user.
    systemctl --global enable pipewire.socket wireplumber.service
  '';

  # An architecture by its names in Debian, GNU and Rust.
  architectures = {
    x86_64 = {
      debian = "amd64";
      gnu = "x86_64-linux-gnu";
      rust = "x86_64-unknown-linux-gnu";
    };
    aarch64 = {
      debian = "arm64";
      gnu = "aarch64-linux-gnu";
      rust = "aarch64-unknown-linux-gnu";
    };
  };

  # Debian 13 has the oldest libraries a release supports. It ships Rust 1.85 where the
  # build needs 1.88, and libdisplay-info as a shared library only, whose name differs
  # between distributions. Every architecture builds as a cross one.
  compile =
    cpu:
    {
      debian,
      gnu,
      rust,
    }:
    ''
      dpkg --add-architecture ${debian}
      apt-get update
      apt-get install -y --no-install-recommends ca-certificates curl clang pkg-config \
        meson ninja-build hwdata python3 xz-utils gcc-${lib.replaceStrings [ "_" ] [ "-" ] gnu} \
        libc6-dev:${debian} libdrm-dev:${debian} libegl1-mesa-dev:${debian} libgbm-dev:${debian} \
        libglib2.0-dev:${debian} libinput-dev:${debian} libpipewire-0.3-dev:${debian} libseat-dev:${debian} \
        libudev-dev:${debian} libwayland-dev:${debian} libxkbcommon-dev:${debian}
      export PKG_CONFIG_ALLOW_CROSS=1
      export PKG_CONFIG_LIBDIR=/opt/lib/pkgconfig:/usr/lib/${gnu}/pkgconfig:/usr/share/pkgconfig

      curl -sSfL https://gitlab.freedesktop.org/emersion/libdisplay-info/-/releases/0.2.0/downloads/libdisplay-info-0.2.0.tar.xz \
        | tar -xJ -C /tmp
      printf '%s\n' "[binaries]" "c = '${gnu}-gcc'" "ar = '${gnu}-ar'" "pkg-config = 'pkg-config'" \
        "[host_machine]" "system = 'linux'" "cpu_family = '${cpu}'" "cpu = '${cpu}'" "endian = 'little'" > /tmp/cross
      meson setup /tmp/build /tmp/libdisplay-info-0.2.0 --cross-file /tmp/cross \
        --prefix=/opt --libdir=lib --default-library=static
      ninja -C /tmp/build install

      curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --target ${rust}
      . "$HOME/.cargo/env"

      # GTK before 4.20 binds linux-dmabuf at any version and crashes without main_device, which 6 drops.
      cargo fetch --manifest-path /src/compositor/Cargo.toml --locked --target ${rust}
      dmabuf=$(echo "$HOME"/.cargo/git/checkouts/smithay-*/*/src/wayland/dmabuf/mod.rs)
      sed -i 's/default_feedback.is_some() { 6 }/default_feedback.is_some() { 5 }/' "$dmabuf"
      grep -q 'default_feedback.is_some() { 5 }' "$dmabuf"

      SYSTEM_DEPS_LIBDISPLAY_INFO_LINK=static cargo build --manifest-path /src/compositor/Cargo.toml \
        --release --locked --features screencast --target ${rust} --config "target.${rust}.linker='${gnu}-gcc'"
    '';

  # Every Emacs has site-lisp/ewm on its load path, the module is linked there since share takes no binaries.
  stage =
    cpu:
    { rust, ... }:
    ''
      mkdir /stage && cd /stage
      install -Dm755 /target/${rust}/release/libewm_core.so usr/lib/ewm/ewm-core.so
      install -Dm644 -t usr/share/emacs/site-lisp/ewm /src/lisp/*.el
      ln -sr usr/lib/ewm/ewm-core.so usr/share/emacs/site-lisp/ewm
      install -Dm755 -t usr/bin /src/resources/ewm /src/resources/ewm-session
      install -Dm644 -t usr/lib/systemd/user /src/resources/ewm.service /src/resources/ewm-shutdown.target
      install -Dm644 -t usr/share/wayland-sessions /src/resources/ewm.desktop
      install -Dm644 -t usr/share/xdg-desktop-portal /src/resources/ewm-portals.conf
      tar -czf /out/ewm-${cpu}.tar.gz usr
    '';

  # NAME runs the driver lines SCRIPT in a machine with podman, a seat and a GPU.
  run =
    name: script:
    let
      machine = testers.runNixOSTest {
        inherit name;
        globalTimeout = 3600;
        qemu.package = callPackage ./qemu-virgl.nix { };
        nodes.machine = {
          services.seatd.enable = true;
          # QEMU offers an IPv6 address that reaches nothing, each download would wait for it to time out.
          networking.enableIPv6 = false;
          virtualisation = {
            podman.enable = true;
            cores = 8;
            memorySize = 6144;
            diskSize = 32768;
            qemu.options = [
              "-vga none"
              "-device virtio-vga-gl"
              "-display egl-headless"
            ];
          };
          systemd.targets.network-online.wantedBy = [ "multi-user.target" ];
        };
        testScript = ''
          machine.wait_for_unit("network-online.target")
          ${script}
        '';
      };
    in
    # The disk of the machine takes gigabytes, more than a temporary directory in memory holds.
    writeShellApplication {
      inherit name;
      text = ''
        tmp=''${XDG_CACHE_HOME:-$HOME/.cache}/${name}
        rm -rf "$tmp"
        mkdir -p "$tmp"
        trap 'rm -rf "$tmp"' EXIT
        env -u XDG_RUNTIME_DIR -u LD_LIBRARY_PATH -u DISPLAY WAYLAND_DISPLAY=egl-headless TMPDIR="$tmp" \
          ${machine.driver}/bin/nixos-test-driver "$@"
      '';
    };

  # The driver line that runs SCRIPT in a container of IMAGE with FLAGS.
  # The output of the container goes to the console, which the driver logs as it comes.
  container =
    {
      image,
      script,
      flags,
    }:
    ''
      machine.succeed(
          "podman run --network host --log-driver none --env DEBIAN_FRONTEND=noninteractive"
          " --volume ${writeText "script.sh" script}:/script:ro ${flags}"
          " ${image} sh -eu /script >&2",
          timeout=3000,
      )
    '';

in
{
  # The workflow passes the token, the releases URL of the repository and the tag.
  draft-release = writeShellApplication {
    name = "draft-release";
    runtimeInputs = [
      curl
      jq
    ];
    text = ''
      id=$(curl -sSf -H "Authorization: token $TOKEN" -H "Content-Type: application/json" \
        -d "{\"tag_name\": \"$GITHUB_REF_NAME\", \"draft\": true}" "$RELEASES" | jq .id)
      for file in "$@"; do
        curl -sSf -o /dev/null -H "Authorization: token $TOKEN" -F "attachment=@$file" "$RELEASES/$id/assets"
      done
    '';
  };

  packages = run "packages" ''
    machine.succeed("mkdir /out")
    machine.copy_from_host("ewm-x86_64.tar.gz", "/ewm-x86_64.tar.gz")
    ${lib.concatStrings (
      lib.mapAttrsToList (
        family:
        { file, build, ... }:
        container {
          image = images.${family};
          script = build;
          flags = "--rm --volume /ewm-x86_64.tar.gz:/ewm-x86_64.tar.gz:ro --volume ${../distros}:/distros:ro --volume /out:/out";
        }
        + ''
          machine.copy_from_machine("/out/${file}")
        ''
      ) families
    )}
  '';
}
// lib.mapAttrs' (
  cpu: names:
  lib.nameValuePair "bundle-${cpu}" (
    run "bundle-${cpu}" ''
      machine.succeed("mkdir /out")
      ${container {
        image = images.debian;
        script = compile cpu names + stage cpu names;
        flags = "--rm --env CARGO_TARGET_DIR=/target --volume ${src}:/src:ro --volume /out:/out";
      }}
      machine.copy_from_machine("/out/ewm-${cpu}.tar.gz")
    ''
  )
) architectures
//
  lib.mapAttrs'
    (
      name:
      {
        install,
        file ? null,
        ...
      }:
      lib.nameValuePair "distro-test-${name}" (
        run "distro-test-${name}" ''
          ${lib.optionalString (file != null) ''machine.copy_from_host("${file}", "/${file}")''}
          ${container {
            image = images.${name};
            script = install;
            flags = "--name installed --volume ${
              if file != null then "/${file}:/${file}" else "${src}:/src"
            }:ro";
          }}
          machine.succeed("podman commit installed installed >&2")

          # PipeWire refuses root, hence a user, who reaches the seat of the machine. RealtimeKit
          # answers nobody in a container, and the portal would wait for it.
          # The package and the test file are all of EWM that the container sees, the source too on Gentoo.
          machine.succeed(
              "chmod o+rw /run/seatd.sock",
              "podman run --detach --name session --systemd=always --privileged"
              " --volume /run/seatd.sock:/seatd.sock --env SEATD_SOCK=/seatd.sock --env LIBSEAT_BACKEND=seatd"
              " --volume ${../tests/ewm-distro-tests.el}:/ewm-distro-tests.el:ro --env XDG_RUNTIME_DIR=/run/user/1100"
              " installed sh -c 'systemctl mask rtkit-daemon.service && exec /usr/lib/systemd/systemd'",
          )

          def session(command, flags="--user alice"):
              return f"podman exec {flags} session {command}"

          def check(form):
              """Evaluate FORM in the session, a check that returns its PASS line or signals."""
              out = machine.succeed(session(f"emacsclient --eval '{form}'"), timeout=120)
              print(out)
              assert out.startswith('"PASS '), f"{form}: {out!r}"

          try:
              machine.succeed(session("useradd --create-home --uid 1100 alice", ""))
              machine.wait_until_succeeds(session("loginctl enable-linger alice", ""), timeout=120)
              machine.wait_until_succeeds(session("systemctl --user is-active default.target"), timeout=120)
              machine.succeed(session("ewm-session", "--user alice --detach"))
              machine.wait_until_succeeds(session("emacsclient --eval '(load \"/ewm-distro-tests.el\")'"), timeout=120)
              check("(ewm-distro-tests-run)")
              check("(ewm-distro-tests-cast)")
              # The portal takes the cast from its GNOME backend, which takes it from EWM.
              check("(ewm-distro-tests-portal)")
          finally:
              machine.execute(session("journalctl --no-pager >&2", ""))
        ''
      )
    )
    (
      families
      // {
        inherit gentoo;
        ubuntu = families.debian;
      }
    )
