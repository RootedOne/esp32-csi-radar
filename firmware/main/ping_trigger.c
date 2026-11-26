/**
 * @file ping_trigger.c
 * @brief Active Ping CSI Trigger Engine for ESP32-C6.
 *
 * Conforms strictly to TASK-01.md and docs/WIRE_PROTOCOL.md.
 */

#include "ping_trigger.h"
#include "wifi_manager.h"

#include <string.h>
#include <stdatomic.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>

#include "lwip/prot/icmp.h"
#include "lwip/inet_chksum.h"

#include "esp_log.h"
#include "esp_timer.h"
#include "esp_netif.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

static const char *TAG = "ping_trigger";

#define PING_PROBE_PORT 9  /* RFC 863 Discard Protocol: router baseband ACKs, stack discards */

/* Thread-safe atomic state variables */
static atomic_uint_least16_t s_rate_hz          = ATOMIC_VAR_INIT(PING_TRIGGER_DEFAULT_RATE_HZ);
static atomic_uint_least8_t  s_target_mode      = ATOMIC_VAR_INIT(TARGET_MODE_AUTO_GATEWAY);
static atomic_uint_least32_t s_manual_target_ip = ATOMIC_VAR_INIT(0);
static atomic_bool           s_is_paused        = ATOMIC_VAR_INIT(true);

/* Task and timer synchronization handles */
static TaskHandle_t          s_ping_task_handle = NULL;
static esp_timer_handle_t    s_timer_handle     = NULL;
static int                   s_probe_sock       = -1;
static uint32_t              s_probe_seq        = 0;

/**
 * @brief High-resolution hardware timer callback.
 * Dispatches FreeRTOS direct-to-task notification with sub-microsecond precision.
 */
static void ping_timer_cb(void *arg)
{
    (void)arg;
    if (s_ping_task_handle != NULL) {
        xTaskNotifyGive(s_ping_task_handle);
    }
}

/**
 * @brief Transmits a minimal ICMP probe datagram to stimulate immediate ICMP Echo Reply from target.
 */
static void ping_trigger_send_probe(uint32_t target_ip)
{
    if (s_probe_sock < 0 || target_ip == 0) {
        return;
    }

    struct sockaddr_in dest_addr;
    memset(&dest_addr, 0, sizeof(dest_addr));
    dest_addr.sin_family = AF_INET;
    dest_addr.sin_addr.s_addr = target_ip;

    /* Lightweight ICMP Echo Request probe: forces router TCP/IP stack to reply with ICMP Echo Reply */
    struct icmp_echo_hdr echo_req;
    memset(&echo_req, 0, sizeof(echo_req));
    echo_req.type = ICMP_ECHO;
    echo_req.code = 0;
    echo_req.id = htons(0xC510);
    echo_req.seqno = htons((uint16_t)(s_probe_seq++ & 0xFFFF));
    echo_req.chksum = inet_chksum(&echo_req, sizeof(echo_req));

    sendto(s_probe_sock, &echo_req, sizeof(echo_req), 0,
           (struct sockaddr *)&dest_addr, sizeof(dest_addr));

    /* Drain socket buffer to ensure raw ICMP replies don't consume socket buffer memory */
    char drain[64];
    while (recv(s_probe_sock, drain, sizeof(drain), 0) > 0) {}
}

/**
 * @brief Dedicated high-priority FreeRTOS worker task for active CSI probing.
 */
static void ping_trigger_task(void *pvParameters)
{
    (void)pvParameters;
    ESP_LOGI(TAG, "Ping trigger worker task started (pacing: %u Hz)",
             (unsigned int)atomic_load(&s_rate_hz));

    while (1) {
        /* Wait for periodic notification from esp_timer */
        ulTaskNotifyTake(pdTRUE, portMAX_DELAY);

        if (atomic_load(&s_is_paused)) {
            continue;
        }

        if (!wifi_manager_is_connected()) {
            continue;
        }

        uint32_t target_ip = ping_trigger_get_target();
        if (target_ip == 0) {
            continue;
        }

        ping_trigger_send_probe(target_ip);
    }
}

esp_err_t ping_trigger_init(void)
{
    /* Create non-blocking ICMP raw probe socket */
    if (s_probe_sock < 0) {
        s_probe_sock = socket(AF_INET, SOCK_RAW, IPPROTO_ICMP);
        if (s_probe_sock < 0) {
            ESP_LOGE(TAG, "Failed to create ICMP raw probe socket: errno %d", errno);
            return ESP_FAIL;
        }

        int flags = fcntl(s_probe_sock, F_GETFL, 0);
        if (flags >= 0) {
            fcntl(s_probe_sock, F_SETFL, flags | O_NONBLOCK);
        }
    }

    /* Create high-priority worker task pinned to Core 0 */
    if (s_ping_task_handle == NULL) {
        BaseType_t ret = xTaskCreatePinnedToCore(
            ping_trigger_task,
            "ping_trigger",
            4096,
            NULL,
            configMAX_PRIORITIES - 2,
            &s_ping_task_handle,
            0
        );
        if (ret != pdPASS || s_ping_task_handle == NULL) {
            ESP_LOGE(TAG, "Failed to create ping_trigger task");
            return ESP_ERR_NO_MEM;
        }
    }

    /* Create esp_timer for microsecond-precise cadence */
    if (s_timer_handle == NULL) {
        const esp_timer_create_args_t timer_args = {
            .callback = &ping_timer_cb,
            .arg = NULL,
            .dispatch_method = ESP_TIMER_TASK,
            .name = "ping_trigger_tmr",
            .skip_unhandled_events = true,
        };

        esp_err_t err = esp_timer_create(&timer_args, &s_timer_handle);
        if (err != ESP_OK) {
            ESP_LOGE(TAG, "Failed to create esp_timer: %s", esp_err_to_name(err));
            return err;
        }

        uint64_t period_us = 1000000ULL / atomic_load(&s_rate_hz);
        err = esp_timer_start_periodic(s_timer_handle, period_us);
        if (err != ESP_OK) {
            ESP_LOGE(TAG, "Failed to start esp_timer: %s", esp_err_to_name(err));
            return err;
        }
    }

    ESP_LOGI(TAG, "Ping trigger initialized at %u Hz (auto-gateway mode)",
             (unsigned int)atomic_load(&s_rate_hz));
    return ESP_OK;
}

esp_err_t ping_trigger_set_rate(uint16_t rate_hz)
{
    if (rate_hz < PING_TRIGGER_MIN_RATE_HZ || rate_hz > PING_TRIGGER_MAX_RATE_HZ) {
        ESP_LOGE(TAG, "Invalid rate %u Hz (allowed: %d to %d Hz)",
                 rate_hz, PING_TRIGGER_MIN_RATE_HZ, PING_TRIGGER_MAX_RATE_HZ);
        return ESP_ERR_INVALID_ARG;
    }

    atomic_store(&s_rate_hz, rate_hz);
    uint64_t period_us = 1000000ULL / rate_hz;

    if (s_timer_handle != NULL) {
        esp_timer_stop(s_timer_handle);
        esp_err_t ret = esp_timer_start_periodic(s_timer_handle, period_us);
        if (ret != ESP_OK) {
            ESP_LOGE(TAG, "Failed to re-arm esp_timer at %u Hz: %s", rate_hz, esp_err_to_name(ret));
            return ret;
        }
    }

    ESP_LOGI(TAG, "Ping trigger rate updated to %u Hz (%llu us period)",
             rate_hz, (unsigned long long)period_us);
    return ESP_OK;
}

uint16_t ping_trigger_get_rate(void)
{
    return atomic_load(&s_rate_hz);
}

esp_err_t ping_trigger_set_target(uint32_t target_ip)
{
    if (target_ip == 0) {
        /* Revert to automatic gateway tracking */
        atomic_store(&s_target_mode, TARGET_MODE_AUTO_GATEWAY);
        atomic_store(&s_manual_target_ip, 0);

        uint32_t gw = wifi_manager_get_gateway_ip();
        char gw_str[16] = {0};
        esp_ip4_addr_t addr;
        addr.addr = gw;
        esp_ip4addr_ntoa(&addr, gw_str, sizeof(gw_str));
        ESP_LOGI(TAG, "Active target set to Auto-Gateway: %s (target_mode=0)", gw_str);
    } else {
        /* Manual target override */
        atomic_store(&s_target_mode, TARGET_MODE_MANUAL);
        atomic_store(&s_manual_target_ip, target_ip);

        char ip_str[16] = {0};
        esp_ip4_addr_t addr;
        addr.addr = target_ip;
        esp_ip4addr_ntoa(&addr, ip_str, sizeof(ip_str));
        ESP_LOGI(TAG, "Active target set to Manual: %s (target_mode=1)", ip_str);
    }

    return ESP_OK;
}

uint32_t ping_trigger_get_target(void)
{
    if (atomic_load(&s_target_mode) == TARGET_MODE_MANUAL) {
        return atomic_load(&s_manual_target_ip);
    }
    return wifi_manager_get_gateway_ip();
}

uint8_t ping_trigger_get_target_mode(void)
{
    return atomic_load(&s_target_mode);
}

void ping_trigger_pause(void)
{
    atomic_store(&s_is_paused, true);
    ESP_LOGD(TAG, "Ping trigger paused");
}

void ping_trigger_resume(void)
{
    atomic_store(&s_is_paused, false);
    ESP_LOGD(TAG, "Ping trigger resumed");
}
