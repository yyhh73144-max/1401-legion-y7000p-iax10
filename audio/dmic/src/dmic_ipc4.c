#include "dmic_ipc4.h"

uint32_t dmic_ipc4_make_primary(dmic_ipc4_target_t target,
                                dmic_ipc4_dir_t dir,
                                uint8_t msg_type,
                                uint32_t low24) {
    return (((uint32_t)target & 0x1U) << DMIC_IPC4_TARGET_SHIFT) |
           (((uint32_t)dir & 0x1U) << DMIC_IPC4_DIR_SHIFT) |
           (((uint32_t)msg_type & 0x1FU) << DMIC_IPC4_TYPE_SHIFT) |
           (low24 & DMIC_IPC4_LOW24_MASK);
}

dmic_ipc4_target_t dmic_ipc4_get_target(uint32_t primary) {
    return (dmic_ipc4_target_t)((primary & DMIC_IPC4_TARGET_MASK) >> DMIC_IPC4_TARGET_SHIFT);
}

dmic_ipc4_dir_t dmic_ipc4_get_dir(uint32_t primary) {
    return (dmic_ipc4_dir_t)((primary & DMIC_IPC4_DIR_MASK) >> DMIC_IPC4_DIR_SHIFT);
}

uint8_t dmic_ipc4_get_type(uint32_t primary) {
    return (uint8_t)((primary & DMIC_IPC4_TYPE_MASK) >> DMIC_IPC4_TYPE_SHIFT);
}

uint32_t dmic_ipc4_get_low24(uint32_t primary) {
    return primary & DMIC_IPC4_LOW24_MASK;
}

dmic_status_t dmic_ipc4_hdr_encode_le(const dmic_ipc4_hdr_t *hdr, uint8_t out[8]) {
    if (hdr == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    dmic_write_le32(out + 0, hdr->primary);
    dmic_write_le32(out + 4, hdr->extension);
    return DMIC_OK;
}

dmic_status_t dmic_ipc4_hdr_decode_le(const uint8_t in[8], dmic_ipc4_hdr_t *out) {
    if (in == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    out->primary = dmic_read_le32(in + 0);
    out->extension = dmic_read_le32(in + 4);
    return DMIC_OK;
}

/*
 * CREATE_PIPELINE (Global, Request):
 *   primary[10:0]  = ppl_mem_size (in 4KB pages)
 *   primary[15:11] = ppl_priority (5 bits)
 *   primary[23:16] = ppl_instance_id (8 bits)
 *   ext[0] = lp (low power), ext[4:1] = core_id (4 bits).
 */
dmic_status_t dmic_ipc4_encode_create_pipeline(const dmic_ipc4_create_pipeline_t *cmd,
                                               dmic_ipc4_hdr_t *out) {
    uint32_t low24;
    uint32_t ext;
    if (cmd == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (cmd->ppl_mem_pages > 0x7FFU || cmd->priority > 0x1FU || cmd->core_id > 0x0FU) {
        return DMIC_ERR_BOUNDS;
    }
    low24 = ((uint32_t)cmd->ppl_mem_pages & 0x7FFU) |
            (((uint32_t)cmd->priority & 0x1FU) << 11) |
            (((uint32_t)cmd->ppl_id & 0xFFU) << 16);
    ext = (cmd->low_power ? 1U : 0U) | (((uint32_t)cmd->core_id & 0x0FU) << 1);
    out->primary = dmic_ipc4_make_primary(DMIC_IPC4_TARGET_FW_GEN_MSG,
                                          DMIC_IPC4_DIR_REQUEST,
                                          (uint8_t)DMIC_IPC4_GLB_CREATE_PIPELINE,
                                          low24);
    out->extension = ext;
    return DMIC_OK;
}

dmic_status_t dmic_ipc4_decode_create_pipeline(const dmic_ipc4_hdr_t *hdr,
                                               dmic_ipc4_create_pipeline_t *out) {
    uint32_t low24;
    if (hdr == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dmic_ipc4_get_target(hdr->primary) != DMIC_IPC4_TARGET_FW_GEN_MSG ||
        dmic_ipc4_get_dir(hdr->primary) != DMIC_IPC4_DIR_REQUEST ||
        dmic_ipc4_get_type(hdr->primary) != (uint8_t)DMIC_IPC4_GLB_CREATE_PIPELINE) {
        return DMIC_ERR_BAD_MAGIC;
    }
    low24 = dmic_ipc4_get_low24(hdr->primary);
    out->ppl_mem_pages = (uint16_t)(low24 & 0x7FFU);
    out->priority = (uint8_t)((low24 >> 11) & 0x1FU);
    out->ppl_id = (uint8_t)((low24 >> 16) & 0xFFU);
    out->low_power = (hdr->extension & 1U) != 0U;
    out->core_id = (uint8_t)((hdr->extension >> 1) & 0x0FU);
    return DMIC_OK;
}

/*
 * SET_PIPELINE_STATE (Global, Request):
 *   primary[15:0]  = state
 *   primary[23:16] = ppl_id
 *   ext[0] = multi_ppl, ext[1] = sync_stop_start
 */
dmic_status_t dmic_ipc4_encode_set_pipeline_state(const dmic_ipc4_pipeline_state_cmd_t *cmd,
                                                  dmic_ipc4_hdr_t *out) {
    uint32_t low24;
    if (cmd == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (cmd->state < DMIC_IPC4_PIPE_INVALID_STATE || cmd->state > DMIC_IPC4_PIPE_EOS) {
        return DMIC_ERR_UNSUPPORTED;
    }
    low24 = ((uint32_t)cmd->state & 0xFFFFU) | (((uint32_t)cmd->ppl_id & 0xFFU) << 16);
    out->primary = dmic_ipc4_make_primary(DMIC_IPC4_TARGET_FW_GEN_MSG,
                                          DMIC_IPC4_DIR_REQUEST,
                                          (uint8_t)DMIC_IPC4_GLB_SET_PIPELINE_STATE,
                                          low24);
    out->extension = (cmd->multi_ppl ? 1U : 0U) | (cmd->sync_stop_start ? 2U : 0U);
    return DMIC_OK;
}

dmic_status_t dmic_ipc4_decode_set_pipeline_state(const dmic_ipc4_hdr_t *hdr,
                                                  dmic_ipc4_pipeline_state_cmd_t *out) {
    uint32_t low24;
    uint32_t st_val;
    if (hdr == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dmic_ipc4_get_target(hdr->primary) != DMIC_IPC4_TARGET_FW_GEN_MSG ||
        dmic_ipc4_get_dir(hdr->primary) != DMIC_IPC4_DIR_REQUEST ||
        dmic_ipc4_get_type(hdr->primary) != (uint8_t)DMIC_IPC4_GLB_SET_PIPELINE_STATE) {
        return DMIC_ERR_BAD_MAGIC;
    }
    low24 = dmic_ipc4_get_low24(hdr->primary);
    st_val = low24 & 0xFFFFU;
    if (st_val > (uint32_t)DMIC_IPC4_PIPE_EOS) {
        return DMIC_ERR_UNSUPPORTED;
    }
    out->state = (dmic_ipc4_pipe_state_t)st_val;
    out->ppl_id = (uint8_t)((low24 >> 16) & 0xFFU);
    out->multi_ppl = (hdr->extension & 1U) != 0U;
    out->sync_stop_start = (hdr->extension & 2U) != 0U;
    return DMIC_OK;
}

/*
 * INIT_INSTANCE (Module, Request):
 *   primary[15:0]  = module_id
 *   primary[23:16] = instance_id
 *   ext[15:0]  = param_block_size_dw
 *   ext[23:16] = ppl_id
 *   ext[27:24] = core_id
 *   ext[28]    = proc_domain (0=LL, 1=DP)
 */
dmic_status_t dmic_ipc4_encode_init_instance(const dmic_ipc4_init_instance_t *cmd,
                                             dmic_ipc4_hdr_t *out) {
    uint32_t low24;
    uint32_t ext;
    if (cmd == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (cmd->core_id > 0x0FU || cmd->proc_domain > 1U) {
        return DMIC_ERR_BOUNDS;
    }
    low24 = ((uint32_t)cmd->module_id & 0xFFFFU) | (((uint32_t)cmd->instance_id & 0xFFU) << 16);
    ext = ((uint32_t)cmd->param_block_size_dw & 0xFFFFU) |
          (((uint32_t)cmd->ppl_id & 0xFFU) << 16) |
          (((uint32_t)cmd->core_id & 0x0FU) << 24) |
          (((uint32_t)cmd->proc_domain & 0x1U) << 28);
    out->primary = dmic_ipc4_make_primary(DMIC_IPC4_TARGET_MODULE_MSG,
                                          DMIC_IPC4_DIR_REQUEST,
                                          (uint8_t)DMIC_IPC4_MOD_INIT_INSTANCE,
                                          low24);
    out->extension = ext;
    return DMIC_OK;
}

dmic_status_t dmic_ipc4_decode_init_instance(const dmic_ipc4_hdr_t *hdr,
                                             dmic_ipc4_init_instance_t *out) {
    uint32_t low24;
    if (hdr == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dmic_ipc4_get_target(hdr->primary) != DMIC_IPC4_TARGET_MODULE_MSG ||
        dmic_ipc4_get_dir(hdr->primary) != DMIC_IPC4_DIR_REQUEST ||
        dmic_ipc4_get_type(hdr->primary) != (uint8_t)DMIC_IPC4_MOD_INIT_INSTANCE) {
        return DMIC_ERR_BAD_MAGIC;
    }
    low24 = dmic_ipc4_get_low24(hdr->primary);
    out->module_id = (uint16_t)(low24 & 0xFFFFU);
    out->instance_id = (uint8_t)((low24 >> 16) & 0xFFU);
    out->param_block_size_dw = (uint16_t)(hdr->extension & 0xFFFFU);
    out->ppl_id = (uint8_t)((hdr->extension >> 16) & 0xFFU);
    out->core_id = (uint8_t)((hdr->extension >> 24) & 0x0FU);
    out->proc_domain = (uint8_t)((hdr->extension >> 28) & 0x1U);
    return DMIC_OK;
}

/*
 * BIND / UNBIND (Module, Request):
 *   primary[15:0]  = src_module_id
 *   primary[23:16] = src_instance_id
 *   ext[15:0]  = dst_module_id
 *   ext[23:16] = dst_instance_id
 *   ext[26:24] = dst_queue
 *   ext[29:27] = src_queue
 */
dmic_status_t dmic_ipc4_encode_bind(const dmic_ipc4_bind_t *cmd,
                                    bool is_unbind,
                                    dmic_ipc4_hdr_t *out) {
    uint32_t low24;
    uint32_t ext;
    uint8_t msg_type;
    if (cmd == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (cmd->src_queue > 7U || cmd->dst_queue > 7U) {
        return DMIC_ERR_BOUNDS;
    }
    msg_type = is_unbind ? (uint8_t)DMIC_IPC4_MOD_UNBIND : (uint8_t)DMIC_IPC4_MOD_BIND;
    low24 = ((uint32_t)cmd->src_module_id & 0xFFFFU) |
            (((uint32_t)cmd->src_instance_id & 0xFFU) << 16);
    ext = ((uint32_t)cmd->dst_module_id & 0xFFFFU) |
          (((uint32_t)cmd->dst_instance_id & 0xFFU) << 16) |
          (((uint32_t)cmd->dst_queue & 0x7U) << 24) |
          (((uint32_t)cmd->src_queue & 0x7U) << 27);
    out->primary = dmic_ipc4_make_primary(DMIC_IPC4_TARGET_MODULE_MSG,
                                          DMIC_IPC4_DIR_REQUEST,
                                          msg_type,
                                          low24);
    out->extension = ext;
    return DMIC_OK;
}

dmic_status_t dmic_ipc4_decode_bind(const dmic_ipc4_hdr_t *hdr,
                                    bool *out_is_unbind,
                                    dmic_ipc4_bind_t *out) {
    uint8_t msg_type;
    uint32_t low24;
    if (hdr == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dmic_ipc4_get_target(hdr->primary) != DMIC_IPC4_TARGET_MODULE_MSG ||
        dmic_ipc4_get_dir(hdr->primary) != DMIC_IPC4_DIR_REQUEST) {
        return DMIC_ERR_BAD_MAGIC;
    }
    msg_type = dmic_ipc4_get_type(hdr->primary);
    if (msg_type != (uint8_t)DMIC_IPC4_MOD_BIND && msg_type != (uint8_t)DMIC_IPC4_MOD_UNBIND) {
        return DMIC_ERR_BAD_MAGIC;
    }
    low24 = dmic_ipc4_get_low24(hdr->primary);
    out->src_module_id = (uint16_t)(low24 & 0xFFFFU);
    out->src_instance_id = (uint8_t)((low24 >> 16) & 0xFFU);
    out->dst_module_id = (uint16_t)(hdr->extension & 0xFFFFU);
    out->dst_instance_id = (uint8_t)((hdr->extension >> 16) & 0xFFU);
    out->dst_queue = (uint8_t)((hdr->extension >> 24) & 0x7U);
    out->src_queue = (uint8_t)((hdr->extension >> 27) & 0x7U);
    if (out_is_unbind != NULL) {
        *out_is_unbind = (msg_type == (uint8_t)DMIC_IPC4_MOD_UNBIND);
    }
    return DMIC_OK;
}

/*
 * LARGE_CONFIG_GET / SET (Module, Request):
 *   primary[15:0]  = module_id
 *   primary[23:16] = instance_id
 *   ext[19:0]  = data_off_or_size (20 bits, max 1 MiB - 1)
 *   ext[27:20] = param_id
 *   ext[28]    = final_block
 *   ext[29]    = init_block
 */
dmic_status_t dmic_ipc4_encode_large_config(const dmic_ipc4_large_config_t *cmd,
                                            dmic_ipc4_hdr_t *out) {
    uint32_t low24;
    uint32_t ext;
    uint8_t msg_type;
    if (cmd == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (cmd->data_off_or_size > 0xFFFFFU) {
        return DMIC_ERR_BOUNDS;
    }
    msg_type = cmd->is_set ? (uint8_t)DMIC_IPC4_MOD_LARGE_CONFIG_SET
                           : (uint8_t)DMIC_IPC4_MOD_LARGE_CONFIG_GET;
    low24 = ((uint32_t)cmd->module_id & 0xFFFFU) | (((uint32_t)cmd->instance_id & 0xFFU) << 16);
    ext = (cmd->data_off_or_size & 0xFFFFFU) |
          (((uint32_t)cmd->param_id & 0xFFU) << 20) |
          (cmd->final_block ? (1U << 28) : 0U) |
          (cmd->init_block ? (1U << 29) : 0U);
    out->primary = dmic_ipc4_make_primary(DMIC_IPC4_TARGET_MODULE_MSG,
                                          DMIC_IPC4_DIR_REQUEST,
                                          msg_type,
                                          low24);
    out->extension = ext;
    return DMIC_OK;
}

dmic_status_t dmic_ipc4_decode_large_config(const dmic_ipc4_hdr_t *hdr,
                                            dmic_ipc4_large_config_t *out) {
    uint8_t msg_type;
    uint32_t low24;
    if (hdr == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dmic_ipc4_get_target(hdr->primary) != DMIC_IPC4_TARGET_MODULE_MSG ||
        dmic_ipc4_get_dir(hdr->primary) != DMIC_IPC4_DIR_REQUEST) {
        return DMIC_ERR_BAD_MAGIC;
    }
    msg_type = dmic_ipc4_get_type(hdr->primary);
    if (msg_type != (uint8_t)DMIC_IPC4_MOD_LARGE_CONFIG_SET &&
        msg_type != (uint8_t)DMIC_IPC4_MOD_LARGE_CONFIG_GET) {
        return DMIC_ERR_BAD_MAGIC;
    }
    low24 = dmic_ipc4_get_low24(hdr->primary);
    out->module_id = (uint16_t)(low24 & 0xFFFFU);
    out->instance_id = (uint8_t)((low24 >> 16) & 0xFFU);
    out->data_off_or_size = hdr->extension & 0xFFFFFU;
    out->param_id = (uint8_t)((hdr->extension >> 20) & 0xFFU);
    out->final_block = (hdr->extension & (1U << 28)) != 0U;
    out->init_block = (hdr->extension & (1U << 29)) != 0U;
    out->is_set = (msg_type == (uint8_t)DMIC_IPC4_MOD_LARGE_CONFIG_SET);
    return DMIC_OK;
}

dmic_status_t dmic_ipc4_encode_module_msg(uint16_t module_id,
                                          uint8_t instance_id,
                                          dmic_ipc4_mod_type_t type,
                                          uint32_t extension,
                                          dmic_ipc4_hdr_t *out) {
    uint32_t low24;
    if (out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    low24 = ((uint32_t)module_id & 0xFFFFU) | (((uint32_t)instance_id & 0xFFU) << 16);
    out->primary = dmic_ipc4_make_primary(DMIC_IPC4_TARGET_MODULE_MSG,
                                          DMIC_IPC4_DIR_REQUEST,
                                          (uint8_t)type,
                                          low24);
    out->extension = extension;
    return DMIC_OK;
}

/*
 * GLB_NOTIFICATION (Global, Request from DSP -> Host):
 *   primary[15:0]  = notif_data
 *   primary[23:16] = notif_type
 */
dmic_status_t dmic_ipc4_encode_notification(const dmic_ipc4_notif_t *notif,
                                            dmic_ipc4_hdr_t *out) {
    uint32_t low24;
    if (notif == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    low24 = ((uint32_t)notif->notif_data & 0xFFFFU) |
            (((uint32_t)notif->notif_type & 0xFFU) << 16);
    out->primary = dmic_ipc4_make_primary(DMIC_IPC4_TARGET_FW_GEN_MSG,
                                          DMIC_IPC4_DIR_REQUEST,
                                          (uint8_t)DMIC_IPC4_GLB_NOTIFICATION,
                                          low24);
    out->extension = notif->extension;
    return DMIC_OK;
}

dmic_status_t dmic_ipc4_decode_notification(const dmic_ipc4_hdr_t *hdr,
                                            dmic_ipc4_notif_t *out) {
    uint32_t low24;
    if (hdr == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dmic_ipc4_get_target(hdr->primary) != DMIC_IPC4_TARGET_FW_GEN_MSG ||
        dmic_ipc4_get_type(hdr->primary) != (uint8_t)DMIC_IPC4_GLB_NOTIFICATION) {
        return DMIC_ERR_BAD_MAGIC;
    }
    low24 = dmic_ipc4_get_low24(hdr->primary);
    out->notif_data = (uint16_t)(low24 & 0xFFFFU);
    out->notif_type = (dmic_ipc4_notif_type_t)((low24 >> 16) & 0xFFU);
    out->extension = hdr->extension;
    return DMIC_OK;
}

dmic_status_t dmic_ipc4_decode_reply(const dmic_ipc4_hdr_t *hdr,
                                     dmic_ipc4_reply_t *out) {
    if (hdr == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dmic_ipc4_get_dir(hdr->primary) != DMIC_IPC4_DIR_REPLY) {
        return DMIC_ERR_BAD_MAGIC;
    }
    out->target = dmic_ipc4_get_target(hdr->primary);
    out->msg_type = dmic_ipc4_get_type(hdr->primary);
    out->status = (dmic_ipc4_fw_status_t)dmic_ipc4_get_low24(hdr->primary);
    out->extension = hdr->extension;
    return DMIC_OK;
}

const char *dmic_ipc4_pipe_state_str(dmic_ipc4_pipe_state_t st) {
    switch (st) {
        case DMIC_IPC4_PIPE_INVALID_STATE: return "INVALID_STATE";
        case DMIC_IPC4_PIPE_UNINITIALIZED: return "UNINITIALIZED";
        case DMIC_IPC4_PIPE_RESET:         return "RESET";
        case DMIC_IPC4_PIPE_PAUSED:        return "PAUSED";
        case DMIC_IPC4_PIPE_RUNNING:       return "RUNNING";
        case DMIC_IPC4_PIPE_EOS:           return "EOS";
        default:                           return "UNKNOWN";
    }
}

const char *dmic_ipc4_fw_status_str(dmic_ipc4_fw_status_t st) {
    switch (st) {
        case DMIC_IPC4_FW_SUCCESS:          return "SUCCESS";
        case DMIC_IPC4_FW_ERROR_INVALID:    return "ERROR_INVALID_PARAM";
        case DMIC_IPC4_FW_OUT_OF_MEMORY:    return "OUT_OF_MEMORY";
        case DMIC_IPC4_FW_BUSY:             return "BUSY";
        case DMIC_IPC4_FW_FAILURE:          return "FAILURE";
        case DMIC_IPC4_FW_OUT_OF_MIPS:      return "OUT_OF_MIPS";
        case DMIC_IPC4_FW_INVALID_RESOURCE: return "INVALID_RESOURCE";
        case DMIC_IPC4_FW_INVALID_REQUEST:  return "INVALID_REQUEST";
        case DMIC_IPC4_FW_MOD_NOT_LOADED:   return "MODULE_NOT_LOADED";
        case DMIC_IPC4_FW_UNKNOWN_MSG:      return "UNKNOWN_MSG";
        default:                            return "UNKNOWN_STATUS";
    }
}

const char *dmic_ipc4_notif_str(dmic_ipc4_notif_type_t t) {
    switch (t) {
        case DMIC_IPC4_NOTIFY_PHRASE_DETECTED:    return "PHRASE_DETECTED";
        case DMIC_IPC4_NOTIFY_RESOURCE_EVENT:     return "RESOURCE_EVENT";
        case DMIC_IPC4_NOTIFY_LOG_BUFFER_STATUS:  return "LOG_BUFFER_STATUS";
        case DMIC_IPC4_NOTIFY_TIMESTAMP_CAPTURED: return "TIMESTAMP_CAPTURED";
        case DMIC_IPC4_NOTIFY_FW_READY:           return "FW_READY";
        case DMIC_IPC4_NOTIFY_AUD_CLASS_RESULT:   return "AUD_CLASS_RESULT";
        case DMIC_IPC4_NOTIFY_EXCEPTION_CAUGHT:   return "EXCEPTION_CAUGHT";
        case DMIC_IPC4_NOTIFY_MODULE_EVENT:       return "MODULE_EVENT";
        default:                                  return "UNKNOWN_NOTIF";
    }
}
