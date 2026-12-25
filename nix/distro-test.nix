# The bundle is built once for each architecture as the release ships it: the
# module, the Lisp and the session files under usr, where a package puts them.
# Then one test is mapped over distributions: in a container of each, unpack
# the bundle and start EWM in its own Emacs. A distribution is an image and the
# command that installs Emacs and the libraries there.
#
#   nix run .#bundle-ARCH             leaves ewm-ARCH.tar.gz in the directory
#   nix run .#distro-test-NAME        reads ewm-x86_64.tar.gz from there
#   nix run .#draft-release FILE...   attaches them to a draft release, in the workflow
#
# The aarch64 bundle is cross-compiled and never run.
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
  distros = {
    arch = {
      image = "docker.io/library/archlinux:latest";
      setup = ''
        pacman -Syu --noconfirm --needed emacs-wayland \
          glib2 libinput libpipewire libxkbcommon mesa seatd systemd-libs wayland
      '';
    };

    debian = {
      image = "docker.io/library/debian:trixie";
      setup = ''
        apt-get update
        apt-get install -y --no-install-recommends emacs-pgtk \
          libegl1 libgbm1 libgl1-mesa-dri libglib2.0-0t64 libinput10 libpipewire-0.3-0 libseat1 libudev1 \
          libwayland-server0 libxkbcommon0
      '';
    };

    fedora = {
      image = "registry.fedoraproject.org/fedora:latest";
      setup = ''
        dnf install -y emacs \
          glib2 libinput libseat libwayland-server libxkbcommon mesa-dri-drivers mesa-libEGL mesa-libgbm \
          pipewire-libs systemd-libs
      '';
    };

    ubuntu = {
      image = "docker.io/library/ubuntu:26.04";
      setup = ''
        apt-get update
        apt-get install -y --no-install-recommends emacs-pgtk \
          libegl1 libgbm1 libgl1-mesa-dri libglib2.0-0t64 libinput10 libpipewire-0.3-0 libseat1 libudev1 \
          libwayland-server0 libxkbcommon0
      '';
    };
  };

  test = ''
    tar -xzf /ewm-x86_64.tar.gz -C /
    ewm -l /ewm-distro-tests.el -f ewm-distro-tests-run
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
  build =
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

  # NAME runs SCRIPT in a container of IMAGE with FLAGS, between the driver lines BEFORE and AFTER.
  run =
    name:
    {
      image,
      script,
      flags ? "",
      before ? "",
      after ? "",
    }:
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
        # The output of the container goes to the console, which the driver logs as it comes.
        testScript = ''
          machine.wait_for_unit("network-online.target")
          ${before}
          machine.succeed(
              "podman run --rm --network host --log-driver none --env DEBIAN_FRONTEND=noninteractive"
              " --volume ${writeText "${name}.sh" script}:/script:ro ${flags}"
              " ${image} sh -eu /script >&2",
              timeout=3000,
          )
          ${after}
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
}
// lib.mapAttrs' (
  cpu: names:
  lib.nameValuePair "bundle-${cpu}" (
    run "bundle-${cpu}" {
      image = distros.debian.image;
      script = build cpu names + stage cpu names;
      flags = "--env CARGO_TARGET_DIR=/target --volume ${src}:/src:ro --volume /out:/out";
      before = ''machine.succeed("mkdir /out")'';
      after = ''machine.copy_from_machine("/out/ewm-${cpu}.tar.gz")'';
    }
  )
) architectures
// lib.mapAttrs' (
  name:
  { image, setup }:
  lib.nameValuePair "distro-test-${name}" (
    run "distro-test-${name}" {
      inherit image;
      script = setup + test;
      # The seat and the devices of the machine. The bundle and the test file are all of EWM that the container sees.
      flags = lib.concatStringsSep " " [
        "--privileged"
        "--volume /run/seatd.sock:/run/seatd.sock"
        "--volume /run/udev:/run/udev:ro"
        "--volume /ewm-x86_64.tar.gz:/ewm-x86_64.tar.gz:ro"
        "--volume ${../tests/ewm-distro-tests.el}:/ewm-distro-tests.el:ro"
        "--env LIBSEAT_BACKEND=seatd"
        "--env XDG_RUNTIME_DIR=/tmp"
      ];
      before = ''machine.copy_from_host("ewm-x86_64.tar.gz", "/ewm-x86_64.tar.gz")'';
    }
  )
) distros
