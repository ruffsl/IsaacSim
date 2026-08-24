# SPDX-FileCopyrightText: Copyright (c) 2026 Isaac Sim Nix flake contributors. All rights reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
# http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# Isaac Sim is built on top of a closed-source, prebuilt foundation that
# `./build.sh` downloads with packman (Kit SDK, PhysX, CUDA, premake, a bundled
# CPython). Those ELF binaries hard-code an Ubuntu-style FHS layout, and the
# build itself is impure (packman CDN, PyPI, the extension registry), so this
# flake ships a *development environment* rather than a hermetic derivation:
# `isaacsim-fhs` is a bubblewrap FHS sandbox in which the whole build and run
# pipeline behaves as it would on Ubuntu.
#
# Usage model: `direnv allow` enters `devShells.default`, a plain shell that
# only puts `isaacsim-fhs` and the ISAAC_SIM_* / PM_PACKAGES_ROOT variables on
# your (fish, zsh, ...) shell; the sandbox is entered per command, e.g.
# `isaacsim-fhs ./build.sh --release` or bare `isaacsim-fhs` for a shell in it.
{
  description = "Isaac Sim development environment for NixOS (FHS sandbox + gcc 11)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # repo.toml pins version_check_gcc_version = "11.*.*". gcc11 was dropped
    # after nixos-25.05, which is therefore the newest branch still carrying it.
    nixpkgs-gcc11.url = "github:NixOS/nixpkgs/nixos-25.05";
  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-gcc11,
    }:
    let
      # Isaac Sim only ships linux-x86_64 (and aarch64 Jetson) artifacts; this
      # flake deliberately targets x86_64-linux only.
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      old = import nixpkgs-gcc11 { inherit system; };

      # Shared default so the sandbox and the outer dev shell agree on where
      # packman keeps its (tens of GB) package cache.
      pmPackagesRootDefault = "\${PM_PACKAGES_ROOT:-\${XDG_CACHE_HOME:-$HOME/.cache}/packman}";

      # Kit's "open in terminal" affordances and a few xdg-utils code paths look
      # for `x-terminal-emulator`, a Debian alternatives name that does not
      # exist on NixOS. Honour $TERMINAL, fall back to xterm.
      xTerminalEmulator = pkgs.writeShellScriptBin "x-terminal-emulator" ''
        exec "''${TERMINAL:-${pkgs.xterm}/bin/xterm}" "$@"
      '';

      # GNU coreutils builds `arch` only when it is named in
      # --enable-install-program, and nixpkgs never does, so no coreutils
      # output in nixpkgs contains it (checked: coreutils, coreutils-full,
      # util-linux). `premake5-isaacsim.lua:340` does
      # `io.popen("arch"):read("*l")` to name the `_build/linux-<arch>`
      # directory when it emits the per-extension `tests/*.sh` wrappers, so
      # without it project generation dies with "attempt to concatenate a nil
      # value (local 'arch')". GNU `arch` is exactly `uname -m`.
      archShim = pkgs.writeShellScriptBin "arch" ''
        exec ${pkgs.coreutils}/bin/uname -m
      '';

      # Everything this repo compiles gets a DT_RUNPATH ending in gcc 11.5's
      # own lib directory -- nixpkgs' cc-wrapper always appends it -- and that
      # libstdc++.so.6 stops at GLIBCXX_3.4.29. Ubuntu 22.04 instead installs
      # the GCC 12 runtime alongside its gcc-11, so binaries built there can
      # dlopen prebuilt libraries needing GLIBCXX_3.4.30+. The bundled ROS 2
      # stack is exactly that case: `exts/isaacsim.ros2.core/bin/
      # isaacsim.ros2.core.check` (built here, gcc 11) dlopens
      # `exts/isaacsim.ros2.core/<distro>/lib/libspdlog.so` (built on Ubuntu)
      # and fails with "version `GLIBCXX_3.4.30' not found", which is what
      # turns into "ROS2 Bridge startup failed" on NixOS.
      #
      # DT_RUNPATH is searched *after* LD_LIBRARY_PATH, so a directory holding
      # nothing but the newer libstdc++/libgcc_s, first on LD_LIBRARY_PATH,
      # restores Ubuntu's behaviour. Keeping it to those two files is the
      # point: LD_LIBRARY_PATH also outranks the `$ORIGIN` RUNPATH that kit/kit
      # and every Kit extension rely on, so a broader directory here would
      # shadow Kit's own bundled libraries. Nothing under `_build/` ships a
      # libstdc++/libgcc_s of its own, so these two shadow nothing.
      cxxRuntimeShim = pkgs.runCommand "isaacsim-cxx-runtime-shim" { } ''
        mkdir -p $out/lib
        ln -s ${pkgs.stdenv.cc.cc.lib}/lib/libstdc++.so.6 $out/lib/libstdc++.so.6
        ln -s ${pkgs.stdenv.cc.cc.lib}/lib/libgcc_s.so.1 $out/lib/libgcc_s.so.1
      '';

      isaacFHS = pkgs.buildFHSEnv {
        name = "isaacsim-fhs";
        runScript = "bash";
        # Tear the sandbox down with its parent so a killed build.sh cannot
        # leave a stray bwrap around.
        dieWithParent = true;
        # chdirToPwd defaults to true: `isaacsim-fhs ./build.sh` runs in the
        # directory you invoked it from, which is what every repo script wants.

        targetPkgs =
          ps:
          [
            # --- C++ runtime ------------------------------------------------
            # Listed ahead of the gcc 11 toolchain on purpose: buildFHSEnv
            # resolves /usr/lib collisions in list order, and several prebuilt
            # Kit/PhysX .so files want a newer GLIBCXX_3.4.3x than gcc 11.5
            # ships. This also supplies libgomp.so.1 (there is no top-level
            # `libgomp` attribute in nixpkgs).
            ps.stdenv.cc.cc.lib

            # --- Toolchain --------------------------------------------------
            # gcc 11 comes from the pinned older nixpkgs; it must precede any
            # other provider of bin/gcc so `gcc`, `g++`, `cc` and `c++` on the
            # sandbox PATH are 11.5.x. binutils is taken from the same channel
            # to keep the whole toolchain from one era.
            old.gcc11
            old.binutils
            ps.gnumake
          ]
          ++ (with ps; [
            # --- Fetching / VCS / archives ----------------------------------
            curl
            git
            git-lfs
            unzip
            zip
            cacert

            # --- Basic userland the repo scripts shell out to ---------------
            coreutils
            which
            file
            util-linux

            # --- packman's bootstrap CPython 3.10 needs libcrypt.so.1, which
            # modern glibc no longer provides.
            libxcrypt-legacy

            # --- Common runtime deps of the prebuilt binaries ---------------
            zlib
            openssl
            glib
            nghttp2
            icu

            # --- Graphics ---------------------------------------------------
            # No `mesa` here on purpose: it installs ~13 Vulkan ICD manifests
            # under the sandbox's XDG_DATA_DIRS, which makes the loader
            # advertise a phantom llvmpipe/lavapipe "GPU" alongside the real
            # one. Vulkan is pinned to the NVIDIA ICD in `profile` below, which
            # also neutralises the copies NixOS keeps in /run/opengl-driver.
            libglvnd # == pkgs.libGL
            vulkan-loader
            vulkan-tools
            libGLU

            # --- X11 / desktop ----------------------------------------------
            # (nixpkgs renamed the xorg.* set to flat lowercase attributes)
            libx11
            libxext
            libxrandr
            libxcursor
            libxi
            libxt
            libsm
            libice
            libxcb
            libxkbcommon
            fontconfig
            freetype
            libdrm
            # The 2.13 series, not the default `libxml2` (2.15): libxml2 bumped
            # its soname from libxml2.so.2 to libxml2.so.16 in 2.14, and the
            # prebuilt Kit extensions were linked on Ubuntu against .so.2 --
            # omni.kit.asset_converter's native bindings fail to dlopen with
            # "libxml2.so.2: cannot open shared object file", which then
            # cascades into every asset importer/exporter/converter extension
            # (mjcf.ui, dgn, gsplat, hoops, jt, asset_exporter, ...). Nothing in
            # this stack asks for .so.16, so 2.13 replaces rather than joins it.
            libxml2_13
            libbsd
            xdg-utils
            xterm
          ])
          ++ [
            xTerminalEmulator
            archShim
          ];

        # Appended to the sandbox's /etc/profile, which every entry sources.
        # That file rewrites PATH, XDG_DATA_DIRS and LOCALE_ARCHIVE on entry, so
        # anything that has to survive entering the sandbox belongs here rather
        # than in the outer dev shell.
        profile = ''
          # Pin Vulkan to the host's NVIDIA ICD.
          #
          # buildFHSEnv's /etc/profile puts /run/opengl-driver/share on
          # XDG_DATA_DIRS, and on NixOS that directory carries the full set of
          # Mesa ICD manifests right next to nvidia_icd.json -- so the loader
          # advertises a phantom llvmpipe "GPU" even though `mesa` is
          # deliberately absent from targetPkgs above. The additive
          # VK_ADD_DRIVER_FILES cannot fix that (it only makes the loader
          # enumerate the NVIDIA ICD twice: once from the variable, once from
          # the directory scan), so the exclusive form is used to give Kit a
          # clean single-device enumeration. Export VK_DRIVER_FILES yourself
          # before entering the sandbox to override.
          export VK_DRIVER_FILES="''${VK_DRIVER_FILES:-/run/opengl-driver/share/vulkan/icd.d/nvidia_icd.json}"

          # No *general* LD_LIBRARY_PATH: the sandbox's /etc/ld.so.conf already
          # ends with /run/opengl-driver/lib, so libcuda.so.1 /
          # libGLX_nvidia.so.0 resolve against the host driver without help,
          # and a broad LD_LIBRARY_PATH would outrank the `$ORIGIN` RUNPATH
          # Kit uses for its own bundled libraries. The single entry that has
          # to be here is the two-file C++ runtime shim (see its comment
          # above); `setup_ros_env.sh` appends the bundled ROS 2 library
          # directory to whatever this variable already holds.
          export LD_LIBRARY_PATH="${cxxRuntimeShim}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

          export PM_PACKAGES_ROOT="${pmPackagesRootDefault}"
          export ISAAC_SIM_SRC="''${ISAAC_SIM_SRC:-$PWD}"
          export ISAAC_SIM_DIR="''${ISAAC_SIM_DIR:-$ISAAC_SIM_SRC/_build/linux-x86_64/release}"

          # tools/packman/python.sh hard-codes SSL_CERT_DIR=/etc/ssl/certs/,
          # which is a c_rehash'd directory on Debian/Ubuntu. buildFHSEnv binds
          # the host's /etc/ssl/certs through, and on NixOS that holds only
          # ca-bundle.crt with no hash symlinks, so OpenSSL finds no issuer and
          # every packman/pip download fails CERTIFICATE_VERIFY_FAILED. Naming
          # the bundle explicitly fixes it without disturbing SSL_CERT_DIR.
          export SSL_CERT_FILE="''${SSL_CERT_FILE:-/etc/ssl/certs/ca-bundle.crt}"
        '';

        # gcc 11 comes from nixos-25.05 and is wrapped against *that* channel's
        # glibc, so binaries compiled inside the sandbox get its ld.so as their
        # ELF interpreter. nixpkgs patches glibc to read the loader cache from
        # its own store path instead of /etc/ld.so.cache, and buildFHSEnv only
        # redirects that for the channel it was instantiated from -- without the
        # mounts below, anything built in here fails to dlopen("libfoo.so.1") by
        # soname (libvulkan, libcuda, ...). This mirrors verbatim what
        # buildFHSEnv already does for pkgs.glibc.
        extraBwrapArgs = [
          "--tmpfs ${old.glibc}/etc"
          "--symlink /etc/ld.so.conf ${old.glibc}/etc/ld.so.conf"
          "--symlink /etc/ld.so.cache ${old.glibc}/etc/ld.so.cache"
          "--ro-bind ${old.glibc}/etc/rpc ${old.glibc}/etc/rpc"
          "--remount-ro ${old.glibc}/etc"
        ];
      };
    in
    {
      formatter.${system} = pkgs.nixfmt;

      devShells.${system} = {
        # direnv target. A plain mkShell (no `exec`), so `use flake` can capture
        # it; the sandbox is reached through the `isaacsim-fhs` command.
        default = pkgs.mkShell {
          packages = [
            isaacFHS
            pkgs.git
            pkgs.git-lfs
            pkgs.nixfmt
          ];

          shellHook = ''
            ISAAC_SIM_SRC="$(${pkgs.git}/bin/git rev-parse --show-toplevel 2>/dev/null || printf %s "$PWD")"
            export ISAAC_SIM_SRC
            export ISAAC_SIM_DIR="$ISAAC_SIM_SRC/_build/linux-x86_64/release"
            export PM_PACKAGES_ROOT="${pmPackagesRootDefault}"
            echo "isaacsim-fhs [cmd...]  # run inside the FHS env (e.g. isaacsim-fhs ./build.sh --release)" >&2
          '';
        };

        # Interactive `nix develop .#fhs` only. Never point .envrc at this:
        # its shell hook execs bwrap, so `nix develop .#fhs -c cmd` silently
        # exits 0 without ever running cmd.
        fhs = isaacFHS.env;
      };
    };
}
