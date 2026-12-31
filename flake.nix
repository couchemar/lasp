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
          # Vendored build.zig.zon dependencies for the networkless Nix
          # sandbox: a zon2nix-style linkFarm passed to zig via --system in
          # mkLasp below. Entry names are the zig package cache directory
          # names (package name, version and zon hash, from build.zig.zon);
          # keep URLs, hashes and entry names in sync with build.zig.zon.
          zigDeps = pkgs.linkFarm "zig-packages" [
            {
              name = "minish-0.4.0-SQtSTf4pAwD_cAeVB-_rEHWmgovGY-yaCGjX9hpVKxKH";
              path = pkgs.fetchzip {
                url = "https://github.com/CogitatorTech/minish/archive/dc49fbe5de746c4562379e31d752c31cb804f1d1.tar.gz";
                hash = "sha256-vDDesh6I28+hUbmd0EFuHUHwS3aJ83enPPfFhZbfClM=";
              };
            }
            {
              name = "toml-0.1.16-MHnShwN5GQBYxI1w_gSsmUnNFOSD01kD32H2auSV9yM0";
              path = pkgs.fetchzip {
                url = "https://gitlab.com/devnw/zig/toml/-/archive/204bdeec0e88caaeb23876ab9746b31a6f633711/toml-204bdeec0e88caaeb23876ab9746b31a6f633711.tar.gz";
                hash = "sha256-CFwTkg9iCrv8/QWtH/1NH9urbJsXIfNgXUH94p+wRtw=";
              };
            }
            {
              # Transitive dep of toml (its build.zig.zon), git-pinned there.
              name = "thread_pool-0.2.11-11B1Bk2GegC5mn18xNrkmF0lMrgrWqijO7PXmftrkuSe";
              path = pkgs.fetchgit {
                url = "https://gitlab.com/devnw/zig/thread-pool.git";
                rev = "666b7ac0cc8b92d5773df5e79ea4fd421bd77e99";
                hash = "sha256-BPFNw6uoL0N4DaoAyE5xf3i/r9j3trFiTeb2BPg9eFg=";
              };
            }
          ];
          # Dev-shell Python. On aarch64-darwin, mlx is the official PyPI
          # wheel: nixpkgs builds mlx with MLX_BUILD_METAL off (the `metal`
          # compiler is not open source), so it runs on the CPU only. The
          # mlx and mlx-metal wheels go into one output because core.so finds
          # libmlx.dylib through @loader_path/lib. mlx-lm from nixpkgs picks
          # this mlx up through packageOverrides. Bump both wheels together
          # (mlx requires mlx-metal of the same version).
          mlxVersion = "0.32.4";
          devPython = pkgs.python3.override {
            packageOverrides =
              pyself: pysuper:
              pkgs.lib.optionalAttrs (system == "aarch64-darwin") {
                mlx =
                  assert pyself.python.pythonVersion == "3.14";
                  pyself.buildPythonPackage {
                    pname = "mlx";
                    version = mlxVersion;
                    format = "wheel";
                    src = pkgs.fetchurl {
                      url = "https://files.pythonhosted.org/packages/99/2f/ed874a2de4ad30b47f27960373880aa24b53d8963ea81125e12e460340c2/mlx-${mlxVersion}-cp314-cp314-macosx_14_0_arm64.whl";
                      hash = "sha256-8ebvRB4eLOVBWQIqj6VZf46k96zyeHUgScT3dLvQUB0=";
                    };
                    metalWheel = pkgs.fetchurl {
                      url = "https://files.pythonhosted.org/packages/77/24/7e5b7ed5d28abacab4577c7a8dd1fca6e9058504f5f95ae4333c09420e2e/mlx_metal-${mlxVersion}-py3-none-macosx_14_0_arm64.whl";
                      hash = "sha256-gBmy22IlmSZ9ZswWiy8Nv1r5KXkKbDs5E+AOq8QqeUc=";
                    };
                    nativeBuildInputs = [ pkgs.unzip ];
                    postInstall = ''
                      unzip -q -o $metalWheel -d $out/${pyself.python.sitePackages}
                    '';
                    # Stripping would invalidate the wheels' code signatures.
                    dontStrip = true;
                    # mlx-metal is installed into this output, not as a separate package.
                    dontCheckRuntimeDeps = true;
                    pythonImportsCheck = [ "mlx.core" ];
                  };
              };
          };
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
                  --system ${zigDeps} \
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
              # mlx and mlx-lm (Apple Silicon only) for tools/commit_msg.sh;
              # mlx is the PyPI wheel with Metal (see devPython).
              (devPython.withPackages (
                ps:
                [ ps.tomlkit ps.numpy ps.tokenizers ps.safetensors ]
                ++ pkgs.lib.optionals (system == "aarch64-darwin") [ ps.mlx ps.mlx-lm ]
              ))
            ];
          };

          formatter = pkgs.nixfmt-tree;
        }
      );
}
