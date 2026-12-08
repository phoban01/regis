{
  description = "regis — a safe Kubernetes cockpit for Rex";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.11";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "aarch64-darwin"
        "x86_64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAll (
        pkgs:
        let
          # Everything regis can drive. Only kubectl, fzf and jq are required;
          # the rest are used when present. regis puts this directory at the
          # *end* of PATH, so tools you already have installed win.
          tools = pkgs.buildEnv {
            name = "regis-tools";
            paths = with pkgs; [
              kubectl
              fzf
              jq
              k9s
              stern
              viddy
              bat
            ];
          };
        in
        {
          inherit tools;

          # The plugin directory itself, with its tools alongside. Link it to
          # ~/.config/rex/regis (see README) and it needs nothing else.
          default = pkgs.stdenvNoCC.mkDerivation {
            pname = "regis";
            version = "0.1.0";
            src = self;
            dontBuild = true;
            installPhase = ''
              mkdir -p $out
              cp -r init.lua bin shims shell $out/
              chmod +x $out/bin/* $out/shims/*
              patchShebangs $out/bin $out/shims
              ln -s ${tools} $out/tools
            '';
          };
        }
      );
    };
}
