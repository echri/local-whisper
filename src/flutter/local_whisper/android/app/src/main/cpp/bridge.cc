#include <jni.h>
#include <algorithm>
#include "processor.h"

extern "C" JNIEXPORT jlong JNICALL
Java_info_gabrimatic_localwhisper_MicProcessor_create(JNIEnv* env, jobject, jintArray config) {
  if (env->GetArrayLength(config) != 10) return 0;
  jint p[10];
  env->GetIntArrayRegion(config, 0, 10, p);
  const Options options{
      std::clamp(p[0], 0, 4), p[1] != 0, p[2] != 0, p[3] != 0,
      std::clamp(p[4], 1, 40), std::clamp(p[5], 0, 20), std::clamp(p[6], 1, 20),
      std::clamp(p[7], -70, -30), std::clamp(p[8], 3, 15), std::clamp(p[9], -12, 30)};
  return reinterpret_cast<jlong>(new Processor(options));
}

extern "C" JNIEXPORT void JNICALL
Java_info_gabrimatic_localwhisper_MicProcessor_process(JNIEnv* env, jobject, jlong handle,
                                                     jshortArray data, jint count, jfloatArray meter) {
  if (!handle || count <= 0 || count > 1600 || count > env->GetArrayLength(data) ||
      env->GetArrayLength(meter) != 5) return;
  jshort pcm[1600];
  env->GetShortArrayRegion(data, 0, count, pcm);
  const auto m = reinterpret_cast<Processor*>(handle)->process(pcm, count);
  const float values[]{m.inputDb, m.outputDb, m.gainDb, m.noiseDb, m.voice ? 1.f : 0.f};
  env->SetFloatArrayRegion(meter, 0, 5, values);
  env->SetShortArrayRegion(data, 0, count, pcm);
}

extern "C" JNIEXPORT void JNICALL
Java_info_gabrimatic_localwhisper_MicProcessor_destroy(JNIEnv*, jobject, jlong handle) {
  delete reinterpret_cast<Processor*>(handle);
}
