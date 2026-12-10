{
  description = "LASP — Language-Agnostic Structural Parser";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
    }:
    flake-utils.lib.eachSystem
      [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ]
      (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          # Single source of truth for the version: build.zig.zon (semver).
          # build.zig.zon is ZON, not TOML, so extract the version with a line match.
          version =
            let
              zonLines = builtins.filter builtins.isString (
                builtins.split "\n" (builtins.readFile ./build.zig.zon)
              );
              versionMatches = builtins.filter (m: m != null) (
                map (line: builtins.match "[[:space:]]*[.]version = \"([^\"]+)\".*" line) zonLines
              );
            in
            builtins.head (builtins.head versionMatches);
          # Hermetic version facts from the flake revision (no git in the
          # sandbox). `dirtyRev` is present for a dirty git source; `rev` for a
          # clean one; both absent for tarball-like sources.
          versionCommit =
            if self ? dirtyRev then builtins.substring 0 7 self.dirtyRev
            else if self ? rev then builtins.substring 0 7 self.rev
            else null;
          versionDirty =
            if self ? dirtyRev then true else false;
          # The tag fact is NOT derivable from flake `self` metadata (no tag
          # names are exposed), so it is a deliberate, maintainer-supplied
          # signal: `gitTagged` defaults to false (dev) and is set true only by
          # the dedicated `packages.released` output. The clean-tree and
          # changelog-match conditions are still enforced in build.zig, so a
          # dirty or mismatched `.#released` build still reports dev.
          mkGitArgs = gitTagged:
            if versionCommit == null then ""
            else "-Dgit_commit=${versionCommit} -Dgit_dirty=${if versionDirty then "true" else "false"} -Dgit_tagged=${if gitTagged then "true" else "false"}";
          mkLasp = { gitTagged ? false }:
            pkgs.stdenv.mkDerivation {
              pname = "lasp";
              inherit version;
              src = ./.;

              nativeBuildInputs = [ pkgs.zig_0_16 ];

              dontConfigure = true;

              buildPhase = ''
                runHook preBuild
                zig build -Doptimize=ReleaseSafe ${mkGitArgs gitTagged} \
                  --cache-dir $(pwd)/.zig-cache \
                  --global-cache-dir $(pwd)/.zig-global-cache \
                  --prefix $out
                runHook postBuild
              '';

              # zig build --prefix already populated $out.
              installPhase = ''
                runHook preInstall
                runHook postInstall
              '';
            };
        in
        {
          packages = {
            default = mkLasp { gitTagged = false; };
            lasp = self.packages.${system}.default;
            released = mkLasp { gitTagged = true; };
          };

          apps.default = {
            type = "app";
            program = "${self.packages.${system}.default}/bin/lasp";
          };

          devShells.default = pkgs.mkShell {
            buildInputs = [
              pkgs.zig_0_16
              pkgs.graphviz
              # Quint model checker for the region-rule models; the package
              # brings its own Apalache and JRE.
              pkgs.quint
              # Alloy 6 relational and temporal model checker.
              pkgs.alloy6
              # Python for agent scripts that inspect grammar TOML: tomllib
              # (stdlib) reads, tomlkit writes while keeping comments and order.
              (pkgs.python3.withPackages (ps: [ ps.tomlkit ]))
            ];
          };

          formatter = pkgs.nixfmt-tree;
        }
      );
}
