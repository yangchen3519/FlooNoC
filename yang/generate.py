"""Build the two single-hop YANG switch planes from the FlooGen graph.

Run from this checkout with FlooGen's Python dependencies installed. The
standard AXI SAM is intentionally never rendered into the YANG data path.
"""
from pathlib import Path
import argparse
import sys

from mako.template import Template

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from floogen.config_parser import parse_config
from floogen.model.network import Network

PORTS = ["sm0_di", "sm0_tma", "sm1_di", "sm1_tma",
         "l2_s0", "l2_s1", "l2_s2", "l2_s3"]


def require(ok, detail):
    if not ok:
        raise ValueError(detail)


def build():
    net = parse_config(Network, HERE / "yang_star.yml", {})
    net.create_network()
    net.compile_network()
    net.gen_routing_info()
    nis = sorted(net.graph.get_ni_nodes(), key=lambda x: x.id.id)
    routers = list(net.graph.get_rt_nodes())
    require([n.name for n in nis] == [p + "_ni" for p in PORTS],
            "YANG uses fixed NI numbering. Check endpoint order.")
    require(len(routers) == 1 and routers[0].degree == 8, "Expected one 8-port star")
    require(net.routing.route_algo.value == "SourceRouting", "SRC required")
    require(net.network_type == "axi" and len(net.protocols) == 2, "AXI profile required")
    for p in net.protocols:
        require((p.addr_width, p.data_width, p.id_width, p.user_width) == (40, 256, 13, 9),
                "Protocol widths disagree with the GPU endpoint contract")
    # FlooGen routes contain the physical 8-port output index. Compress only
    # after checking that every bidirectional binding and route is present.
    checks = 0
    for i, ni in enumerate(nis):
        require(ni.is_only_mgr() if i < 4 else ni.is_only_sbr(), ni.name)
        rt = routers[0]
        require(rt.incoming[i] == net.graph.get_edge_obj((ni.name, rt.name))
                and rt.outgoing[i] == net.graph.get_edge_obj((rt.name, ni.name)),
                "Unexpected port order for " + ni.name)
        rules = {r.id.id: r.route for r in ni.table.routes}
        for j in (range(4, 8) if i < 4 else range(4)):
            require(rules.get(j) == [(j, 3)], f"Missing direct route {i} -> {j}")
            checks += 1
    template = Template(filename=str(HERE / "yang_fabric.sv.mako"))
    return template.render(ports=[n.name for n in nis], count=len(nis)//2,
                           checked=checks).strip() + "\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    out = HERE / "rtl" / "yang_fabric.sv"
    result = build()
    if parser.parse_args().check:
        require(out.read_text(encoding="utf-8") == result, "Regenerate yang_fabric.sv")
    else:
        out.write_text(result, encoding="utf-8", newline="\n")
    print("YANG: 8 endpoints, 16 forward + 16 reverse SRC routes checked")
