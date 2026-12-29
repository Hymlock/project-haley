package com.privateagent.private_agent

import android.content.ComponentName
import android.content.Context
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.Binder
import android.os.IBinder
import android.os.Parcel
import android.os.ParcelFileDescriptor
import android.os.Process
import androidx.annotation.Keep
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMessageCodec
import rikka.shizuku.Shizuku
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Typed file operations only. The owner starts and authorizes Shizuku in its manager. */
internal object ShizukuFiles {
    const val descriptor = "com.privateagent.private_agent.RestrictedFiles"
    fun restricted(path: String) = listOf("Android/data","Android/obb").any { path == it || path.startsWith(it + "/") }
    fun needed(call: MethodCall) = restricted(call.argument<String>("path").orEmpty()) || restricted(call.argument<String>("to").orEmpty())
    private fun allowed(c: Context): Boolean =
        c.getSharedPreferences("FlutterSharedPreferences",Context.MODE_PRIVATE).getBoolean("flutter.haley_skill_shell",false) &&
            Shizuku.pingBinder() && Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED && Shizuku.getUid() == 2000

    fun ready(context:Context) = runCatching { allowed(context) }.getOrDefault(false)

    fun run(context: Context, call: MethodCall, ws: FileWorkspace): Any? {
        check(allowed(context)) { "Start Shizuku, authorize Haley and enable the Skills shell route for restricted folders." }
        val args = Shizuku.UserServiceArgs(ComponentName(context, RestrictedFileService::class.java))
            .daemon(false).processNameSuffix("files").version(1)
        val connected = CountDownLatch(1)
        var remote: IBinder? = null
        val connection = object: ServiceConnection {
            override fun onServiceConnected(name: ComponentName, service: IBinder) { remote=service; connected.countDown() }
            override fun onServiceDisconnected(name: ComponentName) { remote=null; connected.countDown() }
        }
        Shizuku.bindUserService(args, connection)
        try {
            check(connected.await(10,TimeUnit.SECONDS)) { "Shizuku file provider did not connect" }
            val service = remote ?: error("Shizuku disconnected")
            val request = Parcel.obtain()
            val reply = Parcel.obtain()
            val callback = object: Binder() {
                override fun onTransact(code:Int,data:Parcel,result:Parcel?,flags:Int):Boolean {
                    if(code!=FIRST_CALL_TRANSACTION) return super.onTransact(code,data,result,flags)
                    val bytes=data.readLong()
                    val active=runCatching { check(allowed(context)); ws.tick(bytes) }.isSuccess
                    result?.writeInt(if(active) 1 else 0)
                    return true
                }
            }
            try {
                request.writeInterfaceToken(descriptor)
                request.writeString(ws.root.path)
                request.writeString(call.method)
                request.writeMap(call.arguments as Map<*,*>)
                request.writeStrongBinder(callback)
                check(service.transact(IBinder.FIRST_CALL_TRANSACTION,request,reply,0)) { "File provider unavailable" }
                reply.readException()
                val pipe = ParcelFileDescriptor.CREATOR.createFromParcel(reply)
                val bytes = ParcelFileDescriptor.AutoCloseInputStream(pipe).use { it.readBytes() }
                val record = StandardMessageCodec.INSTANCE.decodeMessage(ByteBuffer.wrap(bytes)) as List<*>
                check(record.first()==true) { record.last().toString() }
                return record.last()
            } finally {request.recycle(); reply.recycle()}
        } finally { Shizuku.unbindUserService(args,connection,true) }
    }
}

/** A private Shizuku UserService, not an exported Android service. */
@Keep
class RestrictedFileService : Binder() {
    override fun onTransact(code:Int, data:Parcel, reply:Parcel?, flags:Int):Boolean {
        if(code == 16777115) { Process.killProcess(Process.myPid()); return true }
        if(code != FIRST_CALL_TRANSACTION || reply == null) return super.onTransact(code,data,reply,flags)
        data.enforceInterface(ShizukuFiles.descriptor)
        check(Process.myUid()==2000)
        val root = File(requireNotNull(data.readString())).canonicalFile
        require(root.parentFile?.path == "/storage/emulated" && root.name.toIntOrNull() != null)
        val op = requireNotNull(data.readString())
        @Suppress("DEPRECATION")
        val call = MethodCall(op,data.readHashMap(javaClass.classLoader))
        require(ShizukuFiles.needed(call) && op in setOf("list","stat","search","storage","archive","copy","move","rename","mkdir","trash","restore","zip","unzip"))
        val gate = requireNotNull(data.readStrongBinder())
        val pipe = ParcelFileDescriptor.createPipe()
        Thread {
            ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]).use { output ->
                var pending=0L
                var checked=0L
                val ws=FileWorkspace(root) { n ->
                    pending+=n
                    val now=android.os.SystemClock.elapsedRealtime()
                    if(now-checked>=100 || checked==0L){
                        val a=Parcel.obtain();val b=Parcel.obtain()
                        try {
                            a.writeLong(pending)
                            check(gate.transact(FIRST_CALL_TRANSACTION,a,b,0) && b.readInt()==1) { "Permission revoked or job cancelled" }
                        } finally {a.recycle();b.recycle()}
                        pending=0;checked=now
                    }
                }
                val response=try { ws.tick(0); listOf(true,HaleyFiles.run(null,ws,call)) }
                    catch(e:Exception){listOf(false,e.message ?: e.javaClass.simpleName)}
                val buffer=StandardMessageCodec.INSTANCE.encodeMessage(response)!!
                buffer.flip()
                val bytes=ByteArray(buffer.remaining())
                buffer.get(bytes)
                output.write(bytes)
            }
        }.start()
        reply.writeNoException()
        pipe[0].writeToParcel(reply,android.os.Parcelable.PARCELABLE_WRITE_RETURN_VALUE)
        return true
    }
}
