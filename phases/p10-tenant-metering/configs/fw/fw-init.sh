#!/bin/sh
# Firewall between the customer VRFs (border1, one VLAN per customer) and the
# lab's "internet" (inet, 198.51.100.10). All customers use 10.0.0.0/24, so each
# one is mapped 1:1 to its own range on the way out (cust-a 100.64.11.0/24,
# cust-b 100.64.12.0/24, cust-c 100.64.13.0/24, NETMAP, as in phase 5) and the
# replies find their customer by connection mark, not by address.
set -e
sysctl -qw net.ipv4.ip_forward=1 net.ipv4.conf.all.rp_filter=0 net.ipv4.conf.default.rp_filter=0
ip route del default 2>/dev/null || true
ip addr add 198.51.100.1/24 dev eth2
for t in 11 12 13; do
  ip link add link eth1 name eth1.$t type vlan id $t
  ip addr add 10.250.1.$((2 * t + 1))/31 dev eth1.$t
  ip link set eth1.$t up
  sysctl -qw net.ipv4.conf.eth1/$t.rp_filter=0
  ip route add 10.0.0.0/24 via 10.250.1.$((2 * t)) dev eth1.$t table $t
  ip rule add fwmark $t table $t
  iptables -t mangle -A PREROUTING -i eth1.$t -m conntrack --ctstate NEW -j CONNMARK --set-mark $t
  iptables -t nat -A POSTROUTING -o eth2 -m connmark --mark $t -j NETMAP --to 100.64.$t.0/24
done
iptables -t mangle -A PREROUTING -j CONNMARK --restore-mark
iptables -P FORWARD DROP
iptables -A FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
for t in 11 12 13; do
  iptables -A FORWARD -i eth1.$t -o eth2 -j ACCEPT -m comment --comment "customer $t to internet"
done
iptables -A FORWARD -j DROP -m comment --comment "everything else (e.g. customer to customer)"
