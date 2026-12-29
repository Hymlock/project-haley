package com.local.haley.agent;

/** Run with the cached Android SDK on the classpath; no device or photo required. */
public final class HaleyPhotoOrientationTest {
    public static void main(String[] args) {
        // Known destination corners for a non-square source, to catch transposes and mirrors.
        int[][] expected = {{0,1,2,3},{1,0,3,2},{3,2,1,0},{2,3,0,1},
            {0,2,1,3},{2,0,3,1},{3,1,2,0},{1,3,0,2}};
        int[][] source = {{0,0},{11,0},{0,7},{11,7}};
        for (int n=1;n<=8;n++) {
            float[] m=HaleyPhotoOrientation.transform(n);
            if (m==null) m=new float[]{1,0,0,0,1,0,0,0,1};
            int[][] mapped=new int[4][2];
            int minX=99, maxX=-99, minY=99, maxY=-99;
            for (int i=0;i<4;i++) {
                int x=source[i][0], y=source[i][1];
                int a=(int)(m[0]*x+m[1]*y), b=(int)(m[3]*x+m[4]*y);
                mapped[i][0]=a; mapped[i][1]=b;
                minX=Math.min(minX,a); maxX=Math.max(maxX,a);
                minY=Math.min(minY,b); maxY=Math.max(maxY,b);
            }
            if (maxX-minX!=(n<=4?11:7) || maxY-minY!=(n<=4?7:11))
                throw new AssertionError("Incorrect upright dimensions for "+n);
            int[] corners = new int[4];
            for (int i=0;i<4;i++) {
                int p=(mapped[i][0]==minX?0:1)+(mapped[i][1]==minY?0:2);
                corners[p]=i;
            }
            if (!java.util.Arrays.equals(corners,expected[n-1]))
                throw new AssertionError("Incorrect display corners for "+n);
        }
        if (HaleyPhotoOrientation.transform(0)!=null || HaleyPhotoOrientation.transform(9)!=null)
            throw new AssertionError("Unknown metadata must not rotate the photograph");
        System.out.println("All 8 EXIF orientation transforms plus unknown and absent metadata passed.");
    }
}
