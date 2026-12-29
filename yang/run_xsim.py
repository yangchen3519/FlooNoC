"""Compile the checked-in YANG RTL and run its transport test in a temporary directory."""
import argparse
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent


def sources(common_cells, axi):
    cc = common_cells / "src"
    return [
        *(cc / f"cc_{mod}.sv" for mod in (
            "pkg", "lzc", "rr_arb_tree", "fifo", "spill_register_flushable",
            "stream_fifo", "stream_fifo_optimal_wrap")),
        axi / "src" / "axi_pkg.sv",
        *(ROOT / "hw" / f"floo_{mod}.sv" for mod in (
            "pkg", "wormhole_arbiter", "route_select", "output_arbiter", "vc_arbiter", "router")),
        *(HERE / "rtl" / f"yang_{mod}.sv" for mod in (
            "noc_pkg", "queue", "sm_ni", "slice_ni", "fabric", "noc")),
    ]


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--common-cells", type=Path, required=True, help="common_cells checkout root")
    cli.add_argument("--axi", type=Path, required=True, help="axi checkout root")
    cli.add_argument("--vivado-bin", type=Path, help="default: tools on PATH")
    args = cli.parse_args()
    cc, axi = args.common_cells.resolve(), args.axi.resolve()
    includes = (cc / "include", axi / "include", ROOT / "hw" / "include")
    files = sources(cc, axi) + [HERE / "tests" / "tb_yang_noc.sv"]
    for item in files + list(includes):
        if not item.exists():
            cli.error(f"missing {item}")
    tools = {}
    for name in ("xvlog", "xelab", "xsim"):
        exe = name + (".bat" if os.name == "nt" else "")
        path = args.vivado_bin / exe if args.vivado_bin else shutil.which(exe)
        if not path or not Path(path).is_file():
            cli.error(f"cannot find {exe}; set --vivado-bin")
        tools[name] = str(Path(path).resolve())

    env = os.environ.copy()
    # Vivado 2019.1 batch launchers fall back to unsupported win32.o if
    # the host shell omits PROCESSOR_ARCHITECTURE.
    if os.name == "nt" and platform.machine().upper() in ("AMD64", "X86_64"):
        env["PROCESSOR_ARCHITECTURE"] = "AMD64"
    with tempfile.TemporaryDirectory(prefix="yang_xsim_") as work:
        def run(tool, *argv):
            result = subprocess.run([tools[tool], *argv], cwd=work, env=env,
                                    stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True, errors="replace",
                                    timeout=300, check=False)
            print(result.stdout, end="")
            result.check_returncode()
            return result.stdout

        opts = [s for inc in includes for s in ("-i", inc.as_posix())]
        run("xvlog", "-sv", *opts, *(p.as_posix() for p in files))
        run("xelab", "tb_yang_noc", "-timescale", "1ns/1ps", "-s", "noc_tb", "-mt", "2")
        log = run("xsim", "noc_tb", "-runall")
        if "YANG_NOC_PASS" not in log or "Fatal:" in log or "ERROR:" in log:
            raise SystemExit("NoC simulation did not pass")


if __name__ == "__main__":
    main()
