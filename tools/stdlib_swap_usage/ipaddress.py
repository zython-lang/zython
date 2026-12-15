import ipaddress
from ipaddress import ip_address, ip_network, ip_interface, IPv4Address, IPv6Address, IPv4Network, summarize_address_range, collapse_addresses

a = ip_address("192.168.1.10")
print(a, a.version, a.is_private, a.is_loopback, int(a), a + 5, a.packed, a.reverse_pointer)
n = ip_network("10.0.0.0/30")
print(n, n.num_addresses, list(n.hosts()), n.netmask, n.broadcast_address, ip_address("10.0.0.2") in n)
print(ip_network("192.168.0.0/24").subnets(new_prefix=26).__next__(), ip_network("10.1.2.3/8", strict=False))
i = ip_interface("192.168.1.5/24")
print(i, i.network, i.ip, i.with_netmask)
v6 = ip_address("2001:db8::1")
print(v6, v6.exploded, v6.is_global, v6.compressed, IPv6Address("::1").is_loopback)
print(list(summarize_address_range(IPv4Address("1.1.1.0"), IPv4Address("1.1.1.5"))))
print(list(collapse_addresses([ip_network("10.0.0.0/25"), ip_network("10.0.0.128/25")])))
try:
    ip_address("999.1.1.1")
except ValueError as e:
    print("ValueError", e)
print(ip_network("10.0.0.0/24").overlaps(ip_network("10.0.0.128/25")), IPv4Network("0.0.0.0/0").prefixlen, ip_address(3232235777))
