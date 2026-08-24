# Nix flake for Isaac Sim on NixOS — plan

Branch: `feat/nix-flake`. Goal: `flake.nix` + `.envrc` so Isaac Sim 6.0.1 can be
**built from source** and **run** on NixOS via `direnv`.

"From source" here means: compile this repo's extensions (premake/gcc + Python)
on top of the closed-source foundation that `./build.sh` has packman download
(Kit SDK `kit-kernel 110.1.2 manylinux_2_35`, bundled CPython 3.12, packman's
bootstrap CPython 3.10, PhysX, CUDA toolkit, premake5, ~GBs of extensions).
Those are prebuilt ELF binaries expecting an Ubuntu-style FHS layout; the build
itself is impure (packman CDN, PyPI, PyTorch index, extension registry, no
in-tree checksums). The Nix deliverable is therefore a **development
environment**, not a hermetic derivation.

## Decisions (confirmed 2026-08-24)

| Topic | Decision |
|---|---|
| Sandbox | `pkgs.buildFHSEnv` (bubblewrap). Build and run always happen inside it. direnv enters a plain `mkShell` that exposes an `isaacsim-fhs` launcher + env vars; the user's fish shell stays outside. `devShells.fhs` exists for interactive `nix develop .#fhs` only. |
| Compiler | `gcc11` (11.5.0) from a second input `nixpkgs-gcc11 = nixos-25.05` (gcc11 removed from unstable/25.11; `repo.toml` requires `11.*.*`). |
| nixpkgs | `nixos-unstable` (matches the host). |
| Validation | Full `./build.sh --release` in-session; user accepted the NVIDIA Isaac Sim Additional Software and Materials License, so `.eula_accepted` may be created. |
| Extras | `nix/README.md` (usage) and `skills/nix-flake/SKILL.md` (agent workflow). No `nix run` apps, no exposed GC-root package. |
| Plan tracking | This file, committed on the branch; status log at the bottom. |

## Architecture

```
flake.nix
├─ inputs: nixpkgs (nixos-unstable), nixpkgs-gcc11 (nixos-25.05)
├─ isaacFHS = buildFHSEnv { name = "isaacsim-fhs"; runScript = "bash"; ... }
│    targetPkgs: old.gcc11 gnumake binutils | curl git git-lfs unzip zip cacert
│      coreutils which file util-linux | libxcrypt-legacy (packman python)
│      stdenv.cc.cc.lib zlib openssl glib nghttp2 libgomp icu
│      libglvnd vulkan-loader vulkan-tools libGLU   (NO mesa: leaks llvmpipe ICDs)
│      xorg.{libX11,libXext,libXrandr,libXcursor,libXi,libXt,libSM,libICE,libxcb}
│      libxkbcommon fontconfig freetype libdrm libxml2 libbsd
│      xdg-utils + `x-terminal-emulator` shim
│    profile: VK_ADD_DRIVER_FILES=/run/opengl-driver/share/vulkan/icd.d/nvidia_icd.json
│             PM_PACKAGES_ROOT default, ISAAC_SIM_DIR, (no LD_LIBRARY_PATH — ld.so.conf
│             already ends with /run/opengl-driver/lib)
├─ devShells.default = mkShell { packages = [ isaacFHS git-lfs ... ];
│    env: ISAAC_SIM_SRC, ISAAC_SIM_DIR=$PWD/_build/linux-x86_64/release, PM_PACKAGES_ROOT
│    shellHook: one-line usage hint }
└─ devShells.fhs = isaacFHS.env      # TTY use only; never point .envrc here

.envrc            watch_file deps/*.packman.xml repo.toml ; use flake ; source_env_if_exists .envrc.local
.gitignore        + .direnv/ .envrc.local result result-*
nix/README.md     prerequisites, first run, EULA, caches, troubleshooting
skills/nix-flake/SKILL.md   how agents build/run through the flake (+ .claude/skills pointer, SKILLS.md entry)
```

Usage model:

```
direnv allow                       # plain shell: env vars + isaacsim-fhs on PATH
isaacsim-fhs ./build.sh --release  # build inside the FHS env
isaacsim-fhs                       # interactive bash inside the env
isaacsim-fhs _build/linux-x86_64/release/isaac-sim.sh [--no-window]
```

## Phases

1. **Scaffold** — `flake.nix`, `flake.lock`, `.envrc`, `.gitignore`.
   Accept: `nix flake check`/`nix develop -c true` succeed; inside the env
   `gcc --version` = 11.5.x, `vulkaninfo --summary` lists only the RTX 4090,
   `ldconfig -p` resolves `libcuda.so.1` from `/run/opengl-driver/lib`,
   `direnv exec . fish -c 'type isaacsim-fhs'` works.
2. **Build** — `touch .eula_accepted`; `isaacsim-fhs ./build.sh --release`
   (30–60 min, tens of GB into `~/.cache/packman` and `_build/`). Iterate on
   failures (candidates: packman bootstrap TLS, pip against
   download.pytorch.org, git-lfs under bwrap, premake host-path assumptions,
   gcc11/libstdc++ ABI).
   Accept: build exits 0; `_build/linux-x86_64/release/{isaac-sim.sh,python.sh,kit/kit}` exist.
3. **Smoke test** — headless `isaac-sim.sh --no-window` startup to a clean
   exit; `python.sh` on a standalone example; windowed launch (`DISPLAY=:0`).
   Watch for the driver-595 RTX crash (IsaacSim#537); fallback documented as
   `hardware.nvidia.branch = "legacy_580"`.
4. **Docs + distill** — `nix/README.md`, `skills/nix-flake/SKILL.md`, index
   entry in `skills/SKILLS.md`; update this plan's status log; commit.

## Known risks / open questions

- NVIDIA driver 595.x reported to crash Kit's `rtx.scenedb.plugin` (#537,
  isaac-flake); host runs 595.45.04. Try first, downgrade only if hit.
- gcc11 (25.05) libstdc++ is older than unstable's; if a prebuilt `.so` needs a
  newer `GLIBCXX_3.4.3x`, order `stdenv.cc.cc.lib` ahead of gcc11's.
- `setup_ros_env.sh` cannot recognize NixOS's `/etc/os-release` and defaults to
  `jazzy`; acceptable, `--no-ros-env` bypasses.
- `nix develop .#fhs -c cmd` exits 0 without running `cmd`; scripted entry must
  go through `isaacsim-fhs` and guard with `test -L /usr/lib`.
- Everything is x86_64-linux only.

## Status log

- 2026-08-24: research complete (repo conventions, build/run pipeline, NixOS
  prior art); decisions confirmed with user; plan committed.
- 2026-08-24: Phase 1 scaffold done and validated (gcc 11.5 in env, single 4090
  in vulkaninfo, libcuda from /run/opengl-driver, packman python TLS OK, direnv
  from fish OK). Deviations: `VK_DRIVER_FILES` (exclusive) instead of the
  additive form; `SSL_CERT_FILE` exported (NixOS /etc/ssl/certs has no hash
  symlinks); bwrap mounts so gcc11-built binaries read the FHS ld.so.cache.
- 2026-08-24: Phase 2 build done. `./build.sh --release` exits 0 inside the FHS
  sandbox; `_build/linux-x86_64/release/{isaac-sim.sh,python.sh,kit/kit,
  setup_python_env.sh}` all present, compiled with gcc 11.5.0 (verified via
  `.comment` in the built plugins). ~10 min wall clock over three attempts,
  15 GB in `~/.cache/packman` + 9.6 GB in `_build`. Two NixOS fixes, both in
  `flake.nix` `targetPkgs`; no upstream file was touched:
  * `arch` shim (`uname -m`) — nixpkgs' coreutils does not build GNU `arch`,
    and `premake5-isaacsim.lua:340` popen's it to name `_build/linux-<arch>`
    while emitting the per-extension `tests/*.sh`; without it premake aborts
    with "attempt to concatenate a nil value (local 'arch')".
  * `libxml2_13` instead of `libxml2` — unstable ships 2.15 (soname
    `libxml2.so.16`) but the prebuilt Kit extensions want `libxml2.so.2`;
    without it `omni.kit.asset_converter` fails to dlopen and every asset
    importer/exporter/converter extension cascades into startup errors.
  One transient GCC internal compiler error (SIGBUS in `pass_stv` dataflow on
  `Ros2SrtxLaserScanPublisher.cpp`, 32-way parallel make, 162 GB RAM free) did
  not reproduce on the incremental re-run; not treated as a NixOS issue.
  Prerequisite discovered: `git lfs pull` is a no-op until `git lfs install
  --local` has written the filter config into `.git/config` (the repo ships
  none, and nothing in the host/global gitconfig had it).
  Sanity launch: `isaac-sim.sh --no-window --no-ros-env --/app/quitAfter=2000
  --/app/file/ignoreUnsavedStage=1` exits 0, reaching "Isaac Sim Full App is
  loaded." / "app ready" at 10.9 s warm (108.8 s on the first, cold
  shader-cache run) with the RTX 4090 on driver 595.45.04 enumerated over
  Vulkan and `cuda:0` (24 GiB, sm_89) active. No `rtx.scenedb.plugin` crash
  (IsaacSim#537). `--/app/file/ignoreUnsavedStage=1` is required for a headless
  exit -- `tests/tests-startup.main.sh` already passes it; without it
  `quitAfter` fires but the unsaved-stage prompt blocks shutdown forever
  (observed: killed by `timeout` at 900 s, exit 124). The only remaining
  startup errors are the three expected ROS ones: `Ubuntu version 26.11 is not
  supported for automatic ROS distribution selection` -> `Unsupported Ubuntu
  distro. Setting ROS distribution to: humble` -> `ROS2 Bridge startup failed`
  (`ros2_common` reads NixOS's `/etc/os-release`); `--no-ros-env` only skips
  `setup_ros_env.sh`, not the bridge extension's own probe.
