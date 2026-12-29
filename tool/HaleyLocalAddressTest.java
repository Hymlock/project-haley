package com.local.haley.agent;

import java.net.InetAddress;
import java.util.List;

public final class HaleyLocalAddressTest {
    private static void check(boolean ok) {
        if (!ok) throw new AssertionError("local link selection");
    }
    public static void main(String[] args) throws Exception {
        InetAddress loopback = InetAddress.getByAddress(new byte[]{127,0,0,1});
        InetAddress v4 = InetAddress.getByAddress(new byte[]{(byte)192,0,2,4});
        InetAddress v6 = InetAddress.getByAddress(new byte[]{32,1,13,(byte)184,0,0,0,0,0,0,0,0,0,0,0,4});
        InetAddress linkLocal = InetAddress.getByAddress(new byte[]{(byte)169,(byte)254,3,4});
        check("192.0.2.4".equals(HaleyLocalAddress.select(List.of(loopback, v6, v4))));
        check(v6.getHostAddress().equals(HaleyLocalAddress.select(List.of(loopback, linkLocal, v6))));
        check(HaleyLocalAddress.select(List.of(loopback, linkLocal)) == null);
        check(HaleyLocalAddress.select(List.of()) == null);
        System.out.println("4 local IPv4/IPv6 selection checks passed.");
    }
}
