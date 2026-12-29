package com.local.haley.agent.camera;

import android.app.Activity;
import android.os.Handler;
import android.os.Looper;
import androidx.camera.core.*;
import androidx.camera.lifecycle.ProcessCameraProvider;
import androidx.core.content.ContextCompat;
import androidx.lifecycle.*;
import java.util.function.Consumer;
import java.nio.ByteBuffer;

/** On-demand CameraX analysis only. Neither photos nor frame buffers cross the channel. */
@androidx.annotation.Keep
public final class HaleyPulse implements Runnable, DefaultLifecycleObserver {
    private final LifecycleOwner owner;
    private final Handler main=new Handler(Looper.getMainLooper());
    private final Consumer<Object> events;
    private ImageAnalysis analysis;
    private ProcessCameraProvider provider;
    private Camera camera;
    private boolean closed;
    private long last;
    private final Runnable timeout=()->fail("I could not get a clear reading.");
    private HaleyPulse(Activity a,Consumer<Object> e){ owner=(LifecycleOwner)a; events=e; }
    public static Runnable open(Activity a, Consumer<Object> e) {
        HaleyPulse p=new HaleyPulse(a,e);
        try {p.start(a);} catch(RuntimeException unavailable){p.fail("The camera is unavailable.");}
        return p;
    }
    private void start(Activity a) {
        if(!owner.getLifecycle().getCurrentState().isAtLeast(Lifecycle.State.RESUMED)) {
            fail("Keep Haley open to measure.");return;
        }
        owner.getLifecycle().addObserver(this);
        main.postDelayed(timeout,18000);
        var executor=ContextCompat.getMainExecutor(a);
        var f=ProcessCameraProvider.getInstance(a);
        f.addListener(()->{
            if(closed) return;
            try {
                provider=f.get();
                analysis=new ImageAnalysis.Builder().setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST).build();
                camera=provider.bindToLifecycle(owner,CameraSelector.DEFAULT_BACK_CAMERA,analysis);
                if(!camera.getCameraInfo().hasFlashUnit()){fail("This camera has no light.");return;}
                var torch=camera.getCameraControl().enableTorch(true);
                torch.addListener(()->{
                    if(closed) return;
                    try {torch.get();analysis.setAnalyzer(executor,this::sample);}
                    catch(Exception refused){fail("Could not turn on the camera light.");}
                },executor);
            } catch(Exception ex){fail("The back camera is unavailable.");}
        },executor);
    }
    private void sample(ImageProxy image) {
        try {
            if(closed) return;
            long t=image.getImageInfo().getTimestamp()/1000000L;
            if(last!=0 && t-last<32) return;
            last=t;
            var planes=image.getPlanes();
            double y=mean(planes[0],image.getWidth(),image.getHeight());
            double cr=mean(planes[2],image.getWidth()/2,image.getHeight()/2);
            events.accept(new double[]{t,y,cr});
        } catch(RuntimeException e){fail("I could not get a clear reading.");}
        finally {image.close();}
    }
    private static double mean(ImageProxy.PlaneProxy p,int w,int h){
        ByteBuffer b=p.getBuffer();
        double total=0;
        for(int i=0;i<16;i++) for(int k=0;k<16;k++)
            total+=b.get(b.position()+(h/4+i*h/32)*p.getRowStride()+(w/4+k*w/32)*p.getPixelStride())&255;
        return total/256;
    }
    @Override public void onPause(LifecycleOwner ignored){fail("Measurement stopped.");}
    private void fail(String message){if(!closed){run();events.accept(message);}}
    @Override public void run(){
        if(closed) return;
        closed=true; main.removeCallbacks(timeout);
        owner.getLifecycle().removeObserver(this);
        if(camera!=null) camera.getCameraControl().enableTorch(false);
        if(analysis!=null){analysis.clearAnalyzer();provider.unbind(analysis);}
    }
}
