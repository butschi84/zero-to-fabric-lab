"""Which switch counter belongs to which customer, in one place (phase 10). Used by
gen_rules.py (Prometheus recording rules), grafana/gen_tenants.py (dashboard) and
x1_report.py (P10-02), so the three can never disagree. Port plan = tools/gen_configs.py.

  north_south  border1 sub-interface towards the firewall in the customer's VRF (VLAN = tenant number):
               out = customer -> internet (out-octets), in = internet -> customer (in-octets)
  east_west    bytes the customer's hosts send to each other inside the fabric: in-octets of the
               customer's access ports on both leafs minus the routed part (in-octets of the customer's
               IRB on the same leafs). Both count the frame without FCS (14 B + IP packet), measured."""
TENANTS = {"cust-a": ("ethernet-1/1", 1101, 11), "cust-b": ("ethernet-1/2", 1201, 12), "cust-c": ("ethernet-1/3", 1301, 13)}
COLOURS = {"cust-a": "#4fb3ff", "cust-b": "#ffb347", "cust-c": "#7be0a6"}
S = "srl_interface_subinterface_statistics_{}_octets"


def counters(t):
    """{name: PromQL selector} of the raw counters of customer t (each may match several series: sum them)"""
    port, vlan, sub = TENANTS[t]
    b = f'source="border1",interface_name="ethernet-1/1",subinterface_index="{sub}"'
    return {"ns_out": f"{S.format('out')}{{{b}}}", "ns_in": f"{S.format('in')}{{{b}}}",
            "access_in": f'{S.format("in")}{{source=~"leaf.",interface_name="{port}",subinterface_index="0"}}',
            "irb_in": f'{S.format("in")}{{source=~"leaf.",interface_name="irb0",subinterface_index="{vlan}"}}'}


def part(t, scope, direction=None, offset=""):
    """PromQL for one part of customer t's bytes counter (scalar-like, no labels); offset e.g. ' offset 1h'"""
    c = {k: f"sum({v}{offset})" for k, v in counters(t).items()}
    if scope == "east_west":
        return f"({c['access_in']} - {c['irb_in']})"
    if direction:
        return c[f"ns_{direction}"]
    return f"({c['ns_out']} + {c['ns_in']})"


def volume(scope=None, rng="$__range"):
    """bytes per customer in the dashboard range, straight from the raw counters: (value now) - (value one range ago),
    labelled {tenant}. scope None = all traffic of the customer."""
    out = []
    for t in TENANTS:
        scopes = [scope] if scope else ["east_west", "north_south"]
        now = " + ".join(part(t, s) for s in scopes)
        ago = " + ".join(part(t, s, offset=f" offset {rng}") for s in scopes)
        out.append(f'label_replace(({now}) - ({ago}), "tenant", "{t}", "", "")')
    return "(" + " or ".join(out) + ")"


def rate_mbit(window="1m"):
    """Mbit/s per customer (all scopes), rate() of the raw device counters, labelled {tenant}.
    rate() uses each sample's own timestamp (the device's, gnmic export-timestamps), so a sample that
    arrives late does not show up as a dip or a spike. It cannot correct a counter value that lags its
    own timestamp on the switch (X1 run 2: ~9 % one-minute dips a few times per hour, see README).
    (The recording rule tenant_bytes_total is stamped at rule evaluation time and lost exactly that;
    it is kept for long-window queries, never for rates.)"""
    out = []
    for t in TENANTS:
        c = {k: f"sum(rate({v}[{window}]))" for k, v in counters(t).items()}
        expr = f"({c['access_in']} - {c['irb_in']} + {c['ns_out']} + {c['ns_in']}) * 8 / 1e6"
        out.append(f'label_replace({expr}, "tenant", "{t}", "", "")')
    return "(" + " or ".join(out) + ")"
