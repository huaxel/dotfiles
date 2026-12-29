{
  description = "Juan's cross-platform user environment";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # System layer for the Mac: system.defaults, Homebrew/MAS state, launchd.
    # Home Manager still owns the user environment; this only adds the macOS
    # system half on top of the existing standalone profile.
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # nixgl wraps Noctalia so nix OpenGL apps run on this Arch host's mesa.
    # Kept as an explicit input so it's available, but not pulled into the
    # flake evaluation graph for Darwin or non-Vulkan builds — the wrapper is
    # only referenced from fram's module and legacyPackages.
    nixgl.url = "github:guibou/nixGL/b6105297e6f0cd041670c3e8628394d4ee247ed5";

    # Noctalia v5 desktop shell for the fram niri experiment.
    # No `inputs.nixpkgs.follows` on purpose: upstream docs say following
    # disables their binary cache, which avoids compiling locally.
    noctalia.url = "github:noctalia-dev/noctalia";

    # Rex terminal multiplexer (preview channel); ships a home-manager module
    # that installs the package and runs the personal server as a user unit.
    rex.url = "https://pkgs.superlogical.com/rex/nix/preview.tar.gz";

    # Aurora NixOS: kernel, drivers, firmware and audio for Apple Silicon Macs.
    # Pin the testing channel and deliberately do NOT make its nixpkgs follow
    # ours: the hardware module uses Aurora's binary-cached kernel/Mesa built
    # against Aurora's locked nixpkgs. The host imports nixosModules.hardware
    # (bring-your-own-nixpkgs) so the rest of the system stays on this flake's
    # nixpkgs and shares one package set with Home Manager.
    aurora.url = "github:aurora-silicon/nixos-aurora/channel-testing";
  };

  outputs = { self, nixpkgs, nixos-wsl, home-manager, sops-nix, nixgl, noctalia, rex, nix-darwin, aurora, ... }:
    let
      # Darwin-only fixes for upstream packages broken by nixpkgs' clang 23.
      dotfilesOverlay = import ./pkgs/overlays.nix;

      systems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ];

      mkAnsiblePlaybookApp = system:
        let ansible = nixpkgs.legacyPackages.${system}.ansible;
        in {
          type = "app";
          program = "${ansible}/bin/ansible-playbook";
          meta.description = "Pinned Ansible CLI for home-server operations";
        };

      mkHome = { system, profile, hostModule, extraModules ? [ ] }:
        home-manager.lib.homeManagerConfiguration {
          pkgs = import nixpkgs {
            inherit system;
            config.allowUnfree = true;
            overlays = [ dotfilesOverlay ];
          };
          extraSpecialArgs = {
            # Only fram (x86_64-linux) uses it; other hosts get null.
            # Lazy: never evaluated unless a host module references it.
            noctaliaPackage =
              if system == "x86_64-linux" && noctalia.packages ? x86_64-linux
              then noctalia.packages.x86_64-linux.default
              else null;
            # nixGL wrapper so nix OpenGL apps (Noctalia) run on this Arch
            # host's mesa. Linux-only: nixgl has no darwin packages.
            nixGLIntelPackage =
              if builtins.elem system [ "x86_64-linux" "aarch64-linux" ]
              then nixgl.packages.${system}.nixGLIntel
              else null;
          };
          modules = [
            # Lets `just nix-switch` refuse to activate another machine's key
            # over this one; see the host guard in the nix-switch recipe.
            { home.file.".config/host-profile".text = "${profile}\n"; }
            sops-nix.homeManagerModules.sops
            ./home/common.nix
            hostModule
          ] ++ extraModules;
        };

      # Minimal server-user profiles intentionally avoid the workstation
      # common module, its secrets, activation hooks, and developer toolchain.
      mkMinimalServerHome = { system, profile, rexHostname }:
        home-manager.lib.homeManagerConfiguration {
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ dotfilesOverlay ];
          };
          modules = [
            rex.homeManagerModules.default
            {
              home.file.".config/host-profile".text = "${profile}\n";
              # Both Debian profiles keep Bash as the account shell and hand
              # only an interactive SSH terminal to the pinned Nushell.
              home.file.".bash_login".source = ./config/server-ssh-login.bash;

              # Run the pinned Rex server as the personal service and expose
              # it through its own Tailscale node, not SSH. The Mac and other
              # clients connect to https://<rexHostname>.<tailnet>.ts.net.
              # sshGuard is off because ~/.ssh/config is not managed here.
              programs.rex = {
                enable = true;
                sshGuard = false;
              };
              services.rex = {
                enable = true;
                tailscale = {
                  enable = true;
                  hostname = rexHostname;
                };
              };
            }
            ./home/server-minimal.nix
          ];
        };

      mkMacbookAuroraSystem = extraModules: nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        modules = [
          { nixpkgs.overlays = [ dotfilesOverlay ]; }
          aurora.nixosModules.hardware
          ./nixos/maca-aurora/default.nix
          home-manager.nixosModules.home-manager
          {
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.backupFileExtension = "hm-backup";
            home-manager.users.juan = {
              imports = [
                sops-nix.homeManagerModules.sops
                rex.homeManagerModules.default
                ./nixos/maca-aurora/home-juan.nix
              ];
            };
          }
        ] ++ extraModules;
      };

      mkFramearchSystem = extraModules: nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          { nixpkgs.overlays = [ dotfilesOverlay ]; }
          # Named explicitly (not the directory) so the VM variant's own
          # `imports = [ ./default.nix ]` resolves to the same path and the
          # module system dedupes it instead of defining options twice.
          ./nixos/fram/default.nix
          home-manager.nixosModules.home-manager
          {
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.backupFileExtension = "hm-backup";
            home-manager.extraSpecialArgs = {
              noctaliaPackage = noctalia.packages.x86_64-linux.default;
              # nixGL wraps GL for hosts whose mesa is outside the store (Arch).
              # NixOS mesa is in the store, so no wrapper.
              nixGLIntelPackage = null;
            };
            home-manager.users.juan = {
              imports = [
                sops-nix.homeManagerModules.sops
                rex.homeManagerModules.default
                ./nixos/fram/home-juan.nix
              ];
            };
          }
        ] ++ extraModules;
      };

    in {
      # Standalone packages consumable from other flakes (`nix build
      # github:juanbenjumea/dotfiles#codexbar-cli`). Home profiles install the
      # same derivation through home/common.nix. codexbar-cli has no darwin
      # prebuilt, so that one stays Linux-only; funes and trufflehog are built
      # and run on maca as well.
      packages = nixpkgs.lib.genAttrs systems (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          custom = import ./pkgs { inherit pkgs; };
        in
        {
          funes = custom.funes;
          # nixpkgs trufflehog plus a wrapper that tolerates funes passing
          # `--no-update` itself; see pkgs/trufflehog.nix.
          trufflehog = custom.trufflehog;
        }
        // nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          codexbar-cli = custom.codexbar-cli;
        }
        # termctrl and browse are prebuilt agent tools pulled from npm platform
        # packages; each derivation throws for systems it has no binary for.
        // nixpkgs.lib.optionalAttrs
        (builtins.elem pkgs.stdenv.hostPlatform.system [
          "aarch64-darwin"
          "x86_64-linux"
        ]) {
          termctrl = custom.termctrl;
          browse = custom.browse;
        }
        # rift covers one more system than those two, so ask its own meta instead
        # of repeating the list: home/common.nix gates the profile the same way.
        // nixpkgs.lib.optionalAttrs
        (nixpkgs.lib.meta.availableOn pkgs.stdenv.hostPlatform custom.rift) {
          rift = custom.rift;
        });

      # Evaluation-only helper: `nix flake check` validates it without
      # compiling anything for hosts that never run it.
      legacyPackages.x86_64-linux.nixVulkanIntel =
        nixgl.packages.x86_64-linux.nixVulkanIntel;

      apps = nixpkgs.lib.genAttrs systems (system:
        {
          home-manager = {
            type = "app";
            program = "${home-manager.packages.${system}.default}/bin/home-manager";
            meta.description = "Locked Home Manager activation tool";
          };
          ansible-playbook = mkAnsiblePlaybookApp system;
        }
        // nixpkgs.lib.optionalAttrs (builtins.elem system [ "aarch64-darwin" "x86_64-darwin" ]) {
          darwin-rebuild = {
            type = "app";
            program = "${nix-darwin.packages.${system}.darwin-rebuild}/bin/darwin-rebuild";
            meta.description = "Locked nix-darwin rebuild tool";
          };
        });

      # Locked tooling for both CI variants. `just ci-public` validates
      # encrypted SOPS metadata without decrypting or needing an age key.
      devShells = nixpkgs.lib.genAttrs systems (system: let
        pkgs = import nixpkgs {
          inherit system;
          overlays = [ dotfilesOverlay ];
        };
        python = pkgs.python3.withPackages (ps: [ ps.pyyaml ]);
      in {
        ci = pkgs.mkShell {
          packages = with pkgs; [
            age # disposable keys for the secret-update fixture
            bun
            deno
            # A real Git binary, not the system one. On Darwin `/usr/bin/git` is
            # an xcselect shim that honours this shell's DEVELOPER_DIR, execs the
            # shell's `xcrun`, and lets xcrun re-resolve `git` through PATH. The
            # git-sweep fixture prepends its own `git` shim to PATH, so that
            # indirection loops the fixture into itself and the suite never ends.
            git
            # Provides the full-history secret scan (`just check-secret-history`);
            # without it the gate silently skips that step.
            gitleaks
            just
            jq
            luajit
            luau
            nodejs
            # The Windows checks (`check-windows`) AST-parse every tracked .ps1
            # and run two PowerShell suites; without pwsh they silently degrade
            # to static-only checks.
            powershell
            nushell
            python
            rsync
            shellcheck
            sops
            # `just check-ts` typechecks extensions and Roam plugins against the
            # declaration files of the installed runtimes (scripts/typecheck-ts.mjs).
            typescript
            worktrunk
          ];
        };
      });

      # Publish the activation packages themselves, not extra test derivations.
      # Also build the maca nix-darwin system closure on Darwin so `just ci`
      # catches a broken darwinConfigurations.maca before activation.
      checks = let
        homes = self.homeConfigurations;
        bySystem = builtins.groupBy (name: homes.${name}.pkgs.stdenv.hostPlatform.system)
          (builtins.attrNames homes);
        homeChecks = builtins.mapAttrs (_: names:
          nixpkgs.lib.genAttrs names (name: homes.${name}.activationPackage)) bySystem;
      in homeChecks // {
        aarch64-darwin = (homeChecks.aarch64-darwin or { }) // {
          maca-system = self.darwinConfigurations.maca.system;
        };
      };

      homeConfigurations = {
        "juan@fram" = mkHome {
          system = "x86_64-linux";
          profile = "juan@fram";
          hostModule = ./home/fram.nix;
        };
        "juan@winx" = mkHome {
          system = "x86_64-linux";
          profile = "juan@winx";
          hostModule = ./home/winx.nix;
          extraModules = [ rex.homeManagerModules.default ];
        };

        "juan@maca" = mkHome {
          system = "aarch64-darwin";
          profile = "juan@maca";
          hostModule = ./home/maca.nix;
        };

        "juan@rasp" = mkHome {
          system = "aarch64-linux";
          profile = "juan@rasp";
          hostModule = { }; # Headless; the shared baseline is sufficient.
        };

        "juan@leno" = mkMinimalServerHome {
          system = "x86_64-linux";
          profile = "juan@leno";
          rexHostname = "lenovo-lola-rex";
        };
        "juan@acer" = mkMinimalServerHome {
          system = "x86_64-linux";
          profile = "juan@acer";
          rexHostname = "acer-rex";
        };
      };

      # NixOS system for the physical workstation. The migration is staged:
      # this output builds and boots from its own partition while CachyOS stays
      # bootable; see docs/nixos-framearch-migration.md. It reuses the Home
      # Manager profile above with the two switches that only apply when NixOS
      # owns the system services (see nixos/fram/home-juan.nix).
      nixosConfigurations.fram = mkFramearchSystem [ ];

      # macOS system layer. `nix.enable = true` lets nix-darwin own the Nix
      # package, nix-daemon launchd unit, build users, and /etc/nix/nix.conf;
      # bootstrap.sh still supplies the initial Nix on a fresh Mac, then the
      # first darwin-switch transfers ownership. See docs/darwin-nix-goal.md
      # (W1).
      darwinConfigurations.maca = nix-darwin.lib.darwinSystem {
        system = "aarch64-darwin";
        modules = [
          ./darwin/maca.nix
          home-manager.darwinModules.home-manager
          ({ pkgs, ... }: {
            nixpkgs.overlays = [ dotfilesOverlay ];
            system.stateVersion = 7;
            system.primaryUser = "juanbenjumea";
            users.users.juanbenjumea.home = "/Users/juanbenjumea";
            nix.enable = true;
            nix.package = pkgs.nixVersions.latest;
            nix.settings.experimental-features = [ "nix-command" "flakes" ];
            nixpkgs.config.allowUnfree = true;
            home-manager.useGlobalPkgs = true;
            # Keep the standalone-style ~/.nix-profile layout: the login shell
            # and config/nushell/env.nu point there. useUserPackages = true moves
            # packages to /etc/profiles/per-user/$USER, which nushell does not
            # source from /etc/zshenv.
            home-manager.useUserPackages = false;
            home-manager.backupFileExtension = "hm-backup";
            home-manager.extraSpecialArgs = {
              noctaliaPackage = null;
              nixGLIntelPackage = null;
            };
            home-manager.users.juanbenjumea = {
              imports = [
                sops-nix.homeManagerModules.sops
                ./home/common.nix
                ./home/maca.nix
              ];
              home.file.".config/host-profile".text = "juan@maca\n";
            };
          })
        ];
      };

      # Use the same rolling nixpkgs snapshot for WSL and Home Manager.
      nixosConfigurations.winx = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs.wslModule = nixos-wsl.nixosModules.default;
        modules = [
          { nixpkgs.overlays = [ dotfilesOverlay ]; }
          ./nixos/winx/configuration.nix
          home-manager.nixosModules.home-manager
          {
            nixpkgs.config.allowUnfree = true;
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.backupFileExtension = "hm-backup";
            home-manager.users.juan = {
              imports = [
                sops-nix.homeManagerModules.sops
                rex.homeManagerModules.default
                ./home/common.nix
                ./home/winx.nix
              ];
              home.file.".config/host-profile".text = "juan@winx\n";
            };
          }
        ];
      };

      # Boot smoke test of the system layer; see nixos/fram/vm-test.nix.
      # Runs headless: `just nixos-vm`.
      nixosConfigurations.fram-vm = mkFramearchSystem [
        ./nixos/fram/vm-test.nix
        # Home Manager activation needs the sops age key, which a test VM does
        # not have (and must not be given). Keep the user module valid but
        # empty instead of pulling in the whole profile.
        {
          home-manager.users.juan = nixpkgs.lib.mkForce {
            home.username = "juan";
            home.homeDirectory = "/home/juan";
            home.stateVersion = "24.11";
          };
        }
      ];

      # NixOS on the MacBook Air 13" M5 (Aurora hardware stack, no Omarchy).
      # The Mac's Stage 1 boot chain is provisioned by the Aurora Installer;
      # nixosModules.hardware pulls Aurora's kernel/Mesa/audio/firmware into
      # this flake's nixpkgs. Sketch: not installed or booted yet; see
      # nixos/maca-aurora/README.md for the install sequence.
      nixosConfigurations.maca-aurora = mkMacbookAuroraSystem [ ];

      # QEMU smoke test without the Apple-only pieces; see
      # nixos/maca-aurora/vm-test.nix. Runs headless: `just aurora-vm`.
      nixosConfigurations.maca-aurora-vm = mkMacbookAuroraSystem [
        ./nixos/maca-aurora/vm-test.nix
      ];
    };
}
