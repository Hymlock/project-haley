package com.local.haley.agent;

public class HaleyFallCheckTest {
    static int sent;
    static void require(boolean b) { if (!b) throw new AssertionError(); }
    static boolean motion(int kind) {
        HaleyContextWatch.Fall f = new HaleyContextWatch.Fall();
        for (int i=0; i<1600; i++) {
            double m = switch (kind) {
                case 0 -> i < 10 ? 1 : i == 10 ? 42 : i < 110 ? 10+6*Math.sin(i) : 9.8;
                case 1 -> i == 0 ? 40 : i < 400 ? 9.8 : 10+4*Math.sin(i);
                case 2 -> 10+3*Math.sin(i);
                case 3 -> 12+11*Math.sin(i);
                default -> i == 3 ? 23 : 9.8;
            };
            if (f.see(m,i*20L)) return true;
        }
        return false;
    }
    public static void main(String[] args) {
        for (int i=0;i<5;i++) require(motion(i) == (i==0));
        HaleyFallCheck f = new HaleyFallCheck();
        java.util.function.BooleanSupplier sender = () -> { sent++; return true; };
        f.begin("old","A","1");
        require(f.cancel("old"));
        require(!f.send("old",true,"A","1",sender));
        f.begin("next","B","2");
        require(!f.cancel("old"));
        require(!f.send("next",true,"B","1",sender));
        f.begin("third","C","3");
        require(!f.send("third",false,"C","3",sender));
        f.begin("four","C","3");
        require(!f.send("four",true,"B","3",sender));
        require(sent==0);
        f.begin("help","C","3");
        require(f.send(null,true,"C","3",sender));
        require(!f.send("help",true,"C","3",sender));
        require(sent==1);
        f.begin("timeout","C","3");
        require(!f.send("timeout",true,"C","3",()->false));
        require(!f.pending());
        System.out.println("Five motion traces and six countdown scenarios passed");
    }
}
