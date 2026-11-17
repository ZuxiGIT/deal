#!/home/huawei/ohos/arkts_agent_kit/.venv/bin/python3
"""ArkTS parity runner built on the agent kit's own toolchain APIs.

Compiles the compiler module graph with the kit-resolved es2panda (against
the kit-resolved etsstdlib) and executes the dump entry through the
kit-resolved ark VM capabilities (the same invocation run_app.py composes),
printing the program's stdout.

Usage: arkts-agent-runner.py <cmd> <file> <source>
"""
import json
import os
import sys
from pathlib import Path

KIT_SRC = "/home/huawei/ohos/arkts_agent_kit/src"
ROOT = Path("/home/huawei/ohos/deal/deal")
sys.path.insert(0, KIT_SRC)

from arkts_agent_kit.bootstrap.capabilities import ArktsBuildLibrary, ArktsRunApp
from arkts_agent_kit.utilities.process import run_command

STDLIB_MODULES = (
    "std/core", "std/math", "std/math/consts", "std/containers", "std/interop/js",
    "std/time", "std/debug", "std/debug/concurrency", "std/testing",
    "std/concurrency", "std/annotations", "std/interop", "std/dfx", "arkruntime",
)


def materialize_config(build_dir: Path, etsstdlib: Path, package_dir: Path) -> Path:
    """The kit's build config for a build-dir es2panda: the generated
    arktsconfig.json carries the full dependency set (including escompat); we
    re-point outDir/include at the compiler package."""
    generated = build_dir / "bin" / "arktsconfig.json"
    cfg = json.loads(generated.read_text(encoding="utf-8"))
    options = cfg.setdefault("compilerOptions", {})
    options["baseUrl"] = str(build_dir)
    options["outDir"] = str(package_dir / "out" / "modules")
    deps = {}
    for name in STDLIB_MODULES:
        deps[name] = {"path": str(etsstdlib)}
    deps["escompat"] = {"path": str(etsstdlib)}
    options["dependencies"] = deps
    cfg["include"] = [str(package_dir / "src" / "**" / "*.ets")]
    out = package_dir / "out" / "build" / "arktsconfig.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(cfg, indent=2) + "\n", encoding="utf-8")
    return out


def main() -> int:
    if len(sys.argv) != 4:
        sys.stderr.write("usage: arkts-agent-runner.py <cmd> <file> <source>\n")
        return 2

    cmd, file, source = sys.argv[1], sys.argv[2], sys.argv[3]

    build_result = ArktsBuildLibrary.create()
    if build_result.is_err():
        sys.stderr.write(f"ArktsBuildLibrary unavailable: {build_result.err()}\n")
        return 2
    build_cap = build_result.unwrap()

    run_result = ArktsRunApp.create()
    if run_result.is_err():
        sys.stderr.write(f"ArktsRunApp unavailable: {run_result.err()}\n")
        return 2
    run_cap = run_result.unwrap()

    # The build-dir es2panda resolves its own arktsconfig against the build
    # dir; the kit's packaged-config materialization assumes the panda-sdk
    # layout, so materialize the build-dir shape here with the kit-resolved
    # etsstdlib.
    build_dir = run_cap.ark.parent.parent
    package = ROOT / "arkts"
    config = materialize_config(build_dir, run_cap.etsstdlib, package)

    compiled = run_command(
        [str(build_cap.es2panda), "--extension=ets", "--ets-module",
         "--arktsconfig", str(config)],
        cwd=package,
    )
    if compiled.exit_code != 0:
        sys.stderr.write(compiled.stdout)
        sys.stderr.write(compiled.stderr)
        return 2

    modules_dir = package / "out" / "modules"
    abcs = sorted(str(p) for p in modules_dir.rglob("*.abc"))
    if not abcs:
        sys.stderr.write(f"no modules under {modules_dir}\n")
        return 2
    main_abc = modules_dir / "src" / "main.abc"
    panda_files = ":".join(abcs)

    env = os.environ.copy()
    lib_path = str(run_cap.lib)
    env["LD_LIBRARY_PATH"] = lib_path + (":" + env["LD_LIBRARY_PATH"] if env.get("LD_LIBRARY_PATH") else "")

    process = run_command(
        [
            str(run_cap.ark),
            f"--boot-panda-files={run_cap.etsstdlib}",
            "--load-runtimes=ets",
            f"--panda-files={panda_files}",
            str(main_abc),
            "main.ETSGLOBAL::main",
            "--",
            cmd,
            file,
            source,
        ],
        env=env,
    )
    sys.stdout.write(process.stdout)
    sys.stderr.write(process.stderr)
    return process.exit_code


if __name__ == "__main__":
    sys.exit(main())
