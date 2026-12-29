# Haley local JavaScript donor

QuickJS-NG v0.18.0 with the existing Haley Studio JNI wrapper. The optional
bundle is supplied by the build staging process; the build verifies the exact
native binary digest and rejects additional JNI entries. Upstream license
included as QUICKJS-LICENSE and in the Android assets. Credit existing Haley
Studio Java service/client and the wrapper, not a new runtime. Current JNI is
built without libc/filesystem/system bindings. The service is nonexported,
runs under an isolated UID, and asks for no permission. No app UI or model
intent can invoke the runner in this source slice yet.