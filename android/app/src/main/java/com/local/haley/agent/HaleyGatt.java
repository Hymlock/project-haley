package com.local.haley.agent;

import android.bluetooth.*;
import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import java.util.*;

/** One explicitly chosen bonded source per metric. Never scans or initiates pairing. */
@SuppressWarnings("deprecation")
final class HaleyGatt extends BluetoothGattCallback {
    private static final Handler main=new Handler(Looper.getMainLooper());
    private static final Map<String,HaleyGatt> sessions=new HashMap<>();
    private static final Map<String,Double> latest=new HashMap<>();
    private static final Map<String,Long> at=new HashMap<>();
    private static UUID uuid(int id) {
        return UUID.fromString(String.format(Locale.ROOT,"0000%04x-0000-1000-8000-00805f9b34fb",id));
    }
    private final Context app;
    private final String key,address;
    private BluetoothGatt link;
    private BluetoothGattCharacteristic metric;
    private HaleyGattValue decoder=new HaleyGattValue();
    private HaleyGatt(Context c,String k,String a) {app=c.getApplicationContext();key=k;address=a;}
    static Map<String,String> devices(Context c) {
        Map<String,String> list=new LinkedHashMap<>();
        try {
            BluetoothAdapter a=c.getSystemService(BluetoothManager.class).getAdapter();
            if(a!=null && a.isEnabled()) for(BluetoothDevice d:a.getBondedDevices()) {
                if(d.getType()==BluetoothDevice.DEVICE_TYPE_CLASSIC) continue;
                String name=d.getName(), addr=d.getAddress();
                list.put(addr,(name==null ? "Sensor" : name)+" ("+addr.substring(12)+")");
            }
        } catch(RuntimeException denied) { list.clear(); }
        return list;
    }
    private static android.content.SharedPreferences prefs(Context c) {
        return c.getSharedPreferences("haley_paired_sensors",Context.MODE_PRIVATE);
    }
    static String selected(Context c,String key) {
        return key==null || HaleyGattValue.id(key)<0 ? "" : prefs(c).getString(key,"");
    }
    static synchronized boolean choose(Context c,String key,String addr,String expected) {
        final android.app.KeyguardManager guard = c.getSystemService(android.app.KeyguardManager.class);
        if (!HaleySensorRecord.sensorMutationUnlocked(guard)) return false;
        if(expected==null || !expected.equals(selected(c,key))) return false;
        if(key==null || HaleyGattValue.id(key)<0 || addr==null) return false;
        if(!addr.isEmpty() && (!devices(c).containsKey(addr) || !HaleySensorRecord.live(c).contains(key))) return false;
        if (!HaleySensorRecord.sensorMutationUnlocked(guard)) return false;
        if(addr.equals(expected)) return true;
        latest.remove(key);
        at.remove(key);
        prefs(c).edit().putString(key,addr).apply();
        refresh(c);
        return true;
    }
    // Only a salted local code goes in the sealed stream name. Keep previous
    // names for erasure even after the owner unpairs a device.
    static synchronized String stream(Context c, String key) {
        return streamFor(c, key, selected(c, key));
    }

    static synchronized String exportStream(Context c, String key, String expected) {
        final String selected = selected(c, key);
        if (expected == null || !expected.equals(selected)) return null;
        return HaleySensorExportSource.exact(selected, expected, key, streamFor(c, key, selected));
    }

    static String streamFor(Context c, String key, String address) {
        if (address.isEmpty()) return key;
        String id = HaleySensorStreams.hash(c,address);
        return id.equals("?") ? key : key + "." + id;
    }

    static synchronized Map<String,Object> forStore(Context c, Map<String,Object> row) {
        Map<String,Object> out = new HashMap<>(row);
        for (String k : row.keySet()) {
            if (!k.startsWith("gatt_")) continue;
            out.remove(k);
            String name = stream(c,k);
            Double current = value(k);
            if (current == null || name.equals(k)) continue;
            android.content.SharedPreferences history = c.getSharedPreferences("haley_gatt_history",0);
            if (!history.contains(name) && !history.edit().putBoolean(name,true).commit()) continue;
            out.put(name,current);
        }
        return out;
    }

    static Set<String> includingPast(Context c, Set<String> names) {
        if (names == null) return null;
        Set<String> out = new HashSet<>(names);
        for (String k : c.getSharedPreferences("haley_gatt_history",0).getAll().keySet()) {
            int split = k.indexOf('.');
            if (split > 0 && names.contains(k.substring(0,split))) out.add(k);
        }
        return out;
    }

    static void restart(Context c, String key, String expected) {
        final Context app = c.getApplicationContext();
        main.post(() -> {
            if (!java.util.Objects.equals(expected, selected(app, key))) return;
            HaleyGatt old = sessions.remove(key);
            if (old != null) {
                old.clear();
                try { if (old.link != null) old.link.close(); } catch (RuntimeException ignored) { }
            }
            refresh(app, key);
        });
    }

    static void refresh(Context c) { refresh(c, null); }

    private static void refresh(Context c, String only) {
        final Context app=c.getApplicationContext();
        main.post(()-> {
            Set<String> allowed=HaleySensorRecord.live(app);
            for(String k:prefs(app).getAll().keySet()) {
                if (only != null && !only.equals(k)) continue;
                String addr=allowed.contains(k)?prefs(app).getString(k,""):"";
                HaleyGatt old=sessions.get(k);
                if(old!=null && !old.address.equals(addr)) {
                    sessions.remove(k);
                    old.clear();
                    try {if(old.link!=null) old.link.close();} catch(RuntimeException ignored){}
                }
                if(addr.isEmpty() || sessions.containsKey(k)) continue;
                HaleyGatt s=new HaleyGatt(app,k,addr);
                try {
                    BluetoothAdapter a=app.getSystemService(BluetoothManager.class).getAdapter();
                    if(a==null || !a.isEnabled()) continue;
                    BluetoothDevice d=a.getRemoteDevice(addr);
                    if(d.getBondState()!=BluetoothDevice.BOND_BONDED) continue;
                    s.link=d.connectGatt(app,true,s,BluetoothDevice.TRANSPORT_LE);
                    if(s.link!=null) sessions.put(k,s);
                } catch(RuntimeException denied) { s.clear(); }
            }
        });
    }
    private void clear() {
        metric=null;
        decoder=new HaleyGattValue();
        synchronized(HaleyGatt.class){latest.remove(key);at.remove(key);}
        main.removeCallbacks(poll);
    }
    static final class Sample {
        final double value;
        final long acquiredNanos;
        Sample(double value, long acquiredNanos) {
            this.value = value;
            this.acquiredNanos = acquiredNanos;
        }
    }
    static synchronized Sample stamped(String key) {
        long ttl=key.equals("gatt_bpm") || key.equals("gatt_rpm") ? 5000 : 60000;
        Long stamp=at.get(key);
        Double value=latest.get(key);
        return stamp != null && value != null && SystemClock.elapsedRealtimeNanos()-stamp<ttl*1_000_000L
                ? new Sample(value, stamp) : null;
    }
    static Double value(String key) {
        Sample sample = stamped(key);
        return sample == null || !HaleySensorLive.accepts(key, sample.acquiredNanos) ? null : sample.value;
    }
    private final Runnable poll=new Runnable(){
        public void run(){
            if(sessions.get(key)!=HaleyGatt.this || metric==null) return;
            try { link.readCharacteristic(metric); }
            catch(RuntimeException denied){ clear();return; }
            main.postDelayed(this,15000);
        }
    };
    @Override public void onConnectionStateChange(BluetoothGatt g,int status,int state) {
        main.post(()->{
            if(sessions.get(key)!=this) return;
            clear();
            try {
                if(state==BluetoothProfile.STATE_CONNECTED && status==0) g.discoverServices();
                else if(state==BluetoothProfile.STATE_DISCONNECTED) {
                    // autoConnect already waits for range. Recreate failed registrations at a bounded rate.
                    if(status!=0) {
                        sessions.remove(key);
                        main.postDelayed(()->refresh(app),30000);
                        g.close();
                    }
                }
            } catch(RuntimeException denied) { clear(); }
        });
    }
    @Override public void onServicesDiscovered(BluetoothGatt g,int status) {
        main.post(()->{
            if(status!=0 || sessions.get(key)!=this) return;
            try {
                for(BluetoothGattService service:g.getServices()) {
                    metric=service.getCharacteristic(uuid(HaleyGattValue.id(key)));
                    if(metric==null) continue;
                    int props=metric.getProperties();
                    BluetoothGattDescriptor desc=metric.getDescriptor(uuid(0x2902));
                    if(desc!=null && (props&48)!=0 && g.setCharacteristicNotification(metric,true)){
                        desc.setValue((props&16)!=0 ? BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE :
                            BluetoothGattDescriptor.ENABLE_INDICATION_VALUE);
                        if(g.writeDescriptor(desc)) return;
                    }
                    if((props&2)!=0) main.post(poll);
                    return;
                }
            } catch(RuntimeException denied){clear();}
        });
    }
    @Override public void onDescriptorWrite(BluetoothGatt g,BluetoothGattDescriptor d,int status) {
        main.post(()->{
            if(sessions.get(key)==this && metric!=null && (metric.getProperties()&2)!=0) main.post(poll);
        });
    }
    @Override public void onCharacteristicRead(BluetoothGatt g,BluetoothGattCharacteristic ch,int status) {
        if(status==0) onCharacteristicChanged(g,ch);
    }
    @Override public void onCharacteristicChanged(BluetoothGatt g,BluetoothGattCharacteristic ch) {
        final long acquired=SystemClock.elapsedRealtimeNanos();
        byte[] data=ch.getValue();
        if(data==null) return;
        byte[] copy=data.clone();
        main.post(()->{
            if(sessions.get(key)!=this || metric!=ch || !HaleySensorRecord.live(app).contains(key)
                    || !HaleySensorLive.accepts(key, acquired)) return;
            Double v=decoder.read(key,copy);
            if(v==null || !Double.isFinite(v)) {
                synchronized(HaleyGatt.class){latest.remove(key);at.remove(key);}
                return;
            }
            synchronized(HaleyGatt.class){if(!address.equals(selected(app,key))) return; latest.put(key,v);at.put(key,acquired);}
            HaleyContextWatch.level(key,v,acquired);
        });
    }
}
