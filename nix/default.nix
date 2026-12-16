{ pkgs ? import <nixpkgs> {}
, withScreencastSupport ? true
, emacsPackage ? pkgs.emacs-pgtk
}:

let
  inherit (pkgs) lib;
  inherit (pkgs) rustPlatform pkg-config;
  inherit (pkgs) glib libdisplay-info_0_3 libdrm libgbm libglvnd libinput libxkbcommon pipewire seatd systemd wayland;

  gitTrackedFiles = lib.fileset.gitTracked ./..;

  inherit ((lib.importTOML ../compositor/Cargo.toml).package) version;

  # Rust compositor core - only rebuilds when compositor/ changes
  ewm-core = rustPlatform.buildRustPackage {
    pname = "ewm-core";
    inherit version;

    src = lib.fileset.toSource {
      root = ./../compositor;
      fileset = lib.fileset.intersection gitTrackedFiles ./../compositor;
    };

    cargoLock = {
      lockFile = ./../compositor/Cargo.lock;
      outputHashes = {
        "smithay-0.7.0" = "sha256-UuA5hK8vJfn4cO5m4C7RuUF9H6uvi6MTrFpBBGbAJuk=";
        "elisp-0.0.1" = "sha256-b1rAcltoVtGWjoQYRmIZjgJ3rX8fZiVxAncEQXBP96A=";
        "elisp-emacs-0.0.1" = "sha256-b1rAcltoVtGWjoQYRmIZjgJ3rX8fZiVxAncEQXBP96A=";
      };
    };

    strictDeps = true;

    nativeBuildInputs = [
      pkg-config
      rustPlatform.bindgenHook
    ];

    buildInputs = [
      glib # For GIO (XDG app enumeration)
      libdisplay-info_0_3 # EDID parsing for monitor make/model
      libdrm
      libgbm
      libglvnd # For libEGL
      libinput
      libxkbcommon
      seatd
      systemd # For libudev
      wayland
    ] ++ lib.optional withScreencastSupport pipewire;

    buildFeatures = lib.optional withScreencastSupport "screencast";
    buildNoDefaultFeatures = true;

    env = {
      # Force linking with libEGL and libwayland-client
      # so they can be discovered by dlopen()
      RUSTFLAGS = toString (
        map (arg: "-C link-arg=" + arg) [
          "-Wl,--push-state,--no-as-needed"
          "-lEGL"
          "-lwayland-client"
          "-Wl,--pop-state"
        ]
      );
    };

    postInstall = ''
      mkdir -p $out/share/emacs/site-lisp
      ln -s $out/lib/libewm_core.so $out/share/emacs/site-lisp/ewm-core.so
    '';

    doCheck = false;
  };

  etcFiles = lib.fileset.toSource {
    root = ./../etc;
    fileset = lib.fileset.intersection gitTrackedFiles ./../etc;
  };

in
emacsPackage.pkgs.trivialBuild {
  pname = "ewm";
  inherit version;
  src = lib.fileset.toSource {
    root = ./../lisp;
    fileset = lib.fileset.intersection gitTrackedFiles ./../lisp;
  };
  packageRequires = [ ewm-core ];
  turnCompilationWarningToError = true;
  passthru.module = "${./service.nix}";
  postInstall = ''
    cp -r ${etcFiles} $out/etc
  '';

  meta = {
    description = "Emacs Wayland Manager - Wayland compositor for Emacs";
    homepage = "https://github.com/ezemtsov/ewm";
    license = lib.licenses.gpl3Plus;
    platforms = lib.platforms.linux;
    mainProgram = "ewm-emacs";
  };
}
