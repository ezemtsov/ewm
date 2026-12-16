{
  description = "EWM - Emacs Wayland Manager";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      perSystem =
        f:
        nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (
          system: f (nixpkgs.legacyPackages.${system}.extend self.overlays.default)
        );
    in
    {
      overlays.default = import ./nix/overlay.nix;

      nixosModules.default = import ./nix/service.nix;

      packages = perSystem (
        pkgs:
        let
          # Run outside the sandbox, see nix/vm-test.nix.
          session-test-pgtk = pkgs.callPackage ./nix/vm-test.nix { };
        in
        {
          default = pkgs.ewm;
          inherit (pkgs) emacs31-pwayl emacs32-pwayl;
          inherit session-test-pgtk;
          session-test-pwayl = session-test-pgtk.override { emacsPackage = pkgs.emacs31-pwayl; };
          session-test-pwayl32 = session-test-pgtk.override { emacsPackage = pkgs.emacs32-pwayl; };
        }
        // pkgs.callPackage ./nix/distro-test.nix { src = self; }
      );

      checks = perSystem (pkgs: {
        ewm-pgtk = pkgs.ewm;
        ewm-pwayl = pkgs.ewm.override { emacsPackage = pkgs.emacs31-pwayl; };
        ewm-pwayl32 = pkgs.ewm.override { emacsPackage = pkgs.emacs32-pwayl; };
      });

      devShells = perSystem (
        pkgs:
        let
          shell = packages: import ./shell.nix { inherit pkgs packages; };
        in
        {
          default = shell [ ];
          # rustfmt stays out of shell.nix, where the rustup nightly provides it.
          ci = shell [ pkgs.rustfmt ];
          ci-pgtk = shell [ pkgs.emacs-pgtk ];
          ci-pwayl = shell [ pkgs.emacs31-pwayl ];
          ci-pwayl32 = shell [ pkgs.emacs32-pwayl ];
        }
      );
    };
}
