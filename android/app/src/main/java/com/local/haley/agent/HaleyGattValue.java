package com.local.haley.agent;

/** Bluetooth SIG little-endian characteristic values. Null means unavailable. */
final class HaleyGattValue {
    static int u16(byte[] b,int i) { return (b[i]&255) | ((b[i+1]&255)<<8); }
    static int id(String key) {
        return switch(key) {
            case "gatt_bpm" -> 0x2a37;
            case "gatt_body_c" -> 0x2a1c;
            case "gatt_rpm" -> 0x2a5b;
            case "gatt_battery" -> 0x2a19;
            case "gatt_air_c" -> 0x2a6e;
            case "gatt_humidity" -> 0x2a6f;
            case "gatt_pressure" -> 0x2a6d;
            default -> -1;
        };
    }
    private int rev=-1, tick;
    Double read(String key,byte[] b) {
        if(b==null || b.length==0) return null;
        int f=b[0]&255;
        switch(id(key)) {
            case 0x2a37:
                if((f&6)==4 || b.length<2+(f&1)) return null;
                return (double)((f&1)==0 ? b[1]&255 : u16(b,1));
            case 0x2a1c:
                if(b.length<5) return null;
                int mantissa=u16(b,1) | (b[3]<<16);
                if(mantissa>=8388606 || mantissa<=-8388606) return null;
                double temp=mantissa*Math.pow(10,b[4]);
                return (f&1)==1 ? (temp-32)*5/9 : temp;
            case 0x2a5b:
                int pos=(f&1)==0 ? 1 : 7;
                if((f&2)==0 || b.length<pos+4) return null;
                int r=u16(b,pos), t=u16(b,pos+2);
                int n=(r-rev)&65535, dt=(t-tick)&65535;
                boolean first=rev<0;
                rev=r;tick=t;
                if(first || dt==0) return null;
                return n*61440.0/dt;
            case 0x2a19: return f<=100 ? (double)f : null;
            case 0x2a6e: return b.length<2 || u16(b,0)==32768 ? null : (short)u16(b,0)/100.0;
            case 0x2a6f: return b.length<2 || u16(b,0)>10000 ? null : u16(b,0)/100.0;
            case 0x2a6d:
                if(b.length<4) return null;
                long p=u16(b,0)+65536L*u16(b,2);
                return p==4294967295L ? null : p/1000.0;
            default: return null;
        }
    }
}
