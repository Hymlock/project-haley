package com.local.haley.agent;

import java.net.Inet4Address;
import java.net.Inet6Address;
import java.net.InetAddress;

/** Select an address from an already observed Android link; does no DNS or network IO. */
final class HaleyLocalAddress {
    private HaleyLocalAddress() {}

    static String select(Iterable<InetAddress> link) {
        String ipv6 = null;
        for (InetAddress address : link) {
            if (address == null || address.isAnyLocalAddress() || address.isLoopbackAddress()
                    || address.isLinkLocalAddress() || address.isMulticastAddress()) continue;
            if (address instanceof Inet4Address) return address.getHostAddress();
            if (ipv6 == null && address instanceof Inet6Address) {
                String host = address.getHostAddress();
                int zone = host.indexOf('%');
                ipv6 = zone < 0 ? host : host.substring(0, zone);
            }
        }
        return ipv6;
    }
}
