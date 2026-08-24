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
- 2026-08-24: Phase 3 smoke test. Four of five checks pass; the windowed GUI
  launch is the one hard failure, and the ROS 2 bridge is now fixed in
  `flake.nix`. All runs inside `isaacsim-fhs`; logs in the session scratchpad
  as `phase3-*.log`.
  * **Standalone Python — PASS.** `./python.sh standalone_examples/api/
    isaacsim.simulation_app/hello_world.py` with `DISPLAY`/`WAYLAND_DISPLAY`
    unset exits 0 ("Hello World!" at 78.8 s in-app, ~85 s wall; the bulk is the
    first-run Warp kernel cache). Needs no `--no-ros-env` equivalent:
    `python.sh` never sources `setup_ros_env.sh`, and the base
    `isaacsim.exp.base.python` app does not load the ROS bridge at all.
  * **CUDA wheels — PASS.** torch is *not* on `setup_python_env.sh`'s
    PYTHONPATH, so a bare `./python.sh -c 'import torch'` raises
    `ModuleNotFoundError`; it ships inside
    `extsDeprecated/omni.isaac.ml_archive/pip_prebundle` and resolves once a
    `SimulationApp` is up. Through the sandbox: `torch 2.11.0+cu128`,
    `cuda_available True`, `NVIDIA GeForce RTX 4090`, a 2048x2048 CUDA matmul,
    and Warp 1.13.0 on `cuda:0`.
  * **Upstream startup test — PASS.** `./tests/tests-startup.main.sh
    --no-window` exits 0 in ~20 s with zero `[Error]`/`[Fatal]` lines. The
    script has no pass/fail summary of its own -- it boots the full app for
    1000 frames and the exit code is the result. `--no-window` had to be added
    for the reason below.
  * **Windowed launch — FAIL (XWayland).** `timeout 400 ./isaac-sim.sh
    --no-ros-env --/app/quitAfter=1500 --/app/file/ignoreUnsavedStage=1` with
    `DISPLAY=:0` on a KDE/Wayland session hangs, and no error is ever printed.
    The X11 window is genuinely created and mapped (`omni.appwindow`: "Created
    window: width=2880,height=1800"; `xwininfo -root -tree` from the host shows
    `0x1a00009 "Isaac Sim Full 6.0.1" ("IsaacSim") 2880x1800+480+208`), then
    the log stops forever at `[omni.kit.renderer.plugin] Attaching default app
    window "Isaac Sim Full 6.0.1"` -- the exact line the headless run walks
    straight past into `Initializing plugin: carb.windowing-glfw.plugin`. The
    main thread spins at 100 % CPU; `strace -f -c -w` over 75 s of the hang:
    4,681,587 `recvmsg` calls of which 4,681,232 fail (EAGAIN), plus 1,629,406
    `sched_yield`, and `strace -y` names the fd -- `connect(38, {AF_UNIX,
    @"/tmp/.X11-unix/X0"})`. So Kit busy-polls the XWayland connection for an
    event that never arrives. It also catches SIGTERM but never services it
    (`timeout` at 400 s did nothing; SIGKILL was required).
    Not a sandbox artifact: bwrap binds the X socket correctly, and X11 traffic
    actually flows over the *abstract* socket, which is namespace-global.
    Nothing in the repo exposes a Wayland/window-backend switch (`grep -rni
    wayland` over `apps/`, `source/`, `tools/` is empty), so there is no
    setting to flip. Everything else in Phase 3 ran `--no-window`; a native
    Wayland/X session (or Xephyr/Xvfb) is untested. Related upstream: this is
    *not* the driver-595 `rtx.scenedb.plugin` crash of #537 -- that never fired.
  * **ROS 2 bridge — FIXED, `flake.nix` changed.** The Phase 2 diagnosis was
    incomplete. `setup_ros_env.sh` handles NixOS fine on its own: it reads
    `/etc/os-release`, matches neither 22.04 nor 24.04, and keeps its
    `DEFAULT_ROS_DISTRO="jazzy"`, then exports `ROS_DISTRO` and appends
    `exts/isaacsim.ros2.core/jazzy/lib` to `LD_LIBRARY_PATH`. The Phase 2
    errors came from `--no-ros-env`, which skips all of that; the Python probe
    in `source/extensions/isaacsim.ros2.core/python/impl/ros2_common.py:36`
    (`get_ubuntu_version`) then logs "Ubuntu version 26.11 is not supported"
    and `python/impl/extension.py:66` falls back to humble.
    The real NixOS blocker was underneath: `exts/isaacsim.ros2.core/bin/
    isaacsim.ros2.core.check` (compiled here by gcc 11) carries a DT_RUNPATH
    ending in `<gcc-11.5.0-lib>/lib`, whose libstdc++ stops at GLIBCXX_3.4.29,
    while the prebuilt Ubuntu `libspdlog.so` it dlopens wants GLIBCXX_3.4.30 --
    `check_status()` fails and `extension.py:105` reports "ROS2 Bridge startup
    failed". Ubuntu 22.04 never hits this because its gcc-11 links against the
    GCC 12 runtime. Fix: a two-file `cxxRuntimeShim` (libstdc++.so.6 +
    libgcc_s.so.1 from unstable's gcc 15) exported first on `LD_LIBRARY_PATH`
    in the sandbox `profile`; DT_RUNPATH is searched after LD_LIBRARY_PATH, so
    the newer runtime wins. Kept to two files on purpose -- LD_LIBRARY_PATH
    also outranks the `$ORIGIN` RUNPATH Kit uses for its own bundled libraries.
    Verified: `isaacsim.ros2.core.check` returns 0 for both jazzy and humble,
    and `./isaac-sim.sh --no-window` (no `--no-ros-env`) now logs
    `[ext: isaacsim.ros2.core-1.9.4] startup` -> "Attempting to load internal
    rclpy for ROS Distro: jazzy" -> "rclpy loaded" -> `isaacsim.ros2.bridge-
    5.1.2 startup`, exit 0, **zero `[Error]`/`[Fatal]` lines in the whole run**.
    No upstream file was touched, no `/etc/os-release` faking. Guidance for the
    docs: on NixOS do *not* pass `--no-ros-env` -- the internal-library fallback
    path it forces cannot work anywhere (humble then dies on a missing
    `AMENT_PREFIX_PATH`, jazzy on `libament_index_cpp.so`).
  * **Screenshot — PASS.** `--enable isaacsim.code_editor.python_server
    --enable isaacsim.test.utils` headless, port 8226 open ~20 s after launch,
    `skills/isaac-sim-remote/scripts/isaacsim_send.py` drove a scene build and
    a viewport capture: 1280x720 PNG, RTX-shaded geometry (`distance_to_camera`
    5.36-77.94, all finite). Note for the skill: a fresh headless stage has no
    usable lighting, so the first captures came back pure black; setting
    `/rtx/useViewLightingMode=true` produced a lit image.
  * **Remaining log noise** (all runs, zero errors): only warnings, and only
    two are NixOS-flavoured -- `[omni.rtx] nvidia-smi not found in '/usr/bin/'`
    (harmless; the driver/GPU are still reported correctly via NVML/Vulkan, and
    adding an `nvidia-smi` shim would pin a driver version into the flake) and,
    headless only, `carb.windowing-glfw.plugin GLFW initialization failed` /
    `omni.platforminfo.plugin failed to open the default display`, which are
    the normal `--no-window` messages. The rest are upstream/host-generic:
    IOMMU enabled, CPU governor `powersave`, PCIe link gen 1 vs 4 at idle, no
    Omniverse Cache Server, MDL cache incomplete, `pxr.Semantics` deprecation.
- 2026-08-24: Phase 3 follow-up -- **the windowed GUI hang is diagnosed and no
  longer reproduces; `flake.nix` needed no change.** It was never a NixOS or
  sandbox defect: Kit's GLFW livelocks on a KWin fault that had left the whole
  Plasma session unable to map *any* X11 window. Logs in the session scratchpad
  as `gui-*.log`.
  * **Backtrace of the spin** (gdb attached from the host to the hung `kit`;
    `/proc/sys/kernel/yama/ptrace_scope=1` did not block it, the tracer being a
    descendant of the same shell): main thread in `recvmsg <- _xcb_in_read <-
    poll_for_event <- poll_for_response <- _XEventsQueued <-
    XCheckTypedWindowEvent <- _glfwShowWindowX11 <- glfwShowWindow`
    (`libcarb.windowing-glfw.plugin.so`), called from
    `libomni.kit.renderer.plugin.so` via `omni.kit.renderer.init`, i.e. exactly
    under the last log line, `Attaching default app window`.
  * **Mechanism.** The plugin bundles GLFW 3.4 built with the X11 and Null
    platforms only (`nm -D` shows `_glfwConnectX11` / `_glfwConnectNull`, no
    `_glfwConnectWayland`), so a KDE Wayland session is always driven through
    Xwayland; there is no window-backend switch to flip. `_glfwShowWindowX11`
    is `XMapWindow` + `waitForVisibilityNotify`, and disassembly confirms that
    loop only sleeps -- and only decrements its 0.1 s timeout -- while
    `XPending() == 0`. A PropertyNotify from KWin sits in the queue
    permanently, so `XPending()` never returns 0, `_glfwPollPOSIX` is never
    reached, the timeout is never consumed, and the "wait" degenerates into an
    unbounded 100 % CPU spin -- the 4.7 M `recvmsg`/EAGAIN seen in the Phase 3
    strace. One missing X event therefore becomes a permanent hang instead of a
    0.1 s fallback.
  * **Why the event never came.** Every *managed* X11 window in the running
    Plasma 6.7.4 / KWin 6.7.4 Wayland session was stuck unmapped: `xclock`,
    `xev` and a small Xlib probe all showed `Map State: IsUnMapped`,
    `_NET_WM_STATE = _NET_WM_STATE_HIDDEN`, `WM_STATE` never set, and received
    only ConfigureNotify/PropertyNotify -- no MapNotify, no VisibilityNotify.
    The same probe with `override_redirect = True` (window manager bypassed)
    mapped instantly and got `VisibilityNotify` after 4 iterations, so
    **Xwayland was healthy and KWin's X11 window management was the faulty
    component**. `vkcube` inside the sandbox rendered 300 frames and exited 0
    throughout -- a Vulkan swapchain does not need the window to be viewable,
    which is why the failure looked renderer-shaped but was not.
  * **Resolution.** The KWin state cleared by itself roughly 3.5 h into the
    session; nothing in this repo fixed it, and nothing in this repo caused it
    (no suspend/resume, no Xwayland restart -- both compositor and Xwayland had
    been up since login). Since then the Xlib probe maps 6/6 times and
    `./isaac-sim.sh --/app/quitAfter=N --/app/file/ignoreUnsavedStage=1` with
    `DISPLAY=:0` reaches "app ready" in **7.3 s**, runs the frames and exits 0
    with **zero `[Error]`/`[Fatal]` lines** (two runs, 1500 and 2500 frames).
    The window is `IsViewable`, `WM_STATE: Normal`, `_NET_WM_STATE_FOCUSED`,
    2880x1800 X pixels = 1440x900 logical, because `kwinrc` sets
    `[Xwayland] Scale=2`.
  * **Nothing to add to the flake.** `ldd` inside the sandbox over
    `libcarb.windowing-glfw.plugin.so`, `libomni.kit.renderer.plugin.so` and
    `libomni.appwindow.plugin.so` reports no missing system library; bwrap
    binds `/tmp/.X11-unix` and `$XAUTHORITY` correctly; MIT-SHM, DRI3, Present,
    XInputExtension, Composite and XFIXES are all advertised on `:0`. A Wayland
    backend cannot be enabled either -- the prebuilt GLFW has none. The
    env/Kit-setting toggles (`__GL_SYNC_TO_VBLANK`, `__NV_DISABLE_EXPLICIT_SYNC`,
    `dpiScaleOverride`, `--/renderer/enabled=false`, ...) were consequently
    never needed and none is recommended.
  * **If it recurs**, from the host, in this order:
    1. `xwininfo -root -tree | grep "Isaac Sim"`, then `xwininfo -id <id> |
       grep "Map State"`. `IsUnMapped` together with a log frozen at
       `Attaching default app window` is this KWin fault, not Isaac Sim.
    2. Cross-check with any other X11 client, e.g.
       `nix run nixpkgs#xclock -- -geometry 300x300+100+100` and the same
       `xwininfo -id` query; if xclock is `IsUnMapped` /
       `_NET_WM_STATE_HIDDEN`, every X11 app on the machine is affected.
    3. Recovery: log out and back into the Plasma session (KWin cannot be
       restarted in place under Wayland). Meanwhile `--no-window` and
       `isaac-sim.streaming.sh` are unaffected.
    4. Worth a KDE bug report (bugs.kde.org, product `kwin`, component
       `wayland-generic`) -- KWin 6.7.4, `[Xwayland] Scale=2`, NVIDIA 595.45.04
       open module -- and, if it proves recurrent, a Plasma **X11** session
       sidesteps the Xwayland path entirely. The NVIDIA branch needs no change:
       595.45.04 rendered the windowed app correctly, still with no sign of the
       `rtx.scenedb.plugin` crash of #537.
- 2026-08-24: All four phases complete. Deliverables on `feat/nix-flake`:
  `flake.nix`, `flake.lock`, `.envrc`, `.gitignore` entries, `nix/README.md`,
  `skills/nix-flake/SKILL.md` (+ `.claude/skills` pointer, `SKILLS.md` /
  `AGENTS.md` rows), this plan. Verified: source build (gcc 11.5), headless and
  windowed launch, upstream startup tests, standalone `python.sh`, torch cu128 +
  Warp on the GPU, ROS 2 bridge (jazzy), RTX viewport render.
