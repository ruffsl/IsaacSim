# Isaac Sim on NixOS

`flake.nix` at the repo root provides a **development environment** for building
and running Isaac Sim 6.0.1 from this source tree on NixOS. It is not a hermetic
derivation and never will be: `./build.sh` has packman download the closed-source
foundation (Kit SDK `kit-kernel 110.1.2`, a bundled CPython 3.12, packman's own
bootstrap CPython 3.10, PhysX, CUDA, premake5, GBs of prebuilt extensions) from a
CDN with no in-tree checksums, and pip then fetches from PyPI and
`download.pytorch.org`. Those artifacts are Ubuntu-built ELF binaries that expect
an FHS layout.

The flake therefore ships:

- **`isaacsim-fhs`** — a `buildFHSEnv` (bubblewrap) sandbox in which `/usr/lib`,
  `/etc/ld.so.cache` and friends look like Ubuntu. **Every** Isaac Sim command
  (build, run, tests, `python.sh`) goes through it.
- **gcc 11.5.0** from a second flake input pinned to `nixos-25.05` — `repo.toml`
  requires `version_check_gcc_version = "11.*.*"`, and gcc11 was dropped from
  nixpkgs after 25.05.
- `devShells.default` — a plain shell (the direnv target) that only puts
  `isaacsim-fhs` and a few env vars on your normal shell.
- `devShells.fhs` — `nix develop .#fhs`, interactive TTY use only.

History, per-phase validation and the reasoning behind every workaround are in
[`PLAN.md`](PLAN.md).

## Prerequisites

- **Flakes.** `nix.settings.experimental-features = [ "nix-command" "flakes" ];`
- **Graphics.** `hardware.graphics.enable = true;` so `/run/opengl-driver/lib`
  and `/run/opengl-driver/share/vulkan/icd.d/nvidia_icd.json` exist — the sandbox
  binds both.
- **NVIDIA driver.** `hardware.nvidia` with a supported driver. Verified here:
  **595.45.04** (RTX 4090, sm_89). NVIDIA documents ≥ 580.95 for Isaac Sim 6.0.
  If RTX initialisation misbehaves (upstream IsaacSim#537 reports
  `rtx.scenedb.plugin` crashes on 595.x — *not* reproduced here), fall back with
  `hardware.nvidia.branch = "legacy_580"`.
- **direnv + nix-direnv** (optional but assumed below).
- **Disk.** ~15 GB in `~/.cache/packman` plus ~10 GB in `_build/`.
- **Network.** The build reaches the packman CDN, PyPI, the PyTorch index and the
  Omniverse extension registry.
- x86_64-linux only.

## First run

```bash
direnv allow                 # or: nix develop
```

You are now in a normal shell with `isaacsim-fhs` on `PATH`.

### 1. Accept the EULA

`./build.sh` runs `tools/eula_check.sh`, which prompts interactively and writes
`.eula_accepted` on "yes". For a non-interactive run:

```bash
touch .eula_accepted
```

Creating that file **is** acceptance of NVIDIA's Isaac Sim Additional Software
and Materials License:
<https://www.nvidia.com/en-us/agreements/enterprise-software/isaac-sim-additional-software-and-materials-license/>

### 2. Fetch LFS objects

The repo ships no LFS filter config, and nothing in a typical NixOS
host/global `.gitconfig` supplies one, so `git lfs pull` is a silent no-op until
the filter is installed locally:

```bash
isaacsim-fhs -c 'git lfs install --local && git lfs pull'
```

### 3. Build

```bash
isaacsim-fhs ./build.sh --release
```

Expect ~10 min warm / longer cold, and the disk figures above. Result:
`_build/linux-x86_64/release/{isaac-sim.sh,python.sh,kit/kit,setup_python_env.sh}`.

## Running

Headless app (verified):

```bash
isaacsim-fhs _build/linux-x86_64/release/isaac-sim.sh \
    --no-window --/app/file/ignoreUnsavedStage=1
```

`--/app/file/ignoreUnsavedStage=1` matters whenever you also pass
`--/app/quitAfter=<frames>`: without it the quit fires but the unsaved-stage
prompt blocks shutdown forever (observed: killed by `timeout` at 900 s).

Standalone Python:

```bash
isaacsim-fhs -c 'cd _build/linux-x86_64/release &&
  ./python.sh standalone_examples/api/isaacsim.simulation_app/hello_world.py'
```

Upstream startup test:

```bash
isaacsim-fhs -c 'cd _build/linux-x86_64/release &&
  ./tests/tests-startup.main.sh --no-window'
```

Interactive shell inside the sandbox: bare `isaacsim-fhs`, or `nix develop .#fhs`.
**Do not** script `nix develop .#fhs -c cmd`: that shell's hook `exec`s bwrap, so
the `-c` payload is silently dropped and the command exits 0 without running.
Use `isaacsim-fhs -c '...'` instead.

**ROS 2:** do *not* pass `--no-ros-env`. `setup_ros_env.sh` handles NixOS
correctly on its own — it matches neither Ubuntu 22.04 nor 24.04 and keeps its
`jazzy` default, exports `ROS_DISTRO`, and appends the bundled
`exts/isaacsim.ros2.core/jazzy/lib` to `LD_LIBRARY_PATH`. `--no-ros-env` skips
all of that and forces an internal-library fallback that cannot work on any
platform. The bridge works here because the flake puts a two-file
libstdc++/libgcc_s shim first on `LD_LIBRARY_PATH` (see the table below).

## GUI / windowed mode

Windowed mode works — verified on KDE Plasma 6.7 (Wayland) through Xwayland
with driver 595.45.04: `app ready` in ~7 s warm, clean exit, no errors.

```bash
isaacsim-fhs _build/linux-x86_64/release/isaac-sim.sh
```

Kit's bundled GLFW has only the X11 backend, so on a Wayland desktop it always
goes through Xwayland; there is no Wayland switch to flip. If the log freezes at
`[omni.kit.renderer.plugin] Attaching default app window` with the main thread
at 100 % CPU, the window manager is not mapping X11 windows — a transient KWin
fault seen once here that affected every X11 client, not just Isaac Sim. Confirm
with `xwininfo -root -tree | grep "Isaac Sim"` and then `xwininfo -id <id> |
grep "Map State"` (`IsUnMapped`). Kit spins forever in GLFW's
`waitForVisibilityNotify` and ignores SIGTERM, so `pkill -KILL -f kit/kit`, then
log out and back in to reset KWin. Headless (`--no-window`) and streaming are
unaffected. See `PLAN.md` for the backtrace and evidence.


## Environment variables

| Variable | Set where | Value / purpose |
|---|---|---|
| `ISAAC_SIM_SRC` | dev shell + sandbox | Repo root (`git rev-parse --show-toplevel`). |
| `ISAAC_SIM_DIR` | dev shell + sandbox | `$ISAAC_SIM_SRC/_build/linux-x86_64/release`. Satisfies the skill-library env contract in [`../skills/SKILLS.md`](../skills/SKILLS.md). |
| `PM_PACKAGES_ROOT` | dev shell + sandbox | `${XDG_CACHE_HOME:-$HOME/.cache}/packman`. The ~15 GB packman cache. |
| `VK_DRIVER_FILES` | sandbox only | `/run/opengl-driver/share/vulkan/icd.d/nvidia_icd.json`. Exclusive form, so the loader enumerates only the real GPU. |
| `SSL_CERT_FILE` | sandbox only | `/etc/ssl/certs/ca-bundle.crt`. `tools/packman/python.sh` hard-codes a Debian-style `SSL_CERT_DIR`. |
| `LD_LIBRARY_PATH` | sandbox only | Prefixed with a two-file shim (`libstdc++.so.6`, `libgcc_s.so.1` from unstable's gcc 15) so gcc-11-built binaries can dlopen Ubuntu-built `.so`s needing `GLIBCXX_3.4.30`. |

Everything except `ISAAC_SIM_SRC`/`ISAAC_SIM_DIR` in the outer shell uses
`${VAR:-default}`, so exporting a value **before** entering overrides it. The
reliable override point for all of them is `.envrc.local` (gitignored, sourced
by `.envrc` after `use flake`).

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| premake: `attempt to concatenate a nil value (local 'arch')` | nixpkgs' coreutils never builds GNU `arch`; `premake5-isaacsim.lua:340` popens it. The flake adds an `arch` → `uname -m` shim. |
| `libxml2.so.2: cannot open shared object file` (asset converter/importers) | unstable ships libxml2 2.15 (`.so.16`); the flake uses `libxml2_13`. |
| `version 'GLIBCXX_3.4.30' not found` / "ROS2 Bridge startup failed" | gcc 11.5's libstdc++ stops at 3.4.29. Fixed by the `LD_LIBRARY_PATH` shim above. |
| packman/pip `CERTIFICATE_VERIFY_FAILED` | NixOS `/etc/ssl/certs` has no hash symlinks. Fixed by `SSL_CERT_FILE`. |
| A phantom `llvmpipe`/`lavapipe` GPU next to the real one | Mesa ICD manifests under `/run/opengl-driver/share`. Fixed by exclusive `VK_DRIVER_FILES`. |
| `nix develop .#fhs -c cmd` exits 0 without running `cmd` | Expected; that shell hook `exec`s bwrap. Use `isaacsim-fhs -c '...'`. |
| `[omni.rtx] nvidia-smi not found in '/usr/bin/'` | Harmless. The GPU and driver are still reported correctly via NVML/Vulkan; a shim would pin a driver version into the flake. |
| `./python.sh -c 'import torch'` → `ModuleNotFoundError` | torch is not on `setup_python_env.sh`'s `PYTHONPATH`; it lives in `extsDeprecated/omni.isaac.ml_archive/pip_prebundle` and resolves once a `SimulationApp` is up (then: torch 2.11.0+cu128, `cuda_available True`). |
| First launch takes ~2 min, first `python.sh` example ~90 s | Cold shader cache (108.8 s → 10.9 s warm) and the Warp kernel cache. Subsequent runs are fast. |
| Transient GCC internal compiler error during `build.sh` | Seen once (SIGBUS in `pass_stv`, 32-way parallel make); did not reproduce. The build is incremental — just re-run. |
| `nix fmt` appears to do nothing | The formatter is `nixfmt`, which reads stdin without arguments. Pass the path: `nix fmt flake.nix`. |
| headless `carb.windowing-glfw.plugin GLFW initialization failed` / "failed to open the default display" | Normal `--no-window` messages. |

## Updating

```bash
nix flake update              # both inputs
nix flake update nixpkgs      # just the unstable input
```

Keep `nixpkgs-gcc11` on `nixos-25.05`: it is the last branch carrying `gcc11`,
which `repo.toml` requires. Bumping it to a newer release will break
`version_check_gcc_version`.
