package com.local.haley.agent;

import android.content.*;
import android.os.*;
import java.io.IOException;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

final class LocalCode {
    static final int RUN=1,DONE=2;
    private LocalCode(){}
    static String eval(Context context,String script,String input)throws Exception{
        if(Looper.getMainLooper().isCurrentThread())throw new IOException("JavaScript cannot run on the UI thread.");
        if(script.trim().isEmpty()||script.length()>8000||input.length()>32000)throw new IOException("Code or input exceeded its limit.");
        Context c=context.getApplicationContext();
        CountDownLatch done=new CountDownLatch(1);
        AtomicReference<Bundle> response=new AtomicReference<>();
        Messenger receiver=new Messenger(new Handler(Looper.getMainLooper(),msg->{
            if(msg.what!=DONE)return false;
            response.set(msg.peekData());done.countDown();return true;
        }));
        ServiceConnection connection=new ServiceConnection(){
            @Override public void onServiceConnected(ComponentName n,IBinder service){
                try{
                    Message msg=Message.obtain(null,RUN);msg.replyTo=receiver;
                    Bundle data=new Bundle();data.putString("script",script);data.putString("input",input);msg.setData(data);
                    new Messenger(service).send(msg);
                }catch(RemoteException e){done.countDown();}
            }
            @Override public void onServiceDisconnected(ComponentName n){done.countDown();}
            @Override public void onBindingDied(ComponentName n){done.countDown();}
            @Override public void onNullBinding(ComponentName n){done.countDown();}
        };
        if(!c.bindService(new Intent(c,CodeSandboxService.class),connection,Context.BIND_AUTO_CREATE))
            throw new IOException("The isolated JavaScript worker could not start.");
        try{
            if(!done.await(5,TimeUnit.SECONDS))throw new IOException("The isolated JavaScript worker timed out.");
            Bundle r=response.get();
            if(r==null)throw new IOException("The isolated JavaScript worker stopped.");
            String result=r.getString("result","");
            if(!r.getBoolean("ok"))throw new IOException(result.isEmpty()?"The script failed.":result);
            return result;
        }finally{c.unbindService(connection);}
    }
}
