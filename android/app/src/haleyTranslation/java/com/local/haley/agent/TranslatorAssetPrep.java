package com.local.haley.agent;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.util.Locale;

/**
 * Prepares one pinned translator file in app-private storage from the copy
 * bundled in the APK. Plain Java so it is host-testable. A file without a
 * matching verification stamp (first use, interrupted copy, corruption, app
 * update) is prepared again: copied to .partial with a running SHA-256,
 * synced, checked, then moved into place atomically. Reads no other location.
 */
public final class TranslatorAssetPrep {
    private TranslatorAssetPrep(){}
    public interface Source { InputStream open(String name) throws IOException; }
    public interface Stop { boolean stopped(); }
    static final long MARGIN=64L*1024*1024;

    static String stamp(File f,long size,String sha){return size+":"+f.lastModified()+":"+sha;}

    static boolean ready(File dir,String name,long size,String sha){
        File f=new File(dir,name), mark=new File(dir,"."+name+".ok");
        if(!f.isFile()||f.length()!=size||!mark.isFile()||mark.length()>256)return false;
        try{return stamp(f,size,sha).equals(new String(Files.readAllBytes(mark.toPath()),StandardCharsets.UTF_8));}
        catch(IOException e){return false;}
    }

    public static File prepare(Source src,File dir,String name,long size,String sha,long freeBytes,Stop stop)throws Exception {
        File f=new File(dir,name), mark=new File(dir,"."+name+".ok"), part=new File(dir,name+".partial");
        if(ready(dir,name,size,sha))return f;
        if((mark.exists()&&!mark.delete())||(f.exists()&&!f.delete())||(part.exists()&&!part.delete()))
            throw new IOException("Haley could not clear an incomplete translator file. Restart Haley and try again.");
        if(freeBytes<size+MARGIN)
            throw new IOException("Free at least "+((size+MARGIN-freeBytes)/(1024*1024)+1)+" MB so Haley can prepare offline translation.");
        MessageDigest digest=MessageDigest.getInstance("SHA-256");
        long count=0;
        try{
            InputStream opened;
            try{opened=src.open(name);}
            catch(FileNotFoundException e){throw new IOException("This build does not include offline translation.");}
            try(InputStream in=opened;FileOutputStream out=new FileOutputStream(part)){
                byte[] buf=new byte[1024*1024];
                for(int n;(n=in.read(buf))!=-1;){
                    if(stop.stopped())throw new IOException("Translation stopped.");
                    count+=n;
                    if(count>size)throw new IOException("A bundled translator file has the wrong size.");
                    digest.update(buf,0,n);out.write(buf,0,n);
                }
                out.getFD().sync();
            }
            StringBuilder hex=new StringBuilder();
            for(byte b:digest.digest())hex.append(String.format(Locale.ROOT,"%02x",b&255));
            if(count!=size||!sha.contentEquals(hex))throw new IOException("A bundled translator file did not match its pinned checksum.");
            if(stop.stopped())throw new IOException("Translation stopped.");
            Files.move(part.toPath(),f.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
        }finally{
            if(part.exists())part.delete();
        }
        try(FileOutputStream out=new FileOutputStream(mark)){
            out.write(stamp(f,size,sha).getBytes(StandardCharsets.UTF_8));
            out.getFD().sync();
        }
        return f;
    }
}
