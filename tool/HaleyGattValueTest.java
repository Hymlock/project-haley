package com.local.haley.agent;
public class HaleyGattValueTest {
    static final HaleyGattValue v=new HaleyGattValue();
    static void check(String key,Double expected,int... bytes) {
        byte[] data=new byte[bytes.length];
        for(int i=0;i<data.length;i++) data[i]=(byte)bytes[i];
        if(!java.util.Objects.equals(expected,v.read("gatt_"+key,data))) throw new AssertionError(key);
    }
    public static void main(String[] args) {
        check("bpm",72.,0,72);check("bpm",260.,1,4,1);check("bpm",null,4,88);
        check("bpm",null,1,4);check("body_c",0.,1,32,0,0,0);
        check("body_c",null,0,255,255,127,0);
        check("rpm",null,2,255,255,0,254);check("rpm",60.,2,0,0,0,2);
        check("battery",null,255);check("battery",90.,90);
        check("air_c",-1.,156,255);check("humidity",50.,136,19);
        check("pressure",1000.,64,66,15,0);
        System.out.println("13 Bluetooth fixture checks passed");
    }
}
