#include <onnxruntime_c_api.h>
#include <stdio.h>
#include <string.h>

static int report_status(const OrtApi *api, OrtStatus *status, const char *operation) {
    if (status == NULL) return 0;
    fprintf(stderr, "%s failed: %s\n", operation, api->GetErrorMessage(status));
    return 1;
}

int main(void) {
    int exit_code = 1;
    const OrtApiBase *base = OrtGetApiBase();
    const OrtApi *api = NULL;
    OrtEnv *env = NULL;
    OrtSessionOptions *options = NULL;
    OrtSession *session = NULL;
    OrtStatus *status = NULL;

    if (base == NULL) {
        fputs("OrtGetApiBase returned null\n", stderr);
        goto done;
    }
    if (strcmp(base->GetVersionString(), "1.24.4") != 0) {
        fprintf(stderr, "Unexpected ONNX Runtime version: %s\n", base->GetVersionString());
        goto done;
    }
    api = base->GetApi(ORT_API_VERSION);
    if (api == NULL) {
        fprintf(stderr, "Runtime does not provide C API version %d\n", ORT_API_VERSION);
        goto done;
    }
    status = api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "opc-api-probe", &env);
    if (report_status(api, status, "CreateEnv")) goto done;
    status = NULL;
    if (env == NULL) {
        fputs("CreateEnv returned no environment\n", stderr);
        goto done;
    }
    status = api->CreateSessionOptions(&options);
    if (report_status(api, status, "CreateSessionOptions")) goto done;
    status = NULL;
    if (options == NULL) {
        fputs("CreateSessionOptions returned no options\n", stderr);
        goto done;
    }

    /* The absent model path gives a controlled error and tests status cleanup. */
    status = api->CreateSession(env, ORT_TSTR("/opc-onnxruntime-probe-model-missing.onnx"),
                                options, &session);
    if (status == NULL) {
        fputs("CreateSession accepted the absent probe model\n", stderr);
        goto done;
    }
    printf("CreateSession failure path: %s\n", api->GetErrorMessage(status));
    api->ReleaseStatus(status);
    status = NULL;
    if (session != NULL) {
        api->ReleaseSession(session);
        session = NULL;
    }
    exit_code = 0;
    puts("ONNX Runtime C API version 24; environment and options released");

done:
    if (status != NULL && api != NULL) api->ReleaseStatus(status);
    if (session != NULL && api != NULL) api->ReleaseSession(session);
    if (options != NULL && api != NULL) api->ReleaseSessionOptions(options);
    if (env != NULL && api != NULL) api->ReleaseEnv(env);
    return exit_code;
}
