#ifndef DMIC_IPC4_H
#define DMIC_IPC4_H

#include "dmic_types.h"

#ifdef __cplusplus
extern "C" {
#endif

/*
 * ============================================================================
 * Intel Arrow Lake-HX / MTL-S (8086:7f50, ACE 1.5/2.0) BAR4 Register Offsets
 * ============================================================================
 * Source: @win-dmic-re (#9), verified directly in IntcOED.sys 20.40.12741.9
 *         PAGE RVA 0x112b11..0x112c79 (see docs/03-windows-dmic-re.md §3.3).
 *
 * Offsets are verified raw displacements from BAR4 (size 0x200000 = 2 MiB).
 * Human-readable names marked [xref] are cross-referenced with Linux SOF mtl.h;
 * names marked [unnamed] only have their BAR4 offset verified in IntcOED.sys.
 */
#define DMIC_PCI_VENDOR_INTEL             0x8086U
#define DMIC_PCI_DEVICE_ARL_HX_HDAS       0x7f50U
#define DMIC_PCI_SUBSYS_VENDOR_LENOVO     0x17aaU
#define DMIC_PCI_SUBSYS_DEVICE_Y7000P     0x3d73U
#define DMIC_PCI_CLASS_DSP                0x040100U
#define DMIC_BAR0_SIZE_BYTES              0x004000U   /* 16 KiB HDA regs */
#define DMIC_BAR4_SIZE_BYTES              0x200000U   /* 2 MiB ACE DSP + SRAM */

#define DMIC_ACE_REG_HFDSSCS              0x001000U   /* [xref] DSP subsystem ctl/sts */
#define DMIC_ACE_REG_001140               0x001140U   /* [unnamed] */
#define DMIC_ACE_REG_00114C               0x00114cU   /* [unnamed] */
#define DMIC_ACE_REG_001C20               0x001c20U   /* [unnamed] */
#define DMIC_ACE_REG_001D10_ARRAY4        0x001d10U   /* [unnamed] 4 x u32 stride 4 */
#define DMIC_ACE_REG_024000               0x024000U   /* [unnamed] */

#define DMIC_ACE_REG_HFIPCXTDR            0x073200U   /* [xref] Target/TX doorbell */
#define DMIC_ACE_REG_HFIPCXTDD_EXT        0x073204U   /* [xref+4] extension word */
#define DMIC_ACE_REG_HFIPCXIDR            0x073210U   /* [xref] Initiator/Host->DSP */
#define DMIC_ACE_REG_HFIPCXIDA_EXT        0x073214U   /* [xref+4] extension word */
#define DMIC_ACE_REG_HFIPCXCTL            0x073228U   /* [inferred] IPC interrupt ctl */
#define DMIC_ACE_MBOX_A_OFFSET            0x073300U   /* IPC mailbox window A (128B) */
#define DMIC_ACE_MBOX_B_OFFSET            0x073380U   /* IPC mailbox window B (128B) */
#define DMIC_ACE_MBOX_INLINE_BYTES        128U

#define DMIC_ACE_REG_162040               0x162040U   /* [unnamed] */
#define DMIC_ACE_REG_162080               0x162080U   /* [unnamed] */
#define DMIC_ACE_REG_162088               0x162088U   /* [unnamed] */
#define DMIC_ACE_REG_163200               0x163200U   /* [unnamed] */
#define DMIC_ACE_REG_163218               0x163218U   /* [unnamed] */
#define DMIC_ACE_REG_163220               0x163220U   /* [unnamed] */

#define DMIC_ACE_REG_DSP2CXCTL_PRIMARY    0x178d00U   /* [xref] Primary core ctl/rst */
#define DMIC_ACE_REG_DSP2CXCTL_EXT4       0x178d04U   /* [xref+4] */
#define DMIC_ACE_REG_DSP2CXCTL_EXT50      0x178d50U   /* [xref+0x50] */
#define DMIC_ACE_REG_17D810               0x17d810U   /* [unnamed] */

#define DMIC_ACE_SRAM_MEMWIN0_OFF         0x180000U
#define DMIC_ACE_SRAM_MEMWIN0_SIZE        0x002000U
#define DMIC_ACE_SRAM_MEMWIN1_OFF         0x188000U
#define DMIC_ACE_SRAM_MEMWIN1_SIZE        0x001000U
#define DMIC_ACE_SRAM_MEMWIN2_OFF         0x190000U
#define DMIC_ACE_SRAM_MEMWIN2_SIZE        0x008000U
#define DMIC_ACE_SRAM_MEMWIN3_OFF         0x198000U
#define DMIC_ACE_SRAM_MEMWIN3_SIZE        0x008000U
#define DMIC_ACE_SRAM_MEMWIN4_OFF         0x1a0000U
#define DMIC_ACE_SRAM_MEMWIN4_SIZE        0x002000U
#define DMIC_ACE_SRAM_MEMWIN5_OFF         0x1a8000U

/* Doorbell register bits (standard Intel cAVS/ACE HIPC convention). */
#define DMIC_IPC4_DOORBELL_BUSY           (1U << 31)
#define DMIC_IPC4_DOORBELL_DONE           (1U << 31)

/*
 * ============================================================================
 * Intel IPC4 Message Header Bit Layout (64-bit: primary u32 + extension u32)
 * ============================================================================
 * Primary header layout follows public Intel/SOF IPC4 ABI (ipc4/header.h):
 *   Bit  30     : Target (0 = FW_GEN_MSG, 1 = MODULE_MSG)
 *   Bit  29     : Direction (0 = MSG_REQUEST, 1 = MSG_REPLY)
 *   Bits 28..24 : Message type (5 bits, 0..31)
 *   Bits 23..0  : Message-specific payload (e.g., module_id / instance_id)
 *
 * NOTE: Enum ordinals below follow the public SOF IPC4 header specification
 *       and are NOT yet validated against live dsp_fw_mtl-s_qs.bin replies.
 */
#define DMIC_IPC4_TARGET_SHIFT            30U
#define DMIC_IPC4_TARGET_MASK             (1U << 30)
#define DMIC_IPC4_DIR_SHIFT               29U
#define DMIC_IPC4_DIR_MASK                (1U << 29)
#define DMIC_IPC4_TYPE_SHIFT              24U
#define DMIC_IPC4_TYPE_MASK               (0x1FU << 24)
#define DMIC_IPC4_LOW24_MASK              0x00FFFFFFU

typedef enum dmic_ipc4_target {
    DMIC_IPC4_TARGET_FW_GEN_MSG = 0,
    DMIC_IPC4_TARGET_MODULE_MSG = 1,
} dmic_ipc4_target_t;

typedef enum dmic_ipc4_dir {
    DMIC_IPC4_DIR_REQUEST = 0,
    DMIC_IPC4_DIR_REPLY   = 1,
} dmic_ipc4_dir_t;

/* Global message types (Target = FW_GEN_MSG). [Provisional SOF IPC4 spec] */
typedef enum dmic_ipc4_glb_type {
    DMIC_IPC4_GLB_BOOT_CONFIG             = 0,
    DMIC_IPC4_GLB_ROM_CONTROL             = 1,
    DMIC_IPC4_GLB_IPCGATEWAY_CMD          = 2,
    DMIC_IPC4_GLB_PERF_MEASUREMENTS_CMD   = 13,
    DMIC_IPC4_GLB_CHAIN_DMA               = 14,
    DMIC_IPC4_GLB_LOAD_MULTIPLE_MODULES   = 15,
    DMIC_IPC4_GLB_UNLOAD_MULTIPLE_MODULES = 16,
    DMIC_IPC4_GLB_CREATE_PIPELINE         = 17,
    DMIC_IPC4_GLB_DELETE_PIPELINE         = 18,
    DMIC_IPC4_GLB_SET_PIPELINE_STATE      = 19,
    DMIC_IPC4_GLB_GET_PIPELINE_STATE      = 20,
    DMIC_IPC4_GLB_GET_PIPELINE_CTX_SIZE   = 21,
    DMIC_IPC4_GLB_SAVE_PIPELINE           = 22,
    DMIC_IPC4_GLB_RESTORE_PIPELINE        = 23,
    DMIC_IPC4_GLB_LOAD_LIBRARY            = 24,
    DMIC_IPC4_GLB_INTERNAL_FW_REGS        = 25,
    DMIC_IPC4_GLB_NOTIFICATION            = 27,
} dmic_ipc4_glb_type_t;

/* Module message types (Target = MODULE_MSG). [Provisional SOF IPC4 spec] */
typedef enum dmic_ipc4_mod_type {
    DMIC_IPC4_MOD_INIT_INSTANCE        = 0,
    DMIC_IPC4_MOD_CONFIG_GET           = 1,
    DMIC_IPC4_MOD_CONFIG_SET           = 2,
    DMIC_IPC4_MOD_LARGE_CONFIG_GET     = 3,
    DMIC_IPC4_MOD_LARGE_CONFIG_SET     = 4,
    DMIC_IPC4_MOD_BIND                 = 5,
    DMIC_IPC4_MOD_UNBIND               = 6,
    DMIC_IPC4_MOD_SET_DX               = 7,
    DMIC_IPC4_MOD_SET_D0IX             = 8,
    DMIC_IPC4_MOD_ENTER_MODULE_RESTORE = 9,
    DMIC_IPC4_MOD_EXIT_MODULE_RESTORE  = 10,
    DMIC_IPC4_MOD_DELETE_INSTANCE      = 11,
} dmic_ipc4_mod_type_t;

/* Asynchronous notification subtypes under GLB_NOTIFICATION. */
typedef enum dmic_ipc4_notif_type {
    DMIC_IPC4_NOTIFY_PHRASE_DETECTED    = 4,
    DMIC_IPC4_NOTIFY_RESOURCE_EVENT     = 5,
    DMIC_IPC4_NOTIFY_LOG_BUFFER_STATUS  = 6,
    DMIC_IPC4_NOTIFY_TIMESTAMP_CAPTURED = 7,
    DMIC_IPC4_NOTIFY_FW_READY           = 8,
    DMIC_IPC4_NOTIFY_AUD_CLASS_RESULT   = 9,
    DMIC_IPC4_NOTIFY_EXCEPTION_CAUGHT   = 10,
    DMIC_IPC4_NOTIFY_MODULE_EVENT       = 12,
} dmic_ipc4_notif_type_t;

/* Pipeline execution states for SET_PIPELINE_STATE / GET_PIPELINE_STATE. */
typedef enum dmic_ipc4_pipe_state {
    DMIC_IPC4_PIPE_INVALID_STATE = 0,
    DMIC_IPC4_PIPE_UNINITIALIZED = 1,
    DMIC_IPC4_PIPE_RESET         = 2,
    DMIC_IPC4_PIPE_PAUSED        = 3,
    DMIC_IPC4_PIPE_RUNNING       = 4,
    DMIC_IPC4_PIPE_EOS           = 5,
} dmic_ipc4_pipe_state_t;

/* IPC4 firmware reply status codes (low 24 bits of reply primary). */
typedef enum dmic_ipc4_fw_status {
    DMIC_IPC4_FW_SUCCESS          = 0,
    DMIC_IPC4_FW_ERROR_INVALID    = 1,
    DMIC_IPC4_FW_OUT_OF_MEMORY    = 2,
    DMIC_IPC4_FW_BUSY             = 3,
    DMIC_IPC4_FW_FAILURE          = 4,
    DMIC_IPC4_FW_OUT_OF_MIPS      = 5,
    DMIC_IPC4_FW_INVALID_RESOURCE = 6,
    DMIC_IPC4_FW_INVALID_REQUEST  = 7,
    DMIC_IPC4_FW_MOD_NOT_LOADED   = 10,
    DMIC_IPC4_FW_UNKNOWN_MSG      = 11,
} dmic_ipc4_fw_status_t;

/* Raw 64-bit IPC4 wire header (two little-endian 32-bit registers). */
typedef struct dmic_ipc4_hdr {
    uint32_t primary;
    uint32_t extension;
} dmic_ipc4_hdr_t;

DMIC_STATIC_ASSERT(sizeof(dmic_ipc4_hdr_t) == 8, "IPC4 header must be 8 bytes");

/* Typed descriptors for encoder/decoder helpers. */
typedef struct dmic_ipc4_init_instance {
    uint16_t module_id;
    uint8_t  instance_id;
    uint8_t  core_id;
    uint8_t  proc_domain;   /* 0 = LL (low latency), 1 = DP (data processing) */
    uint8_t  ppl_id;
    uint16_t param_block_size_dw; /* Payload size in 32-bit dwords */
} dmic_ipc4_init_instance_t;

typedef struct dmic_ipc4_bind {
    uint16_t src_module_id;
    uint8_t  src_instance_id;
    uint8_t  src_queue;
    uint16_t dst_module_id;
    uint8_t  dst_instance_id;
    uint8_t  dst_queue;
} dmic_ipc4_bind_t;

typedef struct dmic_ipc4_large_config {
    uint16_t module_id;
    uint8_t  instance_id;
    uint8_t  param_id;
    uint32_t data_off_or_size; /* First fragment: total bytes; next: offset */
    bool     init_block;
    bool     final_block;
    bool     is_set;
} dmic_ipc4_large_config_t;

typedef struct dmic_ipc4_pipeline_state_cmd {
    uint8_t                ppl_id;
    dmic_ipc4_pipe_state_t state;
    bool                   multi_ppl;
    bool                   sync_stop_start;
} dmic_ipc4_pipeline_state_cmd_t;

typedef struct dmic_ipc4_create_pipeline {
    uint8_t  ppl_id;
    uint8_t  priority;
    uint16_t ppl_mem_pages;
    bool     low_power;
    uint8_t  core_id;
} dmic_ipc4_create_pipeline_t;

typedef struct dmic_ipc4_notif {
    dmic_ipc4_notif_type_t notif_type;
    uint16_t               notif_data;
    uint32_t               extension;
} dmic_ipc4_notif_t;

typedef struct dmic_ipc4_reply {
    dmic_ipc4_target_t    target;
    uint8_t               msg_type;
    dmic_ipc4_fw_status_t status;
    uint32_t              extension;
} dmic_ipc4_reply_t;

/* Header pack/unpack + wire serialization (little-endian 8 bytes). */
uint32_t dmic_ipc4_make_primary(dmic_ipc4_target_t target,
                                dmic_ipc4_dir_t dir,
                                uint8_t msg_type,
                                uint32_t low24);
dmic_ipc4_target_t dmic_ipc4_get_target(uint32_t primary);
dmic_ipc4_dir_t dmic_ipc4_get_dir(uint32_t primary);
uint8_t dmic_ipc4_get_type(uint32_t primary);
uint32_t dmic_ipc4_get_low24(uint32_t primary);

dmic_status_t dmic_ipc4_hdr_encode_le(const dmic_ipc4_hdr_t *hdr, uint8_t out[8]);
dmic_status_t dmic_ipc4_hdr_decode_le(const uint8_t in[8], dmic_ipc4_hdr_t *out);

/* Typed command encoders & decoders. */
dmic_status_t dmic_ipc4_encode_create_pipeline(const dmic_ipc4_create_pipeline_t *cmd,
                                               dmic_ipc4_hdr_t *out);
dmic_status_t dmic_ipc4_decode_create_pipeline(const dmic_ipc4_hdr_t *hdr,
                                               dmic_ipc4_create_pipeline_t *out);

dmic_status_t dmic_ipc4_encode_set_pipeline_state(const dmic_ipc4_pipeline_state_cmd_t *cmd,
                                                  dmic_ipc4_hdr_t *out);
dmic_status_t dmic_ipc4_decode_set_pipeline_state(const dmic_ipc4_hdr_t *hdr,
                                                  dmic_ipc4_pipeline_state_cmd_t *out);

dmic_status_t dmic_ipc4_encode_init_instance(const dmic_ipc4_init_instance_t *cmd,
                                             dmic_ipc4_hdr_t *out);
dmic_status_t dmic_ipc4_decode_init_instance(const dmic_ipc4_hdr_t *hdr,
                                             dmic_ipc4_init_instance_t *out);

dmic_status_t dmic_ipc4_encode_bind(const dmic_ipc4_bind_t *cmd,
                                    bool is_unbind,
                                    dmic_ipc4_hdr_t *out);
dmic_status_t dmic_ipc4_decode_bind(const dmic_ipc4_hdr_t *hdr,
                                    bool *out_is_unbind,
                                    dmic_ipc4_bind_t *out);

dmic_status_t dmic_ipc4_encode_large_config(const dmic_ipc4_large_config_t *cmd,
                                            dmic_ipc4_hdr_t *out);
dmic_status_t dmic_ipc4_decode_large_config(const dmic_ipc4_hdr_t *hdr,
                                            dmic_ipc4_large_config_t *out);

dmic_status_t dmic_ipc4_encode_module_msg(uint16_t module_id,
                                          uint8_t instance_id,
                                          dmic_ipc4_mod_type_t type,
                                          uint32_t extension,
                                          dmic_ipc4_hdr_t *out);

dmic_status_t dmic_ipc4_encode_notification(const dmic_ipc4_notif_t *notif,
                                            dmic_ipc4_hdr_t *out);
dmic_status_t dmic_ipc4_decode_notification(const dmic_ipc4_hdr_t *hdr,
                                            dmic_ipc4_notif_t *out);

dmic_status_t dmic_ipc4_decode_reply(const dmic_ipc4_hdr_t *hdr,
                                     dmic_ipc4_reply_t *out);

const char *dmic_ipc4_pipe_state_str(dmic_ipc4_pipe_state_t st);
const char *dmic_ipc4_fw_status_str(dmic_ipc4_fw_status_t st);
const char *dmic_ipc4_notif_str(dmic_ipc4_notif_type_t t);

#ifdef __cplusplus
}
#endif

#endif /* DMIC_IPC4_H */
