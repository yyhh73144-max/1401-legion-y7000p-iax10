#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

/* 与 VoodooI2CHID / YogaSMC message.h 保持一致的供应商消息常量 */
#define MSG_SET_TOUCHPAD    0xe3ff8064u /* kSMC_setDisableTouchpad / kKeyboardSetTouchStatus: 1=启用, 0=禁用 */
#define MSG_GET_TOUCHPAD    0xe3ff8065u /* kSMC_getDisableTouchpad / kKeyboardGetTouchStatus: 1=启用, 0=禁用 */
#define MSG_NOTIFY_KEY_TIME 0xe3ff806eu /* kPS2M_notifyKeyTime / kKeyboardKeyPressTime */

#define VPCCMD_R_BL_POWER   0x18u
#define VPCCMD_R_TOUCHPAD   0x1bu

#define VPC_BIT_BL_POWER    (1u << 2)
#define VPC_BIT_TOUCHPAD    (1u << 5)

#define QUIET_TIME_NS       100000000ULL /* Info.plist 中 QuietTimeAfterTyping=100ms */

typedef struct {
    bool ignore_all;          /* 偏移 0x148: 0=启用, 1=忽略所有输入 */
    bool ignore_mouse;        /* 偏移 0x149 */
    uint64_t max_after_typing;/* 偏移 0x150 */
    uint64_t key_time;        /* 偏移 0x158 */
    uint32_t msg_set_count;
    uint32_t msg_key_time_count;
} VoodooTrackpad;

typedef struct {
    bool ok;
    uint32_t value;
} EcReply;

typedef struct {
    bool touchpad_enabled_hw; /* IdeaVPC::TouchPadEnabledHW (0x15d) */
    bool touchpad_enabled;    /* YogaBaseService::TouchPadenabled (0xc9) */
    uint32_t last_notify_bit;
    uint32_t last_notify_data;
    uint32_t notify_count;
    uint32_t error_log_count;
    uint64_t now_ns;
    EcReply bl_power_reply;
    EcReply touchpad_reply;
    VoodooTrackpad tp;
} Sim;

static void voodoo_init(VoodooTrackpad *tp) {
    memset(tp, 0, sizeof(*tp));
    tp->ignore_all = false;
    tp->max_after_typing = QUIET_TIME_NS;
}

/* 建模 VoodooI2CMultitouchHIDEventDriver::message (0x561a..0x5663) */
static int voodoo_message(VoodooTrackpad *tp, uint32_t type, void *arg) {
    switch (type) {
        case MSG_GET_TOUCHPAD:
            *(bool *)arg = !tp->ignore_all;
            break;
        case MSG_SET_TOUCHPAD: {
            bool enable = *(const bool *)arg;
            tp->msg_set_count++;
            if (enable == tp->ignore_all) {
                tp->ignore_all = !enable;
            }
            break;
        }
        case MSG_NOTIFY_KEY_TIME:
            tp->msg_key_time_count++;
            tp->key_time = *(const uint64_t *)arg;
            break;
        default:
            break;
    }
    return 0;
}

/* 建模 VoodooI2CMultitouchHIDEventDriver::handleInterruptReport (0x3308..) */
static bool voodoo_accepts_report(const VoodooTrackpad *tp, uint64_t now_ns) {
    if (tp->ignore_all) {
        return false;
    }
    if (tp->key_time != 0 && now_ns >= tp->key_time &&
        (now_ns - tp->key_time) < tp->max_after_typing) {
        return false;
    }
    return true;
}

static bool sim_read_ec(const Sim *s, uint32_t cmd, uint32_t *out) {
    EcReply r = (cmd == VPCCMD_R_BL_POWER) ? s->bl_power_reply : s->touchpad_reply;
    if (!r.ok) {
        return false;
    }
    *out = r.value;
    return true;
}

static void sim_init(Sim *s) {
    memset(s, 0, sizeof(*s));
    s->touchpad_enabled_hw = true;
    s->touchpad_enabled = true;
    s->now_ns = 1000000000ULL; /* 1s */
    s->bl_power_reply.ok = true;
    s->bl_power_reply.value = 1;
    s->touchpad_reply.ok = true;
    s->touchpad_reply.value = 1;
    voodoo_init(&s->tp);
}

/* 建模未修补的 YogaSMC 1.5.3 IdeaVPC::updateVPC (0x46ce..0x4b9b) */
static void update_vpc_buggy_153(Sim *s, uint32_t vpc_mask) {
    uint32_t result = 0; /* 对应 -0x30(%rbp) 在循环外清零 */
    uint64_t time = 0;   /* 对应 -0x38(%rbp) */

    for (uint32_t bit = 0; bit < 16; bit++) {
        if ((vpc_mask & (1u << bit)) == 0) {
            continue;
        }
        uint32_t data = 0;
        switch (bit) {
            case 2:
                if (!sim_read_ec(s, VPCCMD_R_BL_POWER, &result)) {
                    s->error_log_count++;
                }
                data = result;
                break;
            case 5:
                if (!sim_read_ec(s, VPCCMD_R_TOUCHPAD, &result)) {
                    s->error_log_count++;
                }
                /* 1.5.3 漏洞: EC 失败后仍穿透到状态比较与覆写 */
                if (s->touchpad_enabled_hw == (result != 0)) {
                    continue;
                }
                s->touchpad_enabled_hw = (result != 0);
                data = result;
                time = 1;
                break;
            default:
                continue;
        }
        s->notify_count++;
        s->last_notify_bit = bit;
        s->last_notify_data = data;
    }

    if (time != 0) {
        time = s->now_ns;
        /* 1.5.3 漏洞: 仅发送 0xe3ff806e 按键时间戳，从未发送 0xe3ff8064 */
        voodoo_message(&s->tp, MSG_NOTIFY_KEY_TIME, &time);
    }
}

/* 建模修复后的 IdeaVPC::updateVPC (与 ideavpc-fnf10.patch 一致) */
static void update_vpc_fixed(Sim *s, uint32_t vpc_mask) {
    uint32_t result = 0;
    uint64_t time = 0;

    for (uint32_t bit = 0; bit < 16; bit++) {
        if ((vpc_mask & (1u << bit)) == 0) {
            continue;
        }
        uint32_t data = 0;
        switch (bit) {
            case 2:
                if (!sim_read_ec(s, VPCCMD_R_BL_POWER, &result)) {
                    s->error_log_count++;
                }
                data = result;
                break;
            case 5: {
                uint32_t tp_state = 0;
                if (!sim_read_ec(s, VPCCMD_R_TOUCHPAD, &tp_state)) {
                    s->error_log_count++;
                    continue;
                }
                bool enabled = (tp_state != 0);
                if (s->touchpad_enabled_hw == enabled) {
                    continue;
                }
                s->touchpad_enabled_hw = enabled;
                s->touchpad_enabled = enabled;
                voodoo_message(&s->tp, MSG_SET_TOUCHPAD, &s->touchpad_enabled_hw);
                data = tp_state;
                break;
            }
            default:
                continue;
        }
        s->notify_count++;
        s->last_notify_bit = bit;
        s->last_notify_data = data;
    }

    if (time != 0) {
        time = s->now_ns;
        voodoo_message(&s->tp, MSG_NOTIFY_KEY_TIME, &time);
    }
}

/* 建模 YogaBaseService::toggleTouchpad (0xe4cc..0xe520) */
static void yoga_toggle_touchpad(Sim *s) {
    voodoo_message(&s->tp, MSG_GET_TOUCHPAD, &s->touchpad_enabled);
    s->touchpad_enabled = !s->touchpad_enabled;
    voodoo_message(&s->tp, MSG_SET_TOUCHPAD, &s->touchpad_enabled);
}

static void test_initial_enabled(void) {
    Sim s;
    bool enabled = false;
    sim_init(&s);
    assert(s.touchpad_enabled_hw == true);
    assert(s.tp.ignore_all == false);
    voodoo_message(&s.tp, MSG_GET_TOUCHPAD, &enabled);
    assert(enabled == true);
    assert(voodoo_accepts_report(&s.tp, s.now_ns) == true);
}

static void test_buggy_153_reproduction(void) {
    Sim s;
    sim_init(&s);

    /* 1.5.3 Bug 2: Fn+F10 关闭只更新 0x15d 和 key_time，ignore_all 仍为 0 */
    s.touchpad_reply = (EcReply){ .ok = true, .value = 0 };
    update_vpc_buggy_153(&s, VPC_BIT_TOUCHPAD);
    assert(s.touchpad_enabled_hw == false);
    assert(s.tp.ignore_all == false);
    assert(s.tp.msg_set_count == 0);
    assert(s.tp.msg_key_time_count == 1);
    assert(voodoo_accepts_report(&s.tp, s.now_ns + QUIET_TIME_NS) == true);

    /* 1.5.3 Bug 1: EC 0x1b 读取失败穿透，将 0x15d 从 true 误覆写为 false */
    sim_init(&s);
    s.touchpad_reply = (EcReply){ .ok = false, .value = 0xdeadbeefu };
    update_vpc_buggy_153(&s, VPC_BIT_TOUCHPAD);
    assert(s.error_log_count == 1);
    assert(s.touchpad_enabled_hw == false);

    /* 1.5.3 Bug 1 变体: 前序 bit 2 写入 result=1，随后 bit 5 失败时误用陈旧值 1 */
    sim_init(&s);
    s.touchpad_enabled_hw = false;
    s.bl_power_reply = (EcReply){ .ok = true, .value = 1 };
    s.touchpad_reply = (EcReply){ .ok = false, .value = 0 };
    update_vpc_buggy_153(&s, VPC_BIT_BL_POWER | VPC_BIT_TOUCHPAD);
    assert(s.error_log_count == 1);
    assert(s.touchpad_enabled_hw == true);
}

static void test_fixed_toggle_off_on_and_idempotent(void) {
    Sim s;
    bool queried = false;
    sim_init(&s);

    /* (b) Fn+F10 off -> ignore_all=1 */
    s.touchpad_reply = (EcReply){ .ok = true, .value = 0 };
    update_vpc_fixed(&s, VPC_BIT_TOUCHPAD);
    assert(s.touchpad_enabled_hw == false);
    assert(s.touchpad_enabled == false);
    assert(s.tp.ignore_all == true);
    assert(s.tp.msg_set_count == 1);
    assert(s.tp.msg_key_time_count == 0);
    assert(s.notify_count == 1 && s.last_notify_bit == 5 && s.last_notify_data == 0);
    assert(voodoo_accepts_report(&s.tp, s.now_ns) == false);
    assert(voodoo_accepts_report(&s.tp, s.now_ns + QUIET_TIME_NS * 10) == false);

    /* (d) 重复 off 不翻转、不重复派发 */
    update_vpc_fixed(&s, VPC_BIT_TOUCHPAD);
    assert(s.tp.ignore_all == true);
    assert(s.tp.msg_set_count == 1);
    assert(s.notify_count == 1);

    /* (c) Fn+F10 on -> ignore_all=0 且无 QuietTimeAfterTyping 延迟 */
    s.touchpad_reply = (EcReply){ .ok = true, .value = 1 };
    update_vpc_fixed(&s, VPC_BIT_TOUCHPAD);
    assert(s.touchpad_enabled_hw == true);
    assert(s.touchpad_enabled == true);
    assert(s.tp.ignore_all == false);
    assert(s.tp.msg_set_count == 2);
    assert(s.tp.msg_key_time_count == 0);
    assert(s.notify_count == 2 && s.last_notify_bit == 5 && s.last_notify_data == 1);
    assert(voodoo_accepts_report(&s.tp, s.now_ns) == true);

    /* (d) 重复 on 保持启用 */
    update_vpc_fixed(&s, VPC_BIT_TOUCHPAD);
    assert(s.tp.ignore_all == false);
    assert(s.tp.msg_set_count == 2);

    /* 直接验证 VoodooI2CHID 0xe3ff8064 幂等性与无反转 */
    bool off = false, on = true;
    voodoo_message(&s.tp, MSG_SET_TOUCHPAD, &off);
    assert(s.tp.ignore_all == true);
    voodoo_message(&s.tp, MSG_SET_TOUCHPAD, &off);
    assert(s.tp.ignore_all == true);
    voodoo_message(&s.tp, MSG_SET_TOUCHPAD, &on);
    assert(s.tp.ignore_all == false);
    voodoo_message(&s.tp, MSG_SET_TOUCHPAD, &on);
    assert(s.tp.ignore_all == false);
    voodoo_message(&s.tp, MSG_GET_TOUCHPAD, &queried);
    assert(queried == true);
}

static void test_fixed_ec_failure_keeps_state(void) {
    Sim s;
    sim_init(&s);

    /* (e1) 启用态读取 0x1b 失败 -> 保持启用 */
    s.touchpad_reply = (EcReply){ .ok = false, .value = 0 };
    update_vpc_fixed(&s, VPC_BIT_TOUCHPAD);
    assert(s.error_log_count == 1);
    assert(s.touchpad_enabled_hw == true);
    assert(s.touchpad_enabled == true);
    assert(s.tp.ignore_all == false);
    assert(s.tp.msg_set_count == 0);
    assert(s.notify_count == 0);

    /* (e2) 禁用态读取 0x1b 失败且前序 bit 2 留有 result=1 -> 仍保持禁用 */
    s.touchpad_reply = (EcReply){ .ok = true, .value = 0 };
    update_vpc_fixed(&s, VPC_BIT_TOUCHPAD);
    assert(s.tp.ignore_all == true);
    s.bl_power_reply = (EcReply){ .ok = true, .value = 1 };
    s.touchpad_reply = (EcReply){ .ok = false, .value = 1 };
    update_vpc_fixed(&s, VPC_BIT_BL_POWER | VPC_BIT_TOUCHPAD);
    assert(s.error_log_count == 2);
    assert(s.touchpad_enabled_hw == false);
    assert(s.touchpad_enabled == false);
    assert(s.tp.ignore_all == true);
    assert(s.tp.msg_set_count == 1);
    assert(s.last_notify_bit == 2); /* 未向 userclient 误报 bit 5 */
}

static void test_key_time_never_toggles_ignore_all(void) {
    Sim s;
    uint64_t ts = 2000000000ULL;
    sim_init(&s);

    /* (f) 启用态下发 0xe3ff806e 仅抑制 QuietTimeAfterTyping 窗口，不改 ignore_all */
    voodoo_message(&s.tp, MSG_NOTIFY_KEY_TIME, &ts);
    assert(s.tp.ignore_all == false);
    assert(s.tp.key_time == ts);
    assert(voodoo_accepts_report(&s.tp, ts + QUIET_TIME_NS - 1) == false);
    assert(voodoo_accepts_report(&s.tp, ts + QUIET_TIME_NS) == true);

    /* 禁用态下发 0xe3ff806e 同样不改 ignore_all，窗口过后仍被禁用 */
    bool off = false;
    voodoo_message(&s.tp, MSG_SET_TOUCHPAD, &off);
    assert(s.tp.ignore_all == true);
    ts += 500000000ULL;
    voodoo_message(&s.tp, MSG_NOTIFY_KEY_TIME, &ts);
    assert(s.tp.ignore_all == true);
    assert(voodoo_accepts_report(&s.tp, ts + QUIET_TIME_NS * 10) == false);
}

static void test_toggle_touchpad_interop(void) {
    Sim s;
    sim_init(&s);

    /* Fn+F10 禁用后，再调用 YogaBaseService::toggleTouchpad 应恢复启用 */
    s.touchpad_reply = (EcReply){ .ok = true, .value = 0 };
    update_vpc_fixed(&s, VPC_BIT_TOUCHPAD);
    assert(s.tp.ignore_all == true);

    yoga_toggle_touchpad(&s);
    assert(s.touchpad_enabled == true);
    assert(s.tp.ignore_all == false);

    yoga_toggle_touchpad(&s);
    assert(s.touchpad_enabled == false);
    assert(s.tp.ignore_all == true);
}

int main(void) {
    test_initial_enabled();
    test_buggy_153_reproduction();
    test_fixed_toggle_off_on_and_idempotent();
    test_fixed_ec_failure_keeps_state();
    test_key_time_never_toggles_ignore_all();
    test_toggle_touchpad_interop();
    puts("PASS: all 6 IdeaVPC/VoodooI2CHID Fn+F10 state machine tests passed");
    return 0;
}
