---
name: nix-flake
description: >
  Build, run and test this Isaac Sim source tree on NixOS through the repo's
  `flake.nix` FHS sandbox. Use when the user says "build on NixOS", "nix
  develop", "isaacsim-fhs", "direnv", "nix flake", or when any Isaac Sim
  command fails on a NixOS host with missing `/usr/lib` libraries, wrong gcc
  version, `GLIBCXX_...` not found, or certificate errors during `build.sh`.
---

# Isaac Sim via the Nix flake (NixOS)

Isaac Sim's foundation is prebuilt on Ubuntu and packman-downloaded, so the repo
root ships a `flake.nix` that provides a **development environment**, not a
hermetic derivation: `isaacsim-fhs`, a bubblewrap FHS sandbox, plus gcc 11.5
from a `nixos-25.05` input (`repo.toml` requires `11.*.*`).

Humans: [`nix/README.md`](../../nix/README.md). History and per-phase
validation: [`nix/PLAN.md`](../../nix/PLAN.md).

## The invariant

**Every Isaac Sim command on NixOS runs inside `isaacsim-fhs`.** `build.sh`,
`repo.sh`, `isaac-sim.sh`, `python.sh`, `tests/*.sh`, `git lfs` — all of it.
Outside the sandbox there is no `/usr/lib`, no gcc 11, no FHS `ld.so.cache`.

Two entry forms, both verified:

```bash
nix develop --command bash -c 'isaacsim-fhs -c "<command>"'
direnv exec . bash -c 'isaacsim-fhs -c "<command>"'
```

Prefer `direnv exec .` when the user already ran `direnv allow` (it is cached
and much faster). Note the double quoting: `isaacsim-fhs -c` takes one bash
string, so escape `$` you want expanded *inside* the sandbox (`\$ISAAC_SIM_DIR`).

**Never** use `nix develop .#fhs -c <cmd>`: that shell's hook `exec`s bwrap, the
`-c` payload is dropped, and it exits 0 having run nothing. `.#fhs` is for
interactive TTY use only.

**Guard.** Confirm you are actually inside the sandbox before trusting a result:

```bash
test -L /usr/lib || { echo "NOT in isaacsim-fhs"; exit 1; }
```

Inside, `/usr/lib` is a symlink to `/usr/lib64`; on a NixOS host it does not
exist. `gcc --version` should report 11.5.0.

## Recipes

Build (~10 min warm; ~15 GB `~/.cache/packman` + ~10 GB `_build`):

```bash
direnv exec . bash -c 'isaacsim-fhs ./build.sh --release'
```

`build.sh` prompts for the EULA on a TTY. Non-interactively, `touch
.eula_accepted` first — but only with the user's explicit consent, since it
records acceptance of NVIDIA's Isaac Sim Additional Software and Materials
License.

LFS assets (the repo ships no filter config, so `git lfs pull` alone is a no-op):

```bash
direnv exec . bash -c 'isaacsim-fhs -c "git lfs install --local && git lfs pull"'
```

Headless app with a clean exit:

```bash
direnv exec . bash -c 'isaacsim-fhs -c "cd \$ISAAC_SIM_DIR &&
  ./isaac-sim.sh --no-window --/app/quitAfter=1500 --/app/file/ignoreUnsavedStage=1"'
```

`--/app/file/ignoreUnsavedStage=1` is **required** with `--/app/quitAfter`:
otherwise the quit fires and the unsaved-stage prompt blocks shutdown forever
(observed hanging until a 900 s `timeout`). Always wrap long runs in `timeout`.

Standalone Python:

```bash
direnv exec . bash -c 'isaacsim-fhs -c "cd \$ISAAC_SIM_DIR &&
  ./python.sh standalone_examples/api/isaacsim.simulation_app/hello_world.py"'
```

Upstream startup test (exit code is the result; it prints no summary):

```bash
direnv exec . bash -c 'isaacsim-fhs -c "cd \$ISAAC_SIM_DIR &&
  ./tests/tests-startup.main.sh --no-window"'
```

## Env-var contract

The flake exports `ISAAC_SIM_SRC`, `ISAAC_SIM_DIR`
(`$ISAAC_SIM_SRC/_build/linux-x86_64/release`) and `PM_PACKAGES_ROOT` in *both*
the outer dev shell and the sandbox profile, so the `$ISAAC_SIM_DIR` contract
that `skills/SKILLS.md` declares — and every robotics-sim skill assumes — is
already satisfied inside `isaacsim-fhs`. Use `$ISAAC_SIM_DIR`; do not hardcode
`_build/linux-x86_64/release`.

The sandbox additionally sets `VK_DRIVER_FILES` (NVIDIA ICD only),
`SSL_CERT_FILE` and a two-file libstdc++/libgcc_s `LD_LIBRARY_PATH` shim. All
are `${VAR:-default}`, overridable by exporting before entry or via
`.envrc.local`.

## GUI / windowed mode

Windowed mode works (Xwayland; Kit's GLFW is X11-only, so no Wayland backend).
If a windowed launch freezes at `Attaching default app window` at 100 % CPU, the
WM has stopped mapping X11 windows (a transient KWin fault, not a flake issue):
check `xwininfo -root -tree | grep "Isaac Sim"` then `xwininfo -id <id> | grep
"Map State"` → `IsUnMapped`. `pkill -KILL -f kit/kit` (SIGTERM is ignored) and
tell the user to log out/in. Prefer `--no-window` for automation.


## With `isaac-sim-remote`

Launch the headless app with `--enable isaacsim.code_editor.python_server
--enable isaacsim.test.utils` inside `isaacsim-fhs`; port 8226 opens ~20 s after
launch. **A fresh headless stage has no usable lighting, so the first viewport
captures come back pure black** — set `/rtx/useViewLightingMode=true` before
capturing.

## Pitfalls

- Do **not** pass `--no-ros-env`. `setup_ros_env.sh` handles NixOS correctly
  (keeps its `jazzy` default); `--no-ros-env` forces an internal-library
  fallback that cannot work on any platform.
- `./python.sh -c 'import torch'` raises `ModuleNotFoundError` — torch lives in
  `extsDeprecated/omni.isaac.ml_archive/pip_prebundle` and only resolves once a
  `SimulationApp` is up. Test it inside a script, not with `-c`.
- First launch ≈ 110 s (cold shader cache) vs ≈ 11 s warm; the first
  `python.sh` example spends ~80 s building the Warp kernel cache. Budget
  timeouts accordingly.
- A GCC internal compiler error during `build.sh` has been seen once and did not
  reproduce; the build is incremental, so just re-run before investigating.
- `[omni.rtx] nvidia-smi not found in '/usr/bin/'` is harmless and expected.
- `nix fmt` needs an explicit path (`nix fmt flake.nix`); bare `nix fmt` reads
  stdin.
- x86_64-linux only.
