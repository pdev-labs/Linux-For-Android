#!/bin/bash
# Experimental Vulkan compute over Venus for `lfa gpu compute`.
#
# Venus carries Vulkan commands from the guest to virgl_test_server_android,
# which uses the phone's Vulkan driver. This is separate from the desktop VirGL
# path: it uses its own server, its own socket, and never changes NEED_VIRGL.
#
# Definitions only. lib/lfa-gpu.sh must be sourced before this file.

# SPIR-V for this GLSL (compiled once with glslangValidator -V):
#   #version 450
#   layout(local_size_x = 64) in;
#   layout(binding = 0) buffer Data { float v[]; } data;
#   void main() {
#       uint i = gl_GlobalInvocationID.x;
#       data.v[i] = data.v[i] * 2.0 + 1.0;
#   }
LFA_GPU_COMPUTE_SPV_B64='AwIjBwAAAQALAAgAJAAAAAAAAAARAAIAAQAAAAsABgABAAAAR0xTTC5zdGQuNDUwAAAAAA4AAwAAAAAAAQAAAA8ABgAFAAAABAAAAG1haW4AAAAACwAAABAABgAEAAAAEQAAAEAAAAABAAAAAQAAAAMAAwACAAAAwgEAAAUABAAEAAAAbWFpbgAAAAAFAAMACAAAAGkAAAAFAAgACwAAAGdsX0dsb2JhbEludm9jYXRpb25JRAAAAAUABAASAAAARGF0YQAAAAAGAAQAEgAAAAAAAAB2AAAABQAEABQAAABkYXRhAAAAAEcABAALAAAACwAAABwAAABHAAQAEQAAAAYAAAAEAAAARwADABIAAAADAAAASAAFABIAAAAAAAAAIwAAAAAAAABHAAQAFAAAACEAAAAAAAAARwAEABQAAAAiAAAAAAAAAEcABAAjAAAACwAAABkAAAATAAIAAgAAACEAAwADAAAAAgAAABUABAAGAAAAIAAAAAAAAAAgAAQABwAAAAcAAAAGAAAAFwAEAAkAAAAGAAAAAwAAACAABAAKAAAAAQAAAAkAAAA7AAQACgAAAAsAAAABAAAAKwAEAAYAAAAMAAAAAAAAACAABAANAAAAAQAAAAYAAAAWAAMAEAAAACAAAAAdAAMAEQAAABAAAAAeAAMAEgAAABEAAAAgAAQAEwAAAAIAAAASAAAAOwAEABMAAAAUAAAAAgAAABUABAAVAAAAIAAAAAEAAAArAAQAFQAAABYAAAAAAAAAIAAEABkAAAACAAAAEAAAACsABAAQAAAAHAAAAAAAAEArAAQAEAAAAB4AAAAAAIA/KwAEAAYAAAAhAAAAQAAAACsABAAGAAAAIgAAAAEAAAAsAAYACQAAACMAAAAhAAAAIgAAACIAAAA2AAUAAgAAAAQAAAAAAAAAAwAAAPgAAgAFAAAAOwAEAAcAAAAIAAAABwAAAEEABQANAAAADgAAAAsAAAAMAAAAPQAEAAYAAAAPAAAADgAAAD4AAwAIAAAADwAAAD0ABAAGAAAAFwAAAAgAAAA9AAQABgAAABgAAAAIAAAAQQAGABkAAAAaAAAAFAAAABYAAAAYAAAAPQAEABAAAAAbAAAAGgAAAIUABQAQAAAAHQAAABsAAAAcAAAAgQAFABAAAAAfAAAAHQAAAB4AAABBAAYAGQAAACAAAAAUAAAAFgAAABcAAAA+AAMAIAAAAB8AAAD9AAEAOAABAA=='

# ---------------------------------------------------------------------------
# Usage
# ---------------------------------------------------------------------------

lfa_gpu_compute_usage() {
    cat <<'HELP'
Experimental GPU compute for the phone GPU (Vulkan over Venus)

Usage: lfa gpu compute <command> [options]

  status [-i NAME] [--all]   static host/guest checks; does not start the GPU
  test   [-i NAME] [--all] [--iterations N] [--install]
                             start the Venus server and run a real Vulkan
                             compute dispatch on the phone GPU

Options:
  -i, --instance NAME        select the distribution
  --all                      every installed distribution
  --iterations N             dispatches per test (default: 8)
  --install                  install libvulkan-dev and vulkan-tools in the guest
  -h, --help                 show this help

Examples:
  lfa gpu compute status -i ubuntu
  lfa gpu compute test -i ubuntu
  lfa gpu compute test -i ubuntu --iterations 16 --install

Notes:
  This path is experimental. It uses a separate Venus server and socket and
  does not change the desktop VirGL setting (NEED_VIRGL) or the desktop.
HELP
}

# ---------------------------------------------------------------------------
# Static checks
# ---------------------------------------------------------------------------

_lfa_gpu_compute_venus_supported() {
    local _srv _help
    _srv="$(command -v virgl_test_server_android 2>/dev/null || true)"
    [ -n "$_srv" ] || return 1
    _help="$("$_srv" --help 2>&1 || true)"
    case "$_help" in
        *--venus*) return 0 ;;
    esac
    return 1
}

_lfa_gpu_compute_host_visible() {
    # Venus needs host-visible device memory to map a storage buffer. The
    # renderer implements that with minigbm or udmabuf. The Termux 1.3.0
    # build has both disabled, which leaves vkMapMemory hanging. Detect the
    # compiled-out stubs without starting a guest.
    local _lib _found=""
    for _lib in \
        "$PREFIX/opt/virglrenderer-android/lib/libvirglrenderer.so" \
        "$PREFIX/lib/libvirglrenderer.so"; do
        if [ -f "$_lib" ]; then
            _found="$_lib"
            break
        fi
    done
    if [ -z "$_found" ]; then
        printf 'unknown'
        return 0
    fi
    if grep -aq 'minigbm_allocation is not enabled' "$_found" 2>/dev/null &&
       grep -aq 'udmabuf_allocation is not enabled' "$_found" 2>/dev/null; then
        printf 'no'
    else
        printf 'yes'
    fi
    return 0
}

_lfa_gpu_compute_guest_vulkaninfo() {  # $1 = rootfs; prints the guest path
    local _rootfs="$1" _p
    for _p in usr/bin/vulkaninfo bin/vulkaninfo usr/local/bin/vulkaninfo; do
        if [ -x "$_rootfs/$_p" ]; then
            printf '%s' "/$_p"
            return 0
        fi
    done
    return 1
}

lfa_gpu_compute_status_one() {  # $1 = instance
    local _name="$1" _rootfs="" _icd="missing" _vk="missing"
    local _mali="not readable" _srv="missing" _venus="no" _hostvis="unknown"
    local _joined="" _reason
    local -a _reasons=()

    if lfa_gpu_virgl_available; then
        _srv="installed"
    else
        _reasons+=("virgl_test_server_android is missing (pkg install virglrenderer-android)")
    fi

    if _lfa_gpu_compute_venus_supported; then
        _venus="yes"
    else
        _reasons+=("the installed virgl_test_server_android has no --venus option")
    fi

    _hostvis="$(_lfa_gpu_compute_host_visible)"
    if [ "$_hostvis" = "no" ]; then
        _reasons+=("the host virglrenderer build has no host-visible allocation (minigbm/udmabuf disabled)")
    fi

    _rootfs="$(pd_rootfs "$_name" 2>/dev/null || true)"
    if [ -z "$_rootfs" ] || [ ! -d "$_rootfs" ]; then
        _reasons+=("guest rootfs not found")
    else
        if [ -f "$_rootfs/usr/share/vulkan/icd.d/virtio_icd.json" ]; then
            _icd="present"
        else
            _reasons+=("guest lacks /usr/share/vulkan/icd.d/virtio_icd.json")
        fi
        if _lfa_gpu_compute_guest_vulkaninfo "$_rootfs" >/dev/null 2>&1; then
            _vk="present"
        else
            _reasons+=("vulkaninfo is not installed in the guest")
        fi
    fi

    if [ -r /dev/mali0 ]; then
        _mali="readable"
    else
        _reasons+=("/dev/mali0 is not readable")
    fi

    echo "  instance: $_name"
    echo "    Venus server: $_srv"
    echo "    --venus:      $_venus"
    echo "    host visible: $_hostvis"
    echo "    icd:          $_icd"
    echo "    /dev/mali0:   $_mali"
    echo "    vulkaninfo:   $_vk"
    if [ ${#_reasons[@]} -eq 0 ]; then
        echo "    verdict:      phone GPU Vulkan compute available (experimental)"
        return 0
    fi
    for _reason in "${_reasons[@]}"; do
        _joined="${_joined}${_joined:+; }${_reason}"
    done
    echo "    verdict:      phone GPU compute unavailable: $_joined"
    return 0
}

lfa_gpu_compute_status() {
    local _all=0 _name
    local -a _list=()
    CLI_INSTANCE=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                if [ $# -lt 2 ] || [ -z "${2:-}" ] || [ "${2#-}" != "$2" ]; then
                    echo "Missing value for $1" >&2
                    return 2
                fi
                CLI_INSTANCE="$2"; shift 2 ;;
            --all) _all=1; shift ;;
            -h|--help) lfa_gpu_compute_usage; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    if [ "$_all" = "1" ] && [ -n "$CLI_INSTANCE" ]; then
        echo "--all and -i cannot be used together." >&2
        return 2
    fi
    if [ -n "$CLI_INSTANCE" ]; then
        if ! lfa_gpu_instance_exists "$CLI_INSTANCE"; then
            echo "No installed distribution named '$CLI_INSTANCE'." >&2
            return 1
        fi
        _list=("$CLI_INSTANCE")
    else
        mapfile -t _list < <(pd_instances)
    fi
    if [ ${#_list[@]} -eq 0 ]; then
        echo "No distributions installed." >&2
        return 1
    fi
    echo "GPU compute (experimental)"
    for _name in "${_list[@]}"; do
        lfa_gpu_compute_status_one "$_name"
    done
    return 0
}

# ---------------------------------------------------------------------------
# Test helpers
# ---------------------------------------------------------------------------

_lfa_gpu_compute_stop_server() {
    local _pid="${LFA_GPU_COMPUTE_PID:-}" _sock="${LFA_GPU_COMPUTE_SOCK:-}" _i=0
    if [ -n "$_pid" ]; then
        kill "$_pid" 2>/dev/null || true
        while [ "$_i" -lt 20 ] && kill -0 "$_pid" 2>/dev/null; do
            sleep 0.1
            _i=$((_i + 1))
        done
        kill -9 "$_pid" 2>/dev/null || true
        wait "$_pid" 2>/dev/null || true
    fi
    if [ -n "$_sock" ]; then
        rm -f "$_sock"
    fi
    LFA_GPU_COMPUTE_PID=""
    LFA_GPU_COMPUTE_SOCK=""
}

_lfa_gpu_compute_write_spirv() {  # $1 = output path
    local _out="$1"
    printf '%s' "$LFA_GPU_COMPUTE_SPV_B64" | base64 -d > "$_out" || return 1
    chmod 0644 "$_out" 2>/dev/null || true
    return 0
}

_lfa_gpu_compute_write_program() {  # $1 = output C path
    local _out="$1"
    cat > "$_out" <<'LFA_VKCOMPUTE_C'
/*
 * lfa-vkcompute.c - minimal Vulkan compute dispatch for the LFA Venus test.
 *
 * Usage: lfa-vkcompute SPIRV_FILE [ITERATIONS]
 *
 * The shader doubles each float and adds one. Starting from v[i] = i, after N
 * dispatches the expected value is (i + 1) * 2^N - 1.
 */
#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <math.h>
#include <float.h>
#include <vulkan/vulkan.h>

#define LFA_ELEMENTS 1024u
#define LFA_GROUP_SIZE 64u
#define LFA_GROUPS (LFA_ELEMENTS / LFA_GROUP_SIZE)

static const char *lfa_vk_result_name(VkResult r)
{
    switch (r) {
    case VK_SUCCESS: return "VK_SUCCESS";
    case VK_NOT_READY: return "VK_NOT_READY";
    case VK_TIMEOUT: return "VK_TIMEOUT";
    case VK_EVENT_SET: return "VK_EVENT_SET";
    case VK_EVENT_RESET: return "VK_EVENT_RESET";
    case VK_INCOMPLETE: return "VK_INCOMPLETE";
    case VK_ERROR_OUT_OF_HOST_MEMORY: return "VK_ERROR_OUT_OF_HOST_MEMORY";
    case VK_ERROR_OUT_OF_DEVICE_MEMORY: return "VK_ERROR_OUT_OF_DEVICE_MEMORY";
    case VK_ERROR_INITIALIZATION_FAILED: return "VK_ERROR_INITIALIZATION_FAILED";
    case VK_ERROR_DEVICE_LOST: return "VK_ERROR_DEVICE_LOST";
    case VK_ERROR_MEMORY_MAP_FAILED: return "VK_ERROR_MEMORY_MAP_FAILED";
    case VK_ERROR_LAYER_NOT_PRESENT: return "VK_ERROR_LAYER_NOT_PRESENT";
    case VK_ERROR_EXTENSION_NOT_PRESENT: return "VK_ERROR_EXTENSION_NOT_PRESENT";
    case VK_ERROR_FEATURE_NOT_PRESENT: return "VK_ERROR_FEATURE_NOT_PRESENT";
    case VK_ERROR_INCOMPATIBLE_DRIVER: return "VK_ERROR_INCOMPATIBLE_DRIVER";
    case VK_ERROR_TOO_MANY_OBJECTS: return "VK_ERROR_TOO_MANY_OBJECTS";
    case VK_ERROR_FORMAT_NOT_SUPPORTED: return "VK_ERROR_FORMAT_NOT_SUPPORTED";
    case VK_ERROR_UNKNOWN: return "VK_ERROR_UNKNOWN";
    default: return "unknown VkResult";
    }
}

static void lfa_vk_die(const char *msg)
{
    fprintf(stderr, "error: %s\n", msg);
    exit(1);
}

static void lfa_vk_check(VkResult r, const char *what)
{
    if (r != VK_SUCCESS) {
        fprintf(stderr, "error: %s failed: %s (%d)\n",
                what, lfa_vk_result_name(r), (int)r);
        exit(1);
    }
}

static uint32_t *lfa_vk_read_spirv(const char *path, size_t *out_words)
{
    FILE *f;
    long len;
    uint32_t *code;

    f = fopen(path, "rb");
    if (f == NULL) {
        fprintf(stderr, "error: cannot open SPIR-V file %s\n", path);
        exit(1);
    }
    if (fseek(f, 0, SEEK_END) != 0) {
        fclose(f);
        lfa_vk_die("cannot seek the SPIR-V file");
    }
    len = ftell(f);
    if (len <= 0 || (len % 4) != 0) {
        fclose(f);
        lfa_vk_die("SPIR-V file is empty or not a multiple of 4 bytes");
    }
    rewind(f);
    code = (uint32_t *)malloc((size_t)len);
    if (code == NULL) {
        fclose(f);
        lfa_vk_die("out of memory while reading SPIR-V");
    }
    if (fread(code, 1, (size_t)len, f) != (size_t)len) {
        fclose(f);
        free(code);
        lfa_vk_die("short read while reading SPIR-V");
    }
    fclose(f);
    *out_words = (size_t)len / sizeof(uint32_t);
    return code;
}

static void lfa_vk_pick_device(VkInstance inst, VkPhysicalDevice *out_phys,
                               uint32_t *out_family)
{
    uint32_t count = 0;
    uint32_t i;
    VkPhysicalDevice *devices;

    lfa_vk_check(vkEnumeratePhysicalDevices(inst, &count, NULL),
                 "vkEnumeratePhysicalDevices");
    if (count == 0)
        lfa_vk_die("no Vulkan physical devices were found");
    devices = (VkPhysicalDevice *)calloc(count, sizeof(*devices));
    if (devices == NULL)
        lfa_vk_die("out of memory while enumerating devices");
    lfa_vk_check(vkEnumeratePhysicalDevices(inst, &count, devices),
                 "vkEnumeratePhysicalDevices");

    *out_phys = VK_NULL_HANDLE;
    for (i = 0; i < count; i++) {
        uint32_t qcount = 0;
        uint32_t j;
        VkQueueFamilyProperties *families;

        vkGetPhysicalDeviceQueueFamilyProperties(devices[i], &qcount, NULL);
        if (qcount == 0)
            continue;
        families = (VkQueueFamilyProperties *)calloc(qcount, sizeof(*families));
        if (families == NULL)
            lfa_vk_die("out of memory while reading queue families");
        vkGetPhysicalDeviceQueueFamilyProperties(devices[i], &qcount, families);
        for (j = 0; j < qcount; j++) {
            if ((families[j].queueFlags & VK_QUEUE_COMPUTE_BIT) != 0) {
                *out_phys = devices[i];
                *out_family = j;
                break;
            }
        }
        free(families);
        if (*out_phys != VK_NULL_HANDLE)
            break;
    }
    free(devices);
    if (*out_phys == VK_NULL_HANDLE)
        lfa_vk_die("no Vulkan device has a compute queue");
}

static uint32_t lfa_vk_memory_type(VkPhysicalDevice phys, uint32_t bits,
                                   VkMemoryPropertyFlags want)
{
    VkPhysicalDeviceMemoryProperties props;
    uint32_t i;

    vkGetPhysicalDeviceMemoryProperties(phys, &props);
    for (i = 0; i < props.memoryTypeCount; i++) {
        if ((bits & (1u << i)) != 0 &&
            (props.memoryTypes[i].propertyFlags & want) == want)
            return i;
    }
    return UINT32_MAX;
}

static int lfa_vk_verify(const float *data, unsigned long iterations,
                         const char *label)
{
    static const uint32_t probes[] = { 0u, 1u, 2u, 63u, 64u, 511u, 1023u };
    size_t p;

    for (p = 0; p < sizeof(probes) / sizeof(probes[0]); p++) {
        uint32_t i = probes[p];
        double expected;
        double diff;
        double tolerance;
        float got = data[i];

        if (iterations > 100000UL)
            expected = INFINITY;
        else
            expected = ldexp((double)(i + 1u), (int)iterations) - 1.0;

        if (isinf(expected) || expected > (double)FLT_MAX) {
            if (!isinf((double)got) || got < 0.0f) {
                fprintf(stderr,
                        "error: %s v[%u] = %g, expected overflow to +inf\n",
                        label, i, (double)got);
                return 1;
            }
            continue;
        }
        diff = fabs((double)got - expected);
        tolerance = expected > 1.0 ? expected * 1e-4 : 1.0;
        if (!isfinite((double)got) || diff > tolerance) {
            fprintf(stderr,
                    "error: %s v[%u] = %.9g, expected %.9g (diff %.9g)\n",
                    label, i, (double)got, expected, diff);
            return 1;
        }
    }
    return 0;
}

int main(int argc, char **argv)
{
    const char *spv_path;
    unsigned long iterations;
    char *end = NULL;
    VkApplicationInfo app;
    VkInstanceCreateInfo instance_info;
    VkInstance instance = VK_NULL_HANDLE;
    VkPhysicalDevice phys = VK_NULL_HANDLE;
    VkPhysicalDeviceProperties props;
    uint32_t family = 0;
    float priority = 1.0f;
    VkDeviceQueueCreateInfo queue_info;
    VkDeviceCreateInfo device_info;
    VkDevice device = VK_NULL_HANDLE;
    VkQueue queue = VK_NULL_HANDLE;
    VkBufferCreateInfo buffer_info;
    VkBuffer buffer = VK_NULL_HANDLE;
    VkMemoryRequirements mem_req;
    VkMemoryAllocateInfo alloc_info;
    VkDeviceMemory memory = VK_NULL_HANDLE;
    void *mapped = NULL;
    float *data = NULL;
    VkDescriptorSetLayoutBinding binding;
    VkDescriptorSetLayoutCreateInfo set_layout_info;
    VkDescriptorSetLayout set_layout = VK_NULL_HANDLE;
    VkPipelineLayoutCreateInfo pipeline_layout_info;
    VkPipelineLayout pipeline_layout = VK_NULL_HANDLE;
    size_t spirv_words = 0;
    uint32_t *spirv;
    VkShaderModuleCreateInfo shader_info;
    VkShaderModule shader = VK_NULL_HANDLE;
    VkComputePipelineCreateInfo pipeline_info;
    VkPipeline pipeline = VK_NULL_HANDLE;
    VkDescriptorPoolSize pool_size;
    VkDescriptorPoolCreateInfo pool_info;
    VkDescriptorPool pool = VK_NULL_HANDLE;
    VkDescriptorSetAllocateInfo set_alloc_info;
    VkDescriptorSet descriptor_set = VK_NULL_HANDLE;
    VkDescriptorBufferInfo descriptor_buffer;
    VkWriteDescriptorSet write_set;
    VkCommandPoolCreateInfo command_pool_info;
    VkCommandPool command_pool = VK_NULL_HANDLE;
    VkCommandBufferAllocateInfo command_alloc_info;
    VkCommandBuffer command_buffer = VK_NULL_HANDLE;
    VkCommandBufferBeginInfo begin_info;
    VkMemoryBarrier memory_barrier;
    VkSubmitInfo submit_info;
    VkFenceCreateInfo fence_info;
    VkFence fence = VK_NULL_HANDLE;
    unsigned long it;
    int rc;

    if (argc < 2 || argc > 3) {
        fprintf(stderr, "usage: %s SPIRV_FILE [ITERATIONS]\n", argv[0]);
        return 2;
    }
    spv_path = argv[1];
    if (argc == 3) {
        iterations = strtoul(argv[2], &end, 10);
        if (end == argv[2] || *end != '\0' || iterations == 0) {
            fprintf(stderr, "error: iterations must be a positive integer\n");
            return 2;
        }
    } else {
        iterations = 8;
    }

    memset(&app, 0, sizeof(app));
    app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
    app.pApplicationName = "lfa-vkcompute";
    app.applicationVersion = VK_MAKE_VERSION(1, 0, 0);
    app.pEngineName = "lfa";
    app.engineVersion = VK_MAKE_VERSION(1, 0, 0);
    app.apiVersion = VK_API_VERSION_1_0;

    memset(&instance_info, 0, sizeof(instance_info));
    instance_info.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
    instance_info.pApplicationInfo = &app;
    lfa_vk_check(vkCreateInstance(&instance_info, NULL, &instance),
                 "vkCreateInstance");

    lfa_vk_pick_device(instance, &phys, &family);
    memset(&props, 0, sizeof(props));
    vkGetPhysicalDeviceProperties(phys, &props);

    printf("deviceName: %s\n", props.deviceName);
    printf("apiVersion: %u.%u.%u\n",
           VK_VERSION_MAJOR(props.apiVersion),
           VK_VERSION_MINOR(props.apiVersion),
           VK_VERSION_PATCH(props.apiVersion));
    fflush(stdout);

    memset(&queue_info, 0, sizeof(queue_info));
    queue_info.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO;
    queue_info.queueFamilyIndex = family;
    queue_info.queueCount = 1;
    queue_info.pQueuePriorities = &priority;

    memset(&device_info, 0, sizeof(device_info));
    device_info.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
    device_info.queueCreateInfoCount = 1;
    device_info.pQueueCreateInfos = &queue_info;
    lfa_vk_check(vkCreateDevice(phys, &device_info, NULL, &device),
                 "vkCreateDevice");
    vkGetDeviceQueue(device, family, 0, &queue);

    memset(&buffer_info, 0, sizeof(buffer_info));
    buffer_info.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO;
    buffer_info.size = (VkDeviceSize)(LFA_ELEMENTS * sizeof(float));
    buffer_info.usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
    buffer_info.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
    lfa_vk_check(vkCreateBuffer(device, &buffer_info, NULL, &buffer),
                 "vkCreateBuffer");

    memset(&mem_req, 0, sizeof(mem_req));
    vkGetBufferMemoryRequirements(device, buffer, &mem_req);
    memset(&alloc_info, 0, sizeof(alloc_info));
    alloc_info.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
    alloc_info.allocationSize = mem_req.size;
    alloc_info.memoryTypeIndex =
        lfa_vk_memory_type(phys, mem_req.memoryTypeBits,
                           VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
                           VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
    if (alloc_info.memoryTypeIndex == UINT32_MAX)
        lfa_vk_die("no host-visible, host-coherent memory type for the buffer");
    lfa_vk_check(vkAllocateMemory(device, &alloc_info, NULL, &memory),
                 "vkAllocateMemory");
    lfa_vk_check(vkBindBufferMemory(device, buffer, memory, 0),
                 "vkBindBufferMemory");
    lfa_vk_check(vkMapMemory(device, memory, 0, VK_WHOLE_SIZE, 0, &mapped),
                 "vkMapMemory");
    data = (float *)mapped;
    {
        uint32_t i;
        for (i = 0; i < LFA_ELEMENTS; i++)
            data[i] = (float)i;
    }

    spirv = lfa_vk_read_spirv(spv_path, &spirv_words);

    memset(&binding, 0, sizeof(binding));
    binding.binding = 0;
    binding.descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
    binding.descriptorCount = 1;
    binding.stageFlags = VK_SHADER_STAGE_COMPUTE_BIT;

    memset(&set_layout_info, 0, sizeof(set_layout_info));
    set_layout_info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
    set_layout_info.bindingCount = 1;
    set_layout_info.pBindings = &binding;
    lfa_vk_check(vkCreateDescriptorSetLayout(device, &set_layout_info, NULL,
                                             &set_layout),
                 "vkCreateDescriptorSetLayout");

    memset(&pipeline_layout_info, 0, sizeof(pipeline_layout_info));
    pipeline_layout_info.sType =
        VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO;
    pipeline_layout_info.setLayoutCount = 1;
    pipeline_layout_info.pSetLayouts = &set_layout;
    lfa_vk_check(vkCreatePipelineLayout(device, &pipeline_layout_info, NULL,
                                        &pipeline_layout),
                 "vkCreatePipelineLayout");

    memset(&shader_info, 0, sizeof(shader_info));
    shader_info.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO;
    shader_info.codeSize = spirv_words * sizeof(uint32_t);
    shader_info.pCode = spirv;
    lfa_vk_check(vkCreateShaderModule(device, &shader_info, NULL, &shader),
                 "vkCreateShaderModule");

    memset(&pipeline_info, 0, sizeof(pipeline_info));
    pipeline_info.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO;
    pipeline_info.stage.sType =
        VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
    pipeline_info.stage.stage = VK_SHADER_STAGE_COMPUTE_BIT;
    pipeline_info.stage.module = shader;
    pipeline_info.stage.pName = "main";
    pipeline_info.layout = pipeline_layout;
    lfa_vk_check(vkCreateComputePipelines(device, VK_NULL_HANDLE, 1,
                                          &pipeline_info, NULL, &pipeline),
                 "vkCreateComputePipelines");

    memset(&pool_size, 0, sizeof(pool_size));
    pool_size.type = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
    pool_size.descriptorCount = 1;

    memset(&pool_info, 0, sizeof(pool_info));
    pool_info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO;
    pool_info.maxSets = 1;
    pool_info.poolSizeCount = 1;
    pool_info.pPoolSizes = &pool_size;
    lfa_vk_check(vkCreateDescriptorPool(device, &pool_info, NULL, &pool),
                 "vkCreateDescriptorPool");

    memset(&set_alloc_info, 0, sizeof(set_alloc_info));
    set_alloc_info.sType =
        VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO;
    set_alloc_info.descriptorPool = pool;
    set_alloc_info.descriptorSetCount = 1;
    set_alloc_info.pSetLayouts = &set_layout;
    lfa_vk_check(vkAllocateDescriptorSets(device, &set_alloc_info,
                                          &descriptor_set),
                 "vkAllocateDescriptorSets");

    memset(&descriptor_buffer, 0, sizeof(descriptor_buffer));
    descriptor_buffer.buffer = buffer;
    descriptor_buffer.offset = 0;
    descriptor_buffer.range = VK_WHOLE_SIZE;

    memset(&write_set, 0, sizeof(write_set));
    write_set.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
    write_set.dstSet = descriptor_set;
    write_set.dstBinding = 0;
    write_set.descriptorCount = 1;
    write_set.descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
    write_set.pBufferInfo = &descriptor_buffer;
    vkUpdateDescriptorSets(device, 1, &write_set, 0, NULL);

    memset(&command_pool_info, 0, sizeof(command_pool_info));
    command_pool_info.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO;
    command_pool_info.queueFamilyIndex = family;
    lfa_vk_check(vkCreateCommandPool(device, &command_pool_info, NULL,
                                     &command_pool),
                 "vkCreateCommandPool");

    memset(&command_alloc_info, 0, sizeof(command_alloc_info));
    command_alloc_info.sType =
        VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO;
    command_alloc_info.commandPool = command_pool;
    command_alloc_info.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
    command_alloc_info.commandBufferCount = 1;
    lfa_vk_check(vkAllocateCommandBuffers(device, &command_alloc_info,
                                          &command_buffer),
                 "vkAllocateCommandBuffers");

    memset(&begin_info, 0, sizeof(begin_info));
    begin_info.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
    begin_info.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
    lfa_vk_check(vkBeginCommandBuffer(command_buffer, &begin_info),
                 "vkBeginCommandBuffer");
    vkCmdBindPipeline(command_buffer, VK_PIPELINE_BIND_POINT_COMPUTE, pipeline);
    vkCmdBindDescriptorSets(command_buffer, VK_PIPELINE_BIND_POINT_COMPUTE,
                            pipeline_layout, 0, 1, &descriptor_set, 0, NULL);

    memset(&memory_barrier, 0, sizeof(memory_barrier));
    memory_barrier.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
    memory_barrier.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
    memory_barrier.dstAccessMask =
        VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT;

    for (it = 0; it < iterations; it++) {
        vkCmdDispatch(command_buffer, LFA_GROUPS, 1, 1);
        if (it + 1 < iterations) {
            vkCmdPipelineBarrier(command_buffer,
                                 VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
                                 VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
                                 0, 1, &memory_barrier,
                                 0, NULL, 0, NULL);
        }
    }
    lfa_vk_check(vkEndCommandBuffer(command_buffer), "vkEndCommandBuffer");

    memset(&fence_info, 0, sizeof(fence_info));
    fence_info.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO;
    lfa_vk_check(vkCreateFence(device, &fence_info, NULL, &fence),
                 "vkCreateFence");

    memset(&submit_info, 0, sizeof(submit_info));
    submit_info.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
    submit_info.commandBufferCount = 1;
    submit_info.pCommandBuffers = &command_buffer;
    lfa_vk_check(vkQueueSubmit(queue, 1, &submit_info, fence),
                 "vkQueueSubmit");
    lfa_vk_check(vkWaitForFences(device, 1, &fence, VK_TRUE, UINT64_MAX),
                 "vkWaitForFences");
    lfa_vk_check(vkDeviceWaitIdle(device), "vkDeviceWaitIdle");

    printf("iterations: %lu\n", iterations);
    fflush(stdout);
    rc = lfa_vk_verify(data, iterations, "compute");
    if (rc != 0) {
        printf("result: failed\n");
    } else {
        printf("result: passed\n");
    }
    fflush(stdout);

    vkUnmapMemory(device, memory);
    vkDestroyFence(device, fence, NULL);
    vkDestroyCommandPool(device, command_pool, NULL);
    vkDestroyDescriptorPool(device, pool, NULL);
    vkDestroyPipeline(device, pipeline, NULL);
    vkDestroyShaderModule(device, shader, NULL);
    vkDestroyPipelineLayout(device, pipeline_layout, NULL);
    vkDestroyDescriptorSetLayout(device, set_layout, NULL);
    vkDestroyBuffer(device, buffer, NULL);
    vkFreeMemory(device, memory, NULL);
    vkDestroyDevice(device, NULL);
    vkDestroyInstance(instance, NULL);
    free(spirv);
    return rc;
}
LFA_VKCOMPUTE_C
    chmod 0644 "$_out" 2>/dev/null || true
    return 0
}

_lfa_gpu_compute_guest_missing() {  # $1 = instance, $2 = user
    lfa_gpu_guest_run "$1" "$2" bash -lc '
        PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
        export PATH
        _m=""
        command -v cc >/dev/null 2>&1 || _m="$_m cc"
        command -v vulkaninfo >/dev/null 2>&1 || _m="$_m vulkaninfo"
        [ -f /usr/include/vulkan/vulkan.h ] || _m="$_m libvulkan-dev"
        printf "LFA_VK_MISSING:%s\n" "$_m"
        [ -z "$_m" ]
    ' 2>/dev/null
}

_lfa_gpu_compute_guest_install() {  # $1 = instance
    lfa_gpu_guest_run "$1" "" bash -lc '
        set -e
        PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
        export PATH
        if command -v apt-get >/dev/null 2>&1; then
            export DEBIAN_FRONTEND=noninteractive
            _i=0
            while [ "$_i" -lt 3 ]; do
                if apt-get update -qq; then break; fi
                _i=$((_i + 1))
                sleep 3
            done
            apt-get install -y -qq build-essential libvulkan-dev vulkan-tools
        elif command -v dnf >/dev/null 2>&1; then
            dnf install -y gcc vulkan-headers vulkan-loader-devel vulkan-tools
        elif command -v zypper >/dev/null 2>&1; then
            zypper --non-interactive install gcc vulkan-devel vulkan-tools
        elif command -v pacman >/dev/null 2>&1; then
            pacman -Sy --noconfirm base-devel vulkan-headers \
                vulkan-icd-loader vulkan-tools
        elif command -v xbps-install >/dev/null 2>&1; then
            xbps-install -Sy base-devel vulkan-headers vulkan-loader-devel \
                vulkan-tools
        elif command -v apk >/dev/null 2>&1; then
            apk add build-base vulkan-headers vulkan-loader-dev vulkan-tools
        else
            echo "lfa gpu compute: no supported package manager in the guest." >&2
            exit 1
        fi
    '
}

_lfa_gpu_compute_hint() {  # $1 = instance, $2 = missing packages
    local _name="$1" _missing="$2"
    echo "[!] $_name is missing Vulkan build tools:$_missing" >&2
    echo "    Install them in the guest:" >&2
    echo "      lfa gpu compute test -i $_name --install" >&2
    echo "    Or manually:" >&2
    echo "      apt-get install libvulkan-dev vulkan-tools build-essential" >&2
}

_lfa_gpu_compute_run_instance() {  # $1 = instance, $2 = iterations, $3 = install
    local _name="$1" _iter="$2" _install="$3"
    local _user _srv _sock _log _spv _src _missing="" _out="" _rc=0
    local _i=0

    _user="$(lfa_gpu_user_for "$_name")"
    _sock="$PREFIX/tmp/lfa-venus.sock"
    _log="$PREFIX/tmp/lfa-venus.log"
    _spv="$PREFIX/tmp/lfa-venus.spv"
    _src="$PREFIX/tmp/lfa-vkcompute.c"

    LFA_GPU_COMPUTE_PID=""
    LFA_GPU_COMPUTE_SOCK=""
    trap '_lfa_gpu_compute_stop_server' EXIT
    trap '_lfa_gpu_compute_stop_server; exit 130' INT
    trap '_lfa_gpu_compute_stop_server; exit 143' TERM

    _srv="$(command -v virgl_test_server_android 2>/dev/null || true)"
    if [ -z "$_srv" ]; then
        echo "[!] virgl_test_server_android is missing." >&2
        echo "    Install it in Termux: pkg install virglrenderer-android" >&2
        return 1
    fi
    if ! _lfa_gpu_compute_venus_supported; then
        echo "[!] The installed virgl_test_server_android has no --venus option." >&2
        echo "    Install the Termux virglrenderer-android package." >&2
        return 1
    fi
    if [ "$(_lfa_gpu_compute_host_visible)" = "no" ]; then
        echo "[!] The Termux virglrenderer-android build cannot allocate" >&2
        echo "    host-visible Venus memory: minigbm and udmabuf allocation are" >&2
        echo "    compiled out. The Vulkan device enumerates, but vkMapMemory" >&2
        echo "    hangs or the guest is killed before it can verify a result." >&2
        echo "    A virglrenderer build with minigbm or udmabuf enabled is required." >&2
        return 1
    fi

    echo "    starting Venus server..."
    rm -f "$_sock"
    : > "$_log" 2>/dev/null || true
    "$_srv" --venus --no-fork --socket-path "$_sock" \
        >> "$_log" 2>&1 < /dev/null &
    LFA_GPU_COMPUTE_PID=$!
    LFA_GPU_COMPUTE_SOCK="$_sock"

    while [ "$_i" -lt 100 ]; do
        [ -S "$_sock" ] && break
        if ! kill -0 "$LFA_GPU_COMPUTE_PID" 2>/dev/null; then
            break
        fi
        sleep 0.1
        _i=$((_i + 1))
    done
    if [ ! -S "$_sock" ]; then
        echo "[!] The Venus server did not create $_sock within 10 seconds." >&2
        if [ -s "$_log" ]; then
            echo "    Last server output:" >&2
            tail -n 20 "$_log" | sed 's/^/      /' >&2
        fi
        return 1
    fi
    echo "    socket: $_sock"

    _out="$(_lfa_gpu_compute_guest_missing "$_name" "$_user")" || _rc=$?
    _missing="$(printf '%s\n' "$_out" | sed -n 's/^LFA_VK_MISSING://p' | tail -n 1)"
    if [ "$_rc" -ne 0 ] || [ -n "$_missing" ]; then
        if [ "$_install" = "1" ]; then
            echo "[*] Installing Vulkan build tools in $_name..."
            if ! _lfa_gpu_compute_guest_install "$_name"; then
                echo "[!] Package installation failed in $_name." >&2
                return 1
            fi
            _rc=0
            _out="$(_lfa_gpu_compute_guest_missing "$_name" "$_user")" || _rc=$?
            _missing="$(printf '%s\n' "$_out" | sed -n 's/^LFA_VK_MISSING://p' | tail -n 1)"
        fi
        if [ "$_rc" -ne 0 ] || [ -n "$_missing" ]; then
            _lfa_gpu_compute_hint "$_name" "$_missing"
            return 1
        fi
    fi

    if ! _lfa_gpu_compute_write_spirv "$_spv"; then
        echo "[!] Could not write $_spv." >&2
        return 1
    fi
    if ! _lfa_gpu_compute_write_program "$_src"; then
        echo "[!] Could not write $_src." >&2
        return 1
    fi

    echo "    compiling the compute program..."
    if ! lfa_gpu_guest_run "$_name" "$_user" bash -lc \
        'cc -O2 /tmp/lfa-vkcompute.c -lvulkan -o /tmp/lfa-vkcompute'; then
        echo "[!] The Vulkan compute program failed to compile in $_name." >&2
        return 1
    fi

    echo "    dispatching $((1024 / 64)) workgroups x 64 lanes, $_iter iterations"
    _rc=0
    lfa_gpu_guest_run "$_name" "$_user" bash -lc '
        export VN_DEBUG=vtest
        export VTEST_SOCKET_NAME=/tmp/lfa-venus.sock
        export VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json
        if command -v timeout >/dev/null 2>&1; then
            exec timeout 120 /tmp/lfa-vkcompute /tmp/lfa-venus.spv "$1"
        fi
        exec /tmp/lfa-vkcompute /tmp/lfa-venus.spv "$1"
    ' _ "$_iter" || _rc=$?
    if [ "$_rc" -ne 0 ]; then
        echo "[!] Vulkan compute failed in $_name (exit $_rc)." >&2
        if [ "$_rc" = "124" ] || [ "$_rc" = "134" ] || [ "$_rc" = "137" ]; then
            echo "    The dispatch stopped before it could verify its output." >&2
            echo "    A host that cannot allocate host-visible Venus memory will" >&2
            echo "    hang or be killed in vkMapMemory. Check the Termux" >&2
            echo "    virglrenderer build: it needs minigbm or udmabuf enabled." >&2
        fi
        return 1
    fi

    return 0
}

# ---------------------------------------------------------------------------
# Public commands
# ---------------------------------------------------------------------------

lfa_gpu_compute_test() {
    local _all=0 _iter="8" _install=0 _name _rc=0
    local -a _targets=()
    CLI_INSTANCE=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--instance)
                if [ $# -lt 2 ] || [ -z "${2:-}" ] || [ "${2#-}" != "$2" ]; then
                    echo "Missing value for $1" >&2
                    return 2
                fi
                CLI_INSTANCE="$2"; shift 2 ;;
            --all) _all=1; shift ;;
            --iterations)
                if [ $# -lt 2 ] || [ -z "${2:-}" ]; then
                    echo "Missing value for $1" >&2
                    return 2
                fi
                _iter="$2"; shift 2 ;;
            --install) _install=1; shift ;;
            -h|--help) lfa_gpu_compute_usage; return 0 ;;
            *) echo "Unknown option: $1" >&2; return 2 ;;
        esac
    done
    if [ "$_all" = "1" ] && [ -n "$CLI_INSTANCE" ]; then
        echo "--all and -i cannot be used together." >&2
        return 2
    fi
    case "$_iter" in
        ''|*[!0-9]*)
            echo "--iterations must be a positive integer." >&2
            return 2 ;;
    esac
    if [ "$_iter" -lt 1 ]; then
        echo "--iterations must be a positive integer." >&2
        return 2
    fi

    lfa_gpu_resolve_targets "$_all" || return 1
    _targets=("${LFA_GPU_TARGETS[@]}")
    echo "GPU compute test (experimental)"
    for _name in "${_targets[@]}"; do
        echo "  instance: $_name"
        lfa_gpu_require_conf "$_name" || {
            _rc=1
            continue
        }
        if ( _lfa_gpu_compute_run_instance "$_name" "$_iter" "$_install" ); then
            echo "    result:   passed (Vulkan compute verified)"
        else
            echo "    result:   failed" >&2
            _rc=1
        fi
    done
    return "$_rc"
}
