#define _POSIX_C_SOURCE 200809L

#include "opc_onnx_bridge.h"

#include <onnxruntime_c_api.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct opc_onnx_session {
    void *library;
    const OrtApi *api;
    OrtEnv *environment;
    OrtSession *session;
    OrtMemoryInfo *memory_info;
    pthread_mutex_t lock;
    int lock_ready;
    int run_in_progress;
    int cancel_requested;
    OrtRunOptions *active_run_options;
};

typedef const OrtApiBase *(ORT_API_CALL *get_api_base_fn)(void);

static void set_error(char *error, size_t capacity, const char *message) {
    if (error == NULL || capacity == 0) return;
    snprintf(error, capacity, "%s", message == NULL ? "unknown ONNX Runtime error" : message);
}

static int fail_status(const OrtApi *api, OrtStatus *status, char *error,
                       size_t capacity, const char *operation) {
    if (status == NULL) return 0;
    const char *message = api->GetErrorMessage(status);
    if (error != NULL && capacity > 0) {
        snprintf(error, capacity, "%s: %s", operation,
                 message == NULL ? "unknown status" : message);
    }
    api->ReleaseStatus(status);
    return 1;
}

static int check_tensor_type(const OrtApi *api, OrtSession *session,
                             int is_input, size_t index,
                             ONNXTensorElementDataType expected_type,
                             size_t expected_rank, int64_t expected_last_dim,
                             char *error, size_t capacity) {
    OrtTypeInfo *type_info = NULL;
    const OrtTensorTypeAndShapeInfo *tensor_info = NULL;
    OrtStatus *status = is_input
        ? api->SessionGetInputTypeInfo(session, index, &type_info)
        : api->SessionGetOutputTypeInfo(session, index, &type_info);
    if (fail_status(api, status, error, capacity, "read model tensor type")) goto failed;
    status = api->CastTypeInfoToTensorInfo(type_info, &tensor_info);
    if (fail_status(api, status, error, capacity, "read model tensor shape")) goto failed;
    ONNXTensorElementDataType actual_type;
    status = api->GetTensorElementType(tensor_info, &actual_type);
    if (fail_status(api, status, error, capacity, "read model tensor element type")) goto failed;
    size_t rank = 0;
    status = api->GetDimensionsCount(tensor_info, &rank);
    if (fail_status(api, status, error, capacity, "read model tensor rank")) goto failed;
    if (actual_type != expected_type || rank != expected_rank) {
        set_error(error, capacity, "model tensor type or rank is incompatible");
        goto failed;
    }
    if (expected_last_dim >= 0) {
        int64_t dimensions[8] = {0};
        status = api->GetDimensions(tensor_info, dimensions, rank);
        if (fail_status(api, status, error, capacity, "read model tensor dimensions")) goto failed;
        if (dimensions[rank - 1] != expected_last_dim) {
            set_error(error, capacity, "model output dimension is incompatible");
            goto failed;
        }
    }
    api->ReleaseTypeInfo(type_info);
    return 0;

failed:
    if (type_info != NULL) api->ReleaseTypeInfo(type_info);
    return 1;
}

static int validate_names(const OrtApi *api, OrtSession *session,
                          char *error, size_t capacity) {
    OrtAllocator *allocator = NULL;
    OrtStatus *status = api->GetAllocatorWithDefaultOptions(&allocator);
    if (fail_status(api, status, error, capacity, "get ONNX allocator")) return 1;
    size_t input_count = 0;
    size_t output_count = 0;
    status = api->SessionGetInputCount(session, &input_count);
    if (fail_status(api, status, error, capacity, "read ONNX input count")) return 1;
    status = api->SessionGetOutputCount(session, &output_count);
    if (fail_status(api, status, error, capacity, "read ONNX output count")) return 1;
    if (input_count != 3 || output_count != 1) {
        set_error(error, capacity, "model must have three inputs and one output");
        return 1;
    }

    static const char *required_inputs[] = {
        "input_ids", "attention_mask", "token_type_ids"
    };
    int found[3] = {0, 0, 0};
    for (size_t index = 0; index < input_count; index++) {
        char *name = NULL;
        status = api->SessionGetInputName(session, index, allocator, &name);
        if (fail_status(api, status, error, capacity, "read ONNX input name")) return 1;
        size_t required = 3;
        for (size_t slot = 0; slot < 3; slot++) {
            if (strcmp(name, required_inputs[slot]) == 0) {
                required = slot;
                break;
            }
        }
        status = api->AllocatorFree(allocator, name);
        if (fail_status(api, status, error, capacity, "free ONNX input name")) return 1;
        if (required == 3 || found[required]) {
            set_error(error, capacity, "model has an unexpected input name");
            return 1;
        }
        found[required] = 1;
        if (check_tensor_type(api, session, 1, index,
                              ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, 2, -1,
                              error, capacity)) return 1;
    }
    if (!found[0] || !found[1] || !found[2]) {
        set_error(error, capacity, "model is missing a required input name");
        return 1;
    }
    char *output_name = NULL;
    status = api->SessionGetOutputName(session, 0, allocator, &output_name);
    if (fail_status(api, status, error, capacity, "read ONNX output name")) return 1;
    int output_name_ok = strcmp(output_name, "last_hidden_state") == 0;
    status = api->AllocatorFree(allocator, output_name);
    if (fail_status(api, status, error, capacity, "free ONNX output name")) return 1;
    if (!output_name_ok) {
        set_error(error, capacity, "model output name is not last_hidden_state");
        return 1;
    }
    return check_tensor_type(api, session, 0, 0,
                             ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, 3, 384,
                             error, capacity);
}

int opc_onnx_create(const char *runtime_path, const char *model_path,
                    opc_onnx_session **result, char *error, size_t error_capacity) {
    if (result == NULL || runtime_path == NULL || model_path == NULL) {
        set_error(error, error_capacity, "runtime path, model path, and result are required");
        return 1;
    }
    *result = NULL;
    opc_onnx_session *instance = calloc(1, sizeof(*instance));
    if (instance == NULL) {
        set_error(error, error_capacity, "cannot allocate ONNX session wrapper");
        return 1;
    }
    instance->library = dlopen(runtime_path, RTLD_NOW | RTLD_LOCAL);
    if (instance->library == NULL) {
        set_error(error, error_capacity, dlerror());
        goto failed;
    }
    get_api_base_fn get_api_base = NULL;
    void *symbol = dlsym(instance->library, "OrtGetApiBase");
    if (symbol == NULL) {
        set_error(error, error_capacity, "ONNX Runtime does not export OrtGetApiBase");
        goto failed;
    }
    memcpy(&get_api_base, &symbol, sizeof(get_api_base));
    const OrtApiBase *base = get_api_base();
    if (base == NULL || base->GetApi == NULL || base->GetVersionString == NULL) {
        set_error(error, error_capacity, "ONNX Runtime API base is incomplete");
        goto failed;
    }
    const char *version = base->GetVersionString();
    if (version == NULL || strcmp(version, "1.24.4") != 0) {
        set_error(error, error_capacity, "ONNX Runtime version does not match 1.24.4");
        goto failed;
    }
    instance->api = base->GetApi(ORT_API_VERSION);
    if (instance->api == NULL) {
        set_error(error, error_capacity, "ONNX Runtime API version 24 is unavailable");
        goto failed;
    }
    OrtStatus *status = instance->api->CreateEnv(ORT_LOGGING_LEVEL_WARNING,
                                                  "opc-embed", &instance->environment);
    if (fail_status(instance->api, status, error, error_capacity, "create ONNX environment")) goto failed;
    OrtSessionOptions *options = NULL;
    status = instance->api->CreateSessionOptions(&options);
    if (fail_status(instance->api, status, error, error_capacity, "create ONNX options")) goto failed;
    int options_failed = 0;
    options_failed |= fail_status(instance->api,
        instance->api->SetIntraOpNumThreads(options, 1), error, error_capacity,
        "set ONNX intra-op threads");
    options_failed |= fail_status(instance->api,
        instance->api->SetInterOpNumThreads(options, 1), error, error_capacity,
        "set ONNX inter-op threads");
    options_failed |= fail_status(instance->api,
        instance->api->SetSessionExecutionMode(options, ORT_SEQUENTIAL), error, error_capacity,
        "set ONNX execution mode");
    options_failed |= fail_status(instance->api,
        instance->api->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL),
        error, error_capacity, "set ONNX graph optimization");
    if (!options_failed) {
        status = instance->api->CreateSession(instance->environment, model_path,
                                                options, &instance->session);
        options_failed = fail_status(instance->api, status, error, error_capacity,
                                     "create ONNX session");
    }
    instance->api->ReleaseSessionOptions(options);
    if (options_failed) goto failed;
    if (validate_names(instance->api, instance->session, error, error_capacity)) goto failed;
    status = instance->api->CreateCpuMemoryInfo(OrtArenaAllocator,
                                                OrtMemTypeDefault,
                                                &instance->memory_info);
    if (fail_status(instance->api, status, error, error_capacity,
                    "create ONNX CPU memory info")) goto failed;
    if (pthread_mutex_init(&instance->lock, NULL) != 0) {
        set_error(error, error_capacity, "cannot initialize ONNX session lock");
        goto failed;
    }
    instance->lock_ready = 1;
    *result = instance;
    return 0;

failed:
    opc_onnx_destroy(instance);
    return 1;
}

static int make_tensor(opc_onnx_session *instance, const int64_t *data,
                       size_t batch_size, size_t sequence_length,
                       OrtValue **value, char *error, size_t capacity,
                       const char *name) {
    int64_t dimensions[2] = {(int64_t)batch_size, (int64_t)sequence_length};
    size_t element_count = batch_size * sequence_length;
    OrtStatus *status = instance->api->CreateTensorWithDataAsOrtValue(
        instance->memory_info, (void *)data, element_count * sizeof(int64_t),
        dimensions, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, value);
    return fail_status(instance->api, status, error, capacity, name);
}

int opc_onnx_run(opc_onnx_session *instance, const int64_t *input_ids,
                 const int64_t *attention_mask, const int64_t *token_type_ids,
                 size_t batch_size, size_t sequence_length, float *output,
                 char *error, size_t error_capacity) {
    if (instance == NULL || input_ids == NULL || attention_mask == NULL ||
        token_type_ids == NULL || output == NULL || batch_size == 0 ||
        batch_size > 64 || sequence_length == 0 || sequence_length > 512 ||
        batch_size > SIZE_MAX / sequence_length ||
        batch_size * sequence_length > SIZE_MAX / (384 * sizeof(float))) {
        set_error(error, error_capacity, "invalid ONNX input dimensions or buffers");
        return 1;
    }
    pthread_mutex_lock(&instance->lock);
    instance->run_in_progress = 1;
    instance->cancel_requested = 0;
    pthread_mutex_unlock(&instance->lock);
    OrtValue *inputs[3] = {NULL, NULL, NULL};
    OrtValue *outputs[1] = {NULL};
    OrtRunOptions *run_options = NULL;
    int failed = 0;
    failed |= make_tensor(instance, input_ids, batch_size, sequence_length,
                          &inputs[0], error, error_capacity, "create input_ids tensor");
    if (!failed) failed |= make_tensor(instance, attention_mask, batch_size,
        sequence_length, &inputs[1], error, error_capacity, "create attention_mask tensor");
    if (!failed) failed |= make_tensor(instance, token_type_ids, batch_size,
        sequence_length, &inputs[2], error, error_capacity, "create token_type_ids tensor");
    if (!failed) failed |= fail_status(instance->api,
        instance->api->CreateRunOptions(&run_options), error, error_capacity,
        "create ONNX run options");
    if (failed) goto cleanup;

    static const char *input_names[] = {
        "input_ids", "attention_mask", "token_type_ids"
    };
    static const char *output_names[] = {"last_hidden_state"};
    pthread_mutex_lock(&instance->lock);
    instance->active_run_options = run_options;
    if (instance->cancel_requested) {
        OrtStatus *cancel_status = instance->api->RunOptionsSetTerminate(run_options);
        failed = fail_status(instance->api, cancel_status, error, error_capacity,
                             "terminate cancelled ONNX run");
    }
    pthread_mutex_unlock(&instance->lock);
    if (!failed) {
        OrtStatus *status = instance->api->Run(instance->session, run_options,
            input_names, (const OrtValue *const *)inputs, 3,
            output_names, 1, outputs);
        failed = fail_status(instance->api, status, error, error_capacity,
                             "run ONNX session");
    }
    pthread_mutex_lock(&instance->lock);
    instance->active_run_options = NULL;
    pthread_mutex_unlock(&instance->lock);
    if (failed) goto cleanup;

    OrtTensorTypeAndShapeInfo *shape_info = NULL;
    OrtStatus *status = instance->api->GetTensorTypeAndShape(outputs[0], &shape_info);
    failed = fail_status(instance->api, status, error, error_capacity,
                         "read ONNX output shape");
    if (!failed) {
        size_t rank = 0;
        int64_t dimensions[3] = {0, 0, 0};
        ONNXTensorElementDataType element_type;
        failed |= fail_status(instance->api,
            instance->api->GetDimensionsCount(shape_info, &rank), error,
            error_capacity, "read ONNX output rank");
        if (!failed && rank == 3) {
            failed |= fail_status(instance->api,
                instance->api->GetDimensions(shape_info, dimensions, 3), error,
                error_capacity, "read ONNX output dimensions");
            failed |= fail_status(instance->api,
                instance->api->GetTensorElementType(shape_info, &element_type),
                error, error_capacity, "read ONNX output type");
        } else if (!failed) {
            set_error(error, error_capacity, "ONNX output rank is not three");
            failed = 1;
        }
        if (!failed && (element_type != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT ||
            dimensions[0] != (int64_t)batch_size ||
            dimensions[1] != (int64_t)sequence_length || dimensions[2] != 384)) {
            set_error(error, error_capacity, "ONNX output dimensions do not match the profile");
            failed = 1;
        }
        if (!failed) {
            void *output_data = NULL;
            failed |= fail_status(instance->api,
                instance->api->GetTensorMutableData(outputs[0], &output_data),
                error, error_capacity, "read ONNX output data");
            if (!failed) {
                memcpy(output, output_data,
                       batch_size * sequence_length * 384 * sizeof(float));
            }
        }
    }
    if (shape_info != NULL) instance->api->ReleaseTensorTypeAndShapeInfo(shape_info);

cleanup:
    for (size_t index = 0; index < 3; index++) {
        if (inputs[index] != NULL) instance->api->ReleaseValue(inputs[index]);
    }
    if (outputs[0] != NULL) instance->api->ReleaseValue(outputs[0]);
    if (run_options != NULL) instance->api->ReleaseRunOptions(run_options);
    pthread_mutex_lock(&instance->lock);
    instance->active_run_options = NULL;
    instance->cancel_requested = 0;
    instance->run_in_progress = 0;
    pthread_mutex_unlock(&instance->lock);
    return failed;
}

int opc_onnx_cancel(opc_onnx_session *instance, char *error,
                    size_t error_capacity) {
    if (instance == NULL) {
        set_error(error, error_capacity, "ONNX session is not open");
        return 1;
    }
    pthread_mutex_lock(&instance->lock);
    if (!instance->run_in_progress) {
        pthread_mutex_unlock(&instance->lock);
        return 2;
    }
    instance->cancel_requested = 1;
    OrtStatus *status = instance->active_run_options == NULL ? NULL :
        instance->api->RunOptionsSetTerminate(instance->active_run_options);
    int failed = fail_status(instance->api, status, error, error_capacity,
                             "cancel ONNX run");
    pthread_mutex_unlock(&instance->lock);
    return failed;
}

void opc_onnx_destroy(opc_onnx_session *instance) {
    if (instance == NULL) return;
    if (instance->api != NULL) {
        if (instance->memory_info != NULL) instance->api->ReleaseMemoryInfo(instance->memory_info);
        if (instance->session != NULL) instance->api->ReleaseSession(instance->session);
        if (instance->environment != NULL) instance->api->ReleaseEnv(instance->environment);
    }
    if (instance->lock_ready) pthread_mutex_destroy(&instance->lock);
    if (instance->library != NULL) dlclose(instance->library);
    free(instance);
}
