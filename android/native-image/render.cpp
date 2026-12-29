#include <jni.h>
#include <array>
#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include "stable-diffusion.h"

namespace {
constexpr int SIDE = 384;
std::atomic<jlong> stopped{0};
// Sampling progress of the running job for the progress bar: step in the high half, steps in the low.
std::atomic<int> progress{0};
void on_progress(int step,int steps,float,void*){progress.store(((step&0x7fff)<<16)|(steps&0xffff));}
std::mutex active_mutex, exclusive;
sd_ctx_t *active = nullptr;
jlong active_job = 0;
// Where the work runs: "" lets the engine choose (the graphics chip when this build has one),
// "cpu" keeps it on the processor. Set from Java before a picture (backendNative).
std::mutex where_mutex;
std::string where;
std::string backend_now() { std::lock_guard<std::mutex> lock(where_mutex); return where; }
bool place(sd_opt_t *load) {
    const std::string b = backend_now();
    return b.empty() || sd_opt_set_string(load, "backend", b.c_str()) == SD_STATUS_OK;
}

std::string bytes(JNIEnv *e, jbyteArray data) {
    const auto n = e->GetArrayLength(data);
    std::string value(n, '\0');
    if (n) e->GetByteArrayRegion(data, 0, n, reinterpret_cast<jbyte *>(value.data()));
    return value;
}
jbyteArray error(JNIEnv *e, std::string value) {
    value.insert(value.begin(), '-');
    if (value.size() > 1500) value.resize(1500);
    jbyteArray out = e->NewByteArray(value.size());
    if (out) e->SetByteArrayRegion(out, 0, value.size(), reinterpret_cast<const jbyte *>(value.data()));
    return out;
}
struct Active {
    explicit Active(sd_ctx_t *ctx, jlong id) {
        std::lock_guard<std::mutex> lock(active_mutex); active=ctx; active_job=id;
    }
    ~Active() {
        std::lock_guard<std::mutex> lock(active_mutex); active=nullptr;active_job=0;
    }
};
}
extern "C" JNIEXPORT void JNICALL Java_com_local_haley_agent_LocalImage_backendNative(JNIEnv *e, jclass, jbyteArray name) {
    std::string b = bytes(e, name);
    if (b.size() > 64) b.clear();
    std::lock_guard<std::mutex> lock(where_mutex);
    where = b;
}
// True when this build of the engine can use a graphics chip (OpenCL).
extern "C" JNIEXPORT jboolean JNICALL Java_com_local_haley_agent_LocalImage_hasGpuNative(JNIEnv *, jclass) {
#ifdef HALEY_IMAGE_GPU
    return JNI_TRUE;
#else
    return JNI_FALSE;
#endif
}
extern "C" JNIEXPORT jint JNICALL Java_com_local_haley_agent_LocalImage_progressNative(JNIEnv *, jclass) {
    return progress.load();
}
extern "C" JNIEXPORT void JNICALL Java_com_local_haley_agent_LocalImage_stopNative(JNIEnv *, jclass, jlong id) {
    stopped.store(id);
    std::lock_guard<std::mutex> lock(active_mutex);
    if(active && active_job==id)sd_cancel_generation(active,SD_CANCEL_ALL);
}
extern "C" JNIEXPORT jbyteArray JNICALL Java_com_local_haley_agent_LocalImage_renderNative(
    JNIEnv *e, jclass, jbyteArray path, jbyteArray input, jint seed, jlong job) {
    std::lock_guard<std::mutex> lock(exclusive);progress.store(0);sd_set_progress_callback(on_progress,nullptr);
    if(stopped.load()==job)return error(e,"Image generation stopped.");
    try{
        using Options=std::unique_ptr<sd_opt_t,decltype(&sd_opt_free)>;
        using Engine=std::unique_ptr<sd_ctx_t,decltype(&sd_ctx_free)>;
        using Result=std::unique_ptr<sd_result_t,decltype(&sd_result_free)>;
        std::string model=bytes(e,path), prompt=bytes(e,input);
        if(prompt.empty()||prompt.size()>1200)return error(e,"Use a short image prompt.");
        Options load(sd_ctx_opt_create(),sd_opt_free), gen(sd_img_gen_opt_create(),sd_opt_free);
        if(!load||!gen)return error(e,"Image engine allocation failed.");
        if(sd_opt_set_string(load.get(),"model_path",model.c_str())!=SD_STATUS_OK ||
           sd_opt_set_int(load.get(),"n_threads",4)!=SD_STATUS_OK || !place(load.get()) ||
           sd_opt_set_bool(load.get(),"run_once",true)!=SD_STATUS_OK)
            return error(e,"Could not configure the local image model.");
        sd_ctx_t *raw=nullptr;
        if(sd_ctx_create(load.get(),&raw)!=SD_STATUS_OK||!raw)return error(e,"Could not open the bundled image model.");
        Engine ctx(raw,sd_ctx_free);
        Active mark(raw,job);
        if(stopped.load()==job)return error(e,"Image generation stopped.");
        if(sd_opt_set_string(gen.get(),"prompt",prompt.c_str())!=SD_STATUS_OK ||
           sd_opt_set_int(gen.get(),"width",SIDE)!=SD_STATUS_OK ||
           sd_opt_set_int(gen.get(),"height",SIDE)!=SD_STATUS_OK ||
           sd_opt_set_int(gen.get(),"seed",static_cast<uint32_t>(seed))!=SD_STATUS_OK ||
           sd_opt_set_int(gen.get(),"sample.steps",1)!=SD_STATUS_OK ||
           sd_opt_set_float(gen.get(),"sample.guidance.txt_cfg",1.0)!=SD_STATUS_OK ||
           sd_opt_set_string(gen.get(),"sample.method","euler_a")!=SD_STATUS_OK)
            return error(e,"Could not configure the local image request.");
        sd_result_t *raw_result=nullptr;
        sd_status_t rc=sd_generate_image(ctx.get(),gen.get(),&raw_result);
        Result result(raw_result,sd_result_free);
        if(stopped.load()==job)return error(e,"Image generation stopped.");
        if(rc!=SD_STATUS_OK||!result){
            const char *reason=sd_get_last_error();
            return error(e,reason&&reason[0]?"Image engine: "+std::string(reason):"Image generation did not complete.");
        }
        auto * pixels=sd_result_get_image(result.get(),0);
        constexpr size_t n=SIDE*SIDE*3;
        if(!pixels||sd_tensor_type(pixels)!=SD_TENSOR_U8||sd_tensor_rank(pixels)!=3||
           sd_tensor_dim(pixels,0)!=3||sd_tensor_dim(pixels,1)!=SIDE||sd_tensor_dim(pixels,2)!=SIDE||
           sd_tensor_byte_size(pixels)!=n||!sd_tensor_data(pixels))
            return error(e,"Unsupported image layout returned by the bundled renderer.");
        jbyteArray output=e->NewByteArray(n+1);
        if(!output)return nullptr;
        const jbyte prefix='+';
        e->SetByteArrayRegion(output,0,1,&prefix);
        e->SetByteArrayRegion(output,1,n,reinterpret_cast<const jbyte *>(sd_tensor_data(pixels)));
        return output;
    }catch(...){return error(e,"The local image renderer did not complete.");}
}

// FLUX.2 klein: a picture from words, or a change to a picture the owner already has (ref).
// Three files: the picture model, its text model (Qwen3 4B) and the VAE. ref is RGB rows
// (refW x refH) or null. Returns '+', width (2 bytes), height (2 bytes), then RGB rows;
// or '-' and the reason. Opened for the one picture and freed after it (run_once): together
// the files are about 5 GB, which does not stay in memory beside the chat model.
extern "C" JNIEXPORT jbyteArray JNICALL Java_com_local_haley_agent_LocalImage_fluxNative(
    JNIEnv *e, jclass, jbyteArray picture, jbyteArray words, jbyteArray vae, jbyteArray input,
    jbyteArray ref, jint refW, jint refH, jint width, jint height, jint steps, jint threads, jint seed, jlong job) {
    std::lock_guard<std::mutex> lock(exclusive);progress.store(0);sd_set_progress_callback(on_progress,nullptr);
    if(stopped.load()==job)return error(e,"Image generation stopped.");
    try{
        using Options=std::unique_ptr<sd_opt_t,decltype(&sd_opt_free)>;
        using Engine=std::unique_ptr<sd_ctx_t,decltype(&sd_ctx_free)>;
        using Result=std::unique_ptr<sd_result_t,decltype(&sd_result_free)>;
        using Tensor=std::unique_ptr<sd_tensor_t,decltype(&sd_tensor_free)>;
        std::string model=bytes(e,picture), llm=bytes(e,words), decoder=bytes(e,vae), prompt=bytes(e,input);
        if(prompt.empty()||prompt.size()>1200)return error(e,"Use a short image prompt.");
        if(width<256||width>1024||height<256||height>1024||width%16||height%16||steps<1||steps>12)
            return error(e,"Unsupported picture size.");
        Options load(sd_ctx_opt_create(),sd_opt_free), gen(sd_img_gen_opt_create(),sd_opt_free);
        if(!load||!gen)return error(e,"Image engine allocation failed.");
        if(sd_opt_set_string(load.get(),"diffusion_model_path",model.c_str())!=SD_STATUS_OK ||
           sd_opt_set_string(load.get(),"llm_path",llm.c_str())!=SD_STATUS_OK ||
           sd_opt_set_string(load.get(),"vae_path",decoder.c_str())!=SD_STATUS_OK ||
           sd_opt_set_int(load.get(),"n_threads",threads<1?1:threads>8?8:threads)!=SD_STATUS_OK ||
           sd_opt_set_bool(load.get(),"enable_mmap",true)!=SD_STATUS_OK || !place(load.get()) ||
           sd_opt_set_bool(load.get(),"run_once",true)!=SD_STATUS_OK)
            return error(e,"Could not configure the picture model.");
        sd_ctx_t *raw=nullptr;
        if(sd_ctx_create(load.get(),&raw)!=SD_STATUS_OK||!raw){
            const char *reason=sd_get_last_error();
            return error(e,reason&&reason[0]?"Image engine: "+std::string(reason):"Could not open the picture model.");
        }
        Engine ctx(raw,sd_ctx_free);
        Active mark(raw,job);
        if(stopped.load()==job)return error(e,"Image generation stopped.");
        if(sd_opt_set_string(gen.get(),"prompt",prompt.c_str())!=SD_STATUS_OK ||
           sd_opt_set_int(gen.get(),"width",width)!=SD_STATUS_OK ||
           sd_opt_set_int(gen.get(),"height",height)!=SD_STATUS_OK ||
           sd_opt_set_int(gen.get(),"seed",static_cast<uint32_t>(seed))!=SD_STATUS_OK ||
           sd_opt_set_int(gen.get(),"sample.steps",steps)!=SD_STATUS_OK ||
           sd_opt_set_float(gen.get(),"sample.guidance.txt_cfg",1.0)!=SD_STATUS_OK)
            return error(e,"Could not configure the picture request.");
        if(ref){
            const size_t n=static_cast<size_t>(refW)*refH*3;
            if(refW<64||refH<64||refW>1024||refH>1024||static_cast<size_t>(e->GetArrayLength(ref))!=n)
                return error(e,"Unsupported picture to change.");
            std::string pixels(n,'\0');
            e->GetByteArrayRegion(ref,0,n,reinterpret_cast<jbyte *>(pixels.data()));
            const int64_t shape[3]={3,refW,refH};
            Tensor source(sd_tensor_create(SD_TENSOR_U8,3,shape,pixels.data(),n),sd_tensor_free);
            if(!source)return error(e,"The picture to change could not enter the model.");
            const sd_tensor_t *refs[]={source.get()};
            if(sd_opt_set_tensors(gen.get(),"ref_images",refs,1)!=SD_STATUS_OK)
                return error(e,"This build of the picture engine cannot change pictures.");
        }
        sd_result_t *raw_result=nullptr;
        sd_status_t rc=sd_generate_image(ctx.get(),gen.get(),&raw_result);
        Result result(raw_result,sd_result_free);
        if(stopped.load()==job)return error(e,"Image generation stopped.");
        if(rc!=SD_STATUS_OK||!result){
            const char *reason=sd_get_last_error();
            return error(e,reason&&reason[0]?"Image engine: "+std::string(reason):"Image generation did not complete.");
        }
        auto *pixels=sd_result_get_image(result.get(),0);
        if(!pixels||sd_tensor_type(pixels)!=SD_TENSOR_U8||sd_tensor_rank(pixels)!=3||sd_tensor_dim(pixels,0)!=3||!sd_tensor_data(pixels))
            return error(e,"Unsupported image layout returned by the renderer.");
        const int64_t w=sd_tensor_dim(pixels,1), h=sd_tensor_dim(pixels,2);
        const size_t n=static_cast<size_t>(w)*h*3;
        if(w<1||h<1||w>4096||h>4096||sd_tensor_byte_size(pixels)!=n)return error(e,"Unsupported image size returned by the renderer.");
        jbyteArray output=e->NewByteArray(n+5);
        if(!output)return nullptr;
        const jbyte head[5]={'+',static_cast<jbyte>(w>>8),static_cast<jbyte>(w&255),static_cast<jbyte>(h>>8),static_cast<jbyte>(h&255)};
        e->SetByteArrayRegion(output,0,5,head);
        e->SetByteArrayRegion(output,5,n,reinterpret_cast<const jbyte *>(sd_tensor_data(pixels)));
        return output;
    }catch(...){return error(e,"The local image renderer did not complete.");}
}
