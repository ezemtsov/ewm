# Emacs with the native Wayland (pwayl) + Skia rendering backend.
#
# Built from the ezemtsov/emacs `wayland-<release>` branch: Emacs plus the
# pwayl window system and Skia renderer, on top of nixpkgs' emacs31 build.
{
  lib,
  emacs31,
  fetchgit,
  autoconf,
  automake,
  wayland-scanner,
  fontconfig,
  freetype,
  giflib,
  libjpeg,
  libpng,
  libtiff,
  librsvg,
  skia,
  libepoxy,
  wayland,
  wayland-protocols,
  libxkbcommon,
  libgbm,
  libdrm,
  release ? "31",
}:
let
  source = {
    "31" = {
      version = "31.2";
      rev = "fa67b70dcc68471587b3d3b2e7e1baf0458e4bbc";
      hash = "sha256-ghVXazgKZaxpvC9jHIl7XaKeJ+YgpoB74r22Zumb30U=";
    };
    "32" = {
      version = "32.0.50";
      rev = "634a780b39ef80c866a49ef74967952e85dd8620";
      hash = "sha256-jvB9TAjGwokRF7ZFGCrJyuEYQbvKuS/rX/URavgaB2g=";
    };
  }.${release};
in
(emacs31.override {
  withX = false;
  withCairo = false;
  withGTK3 = false;
  withPgtk = false;
  withXwidgets = false;
  withToolkitScrollBars = false;
}).overrideAttrs (old: {
  pname = "emacs${release}-pwayl";
  inherit (source) version;

  src = fetchgit {
    url = "https://codeberg.org/ezemtsov/emacs.git";
    inherit (source) rev hash;
  };

  # Both branches already carry these fixes; nixpkgs' backports no longer apply.
  patches = lib.filter
    (p: !lib.any (name: lib.hasSuffix name (toString p))
       [ "CVE-2024-53920.patch" "CVE-2026-108976.patch"
         "fix-arbitrary-code-execution-in-dot-dir-locals-dot-el-handling.patch" ])
    old.patches;

  # Drop the image opt-outs the bare (no-GTK) build inherits, then turn the
  # backends and image support we want back on.
  configureFlags =
    lib.filter
      (flag: !(lib.elem flag [ "--without-gif" "--without-jpeg" "--without-png" "--without-tiff" ]))
      (old.configureFlags or [])
    ++ [
      "--with-rsvg"
      "--with-pwayl"
      "--with-skia"
      "--with-gif"
      "--with-jpeg"
      "--with-png"
      "--with-tiff"
    ];

  buildInputs = old.buildInputs ++ [
    fontconfig
    freetype
    giflib
    libjpeg
    libpng
    libtiff
    librsvg
    skia
    libepoxy
    wayland
    wayland-protocols
    libxkbcommon
    libgbm
    libdrm
  ];

  nativeBuildInputs = old.nativeBuildInputs ++ [ autoconf automake wayland-scanner ];

  preConfigure = (old.preConfigure or "") + ''
    ./autogen.sh
  '';
})
