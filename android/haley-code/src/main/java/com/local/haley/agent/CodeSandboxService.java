package com.local.haley.agent;

import android.app.Service;
import android.content.Intent;
import android.os.*;
import java.nio.charset.StandardCharsets;

/** No Android capabilities are passed to the script. Android assigns a separate isolated UID. */
public final class CodeSandboxService extends Service {
    private HandlerThread thread;
    private Messenger worker;
    // Not in every download: without it the call below fails and run() answers in plain words.
    static {try{System.loadLibrary("haley_code");}catch(LinkageError notHere){}}
    private static native byte[] evaluateNative(byte[] script,byte[] input);
    @Override public void onCreate(){
        super.onCreate();thread=new HandlerThread("Haley JavaScript data worker");thread.start();
        worker=new Messenger(new Handler(thread.getLooper(),this::run));
    }
    @Override public IBinder onBind(Intent intent){return worker.getBinder();}
    @Override public void onDestroy(){if(thread!=null)thread.quitSafely();super.onDestroy();}
    private boolean run(Message msg){
        if(msg.what!=LocalCode.RUN||msg.replyTo==null)return false;
        Bundle req=msg.peekData(), answer=new Bundle();
        try{
            String script=req==null?"":req.getString("script",""),input=req==null?"":req.getString("input","");
            byte[] js=script.getBytes(StandardCharsets.UTF_8),data=input.getBytes(StandardCharsets.UTF_8);
            if(js.length==0||js.length>16000||data.length>64000)throw new IllegalArgumentException("Code or input exceeded its limit.");
            byte[] result=evaluateNative(js,data);
            if(result==null||result.length<1)throw new IllegalStateException("No result from the sandbox.");
            answer.putBoolean("ok",result[0]=='+');
            answer.putString("result",new String(result,1,result.length-1,StandardCharsets.UTF_8));
        }catch(Exception|LinkageError e){
            answer.putBoolean("ok",false);answer.putString("result",e instanceof IllegalArgumentException?e.getMessage():"The isolated script worker could not run.");
        }
        Message reply=Message.obtain(null,LocalCode.DONE);reply.setData(answer);
        try{msg.replyTo.send(reply);}catch(RemoteException ignored){}
        return true;
    }
}
