/**
 * @file ping_trigger.h
 * @brief Active Ping CSI Trigger Engine for ESP32-C6.
 *
 * Conforms strictly to TASK-01.md and docs/WIRE_PROTOCOL.md.
 * Generates active probe traffic (1 Hz to 100 Hz, default 20 Hz, jitter < 500 us)
 * directed to the default gateway or manual target IP to stimulate physical 802.11
 * Layer-2 ACKs from which CSI is extracted.
 */

#pragma once

#include <stdint.h>
#include <stdbool.h>
#include "esp_err.h"

#ifdef __cplusplus
extern "C" {
#endif

#define PING_TRIGGER_DEFAULT_RATE_HZ   20
#define PING_TRIGGER_MIN_RATE_HZ       1
#define PING_TRIGGER_MAX_RATE_HZ       100

/** Target resolution modes conforming to WIRE_PROTOCOL.md Section 8.1 */
#define TARGET_MODE_AUTO_GATEWAY       0
#define TARGET_MODE_MANUAL             1

/**
 * @brief Initializes the active ping trigger engine.
 *
 * Sets up the probe socket, FreeRTOS worker task pinned to core, and high-precision esp_timer.
 * Defaults to 20 Hz cadence and auto-gateway target tracking (target_mode = 0).
 *
 * @return ESP_OK on success, or an error code on failure.
 */
esp_err_t ping_trigger_init(void);

/**
 * @brief Sets the CSI active trigger rate between 1 Hz and 100 Hz.
 *
 * Paced by esp_timer with < 500 us jitter.
 *
 * @param rate_hz Desired frequency in Hz (1 to 100).
 * @return ESP_OK on success, or ESP_ERR_INVALID_ARG if rate is outside [1, 100].
 */
esp_err_t ping_trigger_set_rate(uint16_t rate_hz);

/**
 * @brief Returns the currently configured trigger rate in Hz.
 *
 * @return Active frequency in Hz.
 */
uint16_t ping_trigger_get_rate(void);

/**
 * @brief Sets the target IPv4 address for active CSI probing.
 *
 * If target_ip != 0x00000000, enters manual mode (target_mode = 1) and directs probes to target_ip.
 * If target_ip == 0x00000000 (0.0.0.0), clears manual mode (target_mode = 0) and reverts
 * probe target to dynamic gateway IP (ip_info.gw).
 *
 * @param target_ip IPv4 address in Little-Endian byte order.
 * @return ESP_OK on success.
 */
esp_err_t ping_trigger_set_target(uint32_t target_ip);

/**
 * @brief Returns the active target IPv4 address currently being probed.
 *
 * In auto mode (0), returns wifi_manager_get_gateway_ip().
 * In manual mode (1), returns the configured static target IP.
 *
 * @return Active target IPv4 address in Little-Endian byte order.
 */
uint32_t ping_trigger_get_target(void);

/**
 * @brief Returns the active target selection mode.
 *
 * @return 0 for Auto-Gateway (TARGET_MODE_AUTO_GATEWAY), 1 for Manual (TARGET_MODE_MANUAL).
 */
uint8_t ping_trigger_get_target_mode(void);

/**
 * @brief Pauses probe transmissions (e.g. on Wi-Fi disconnection).
 */
void ping_trigger_pause(void);

/**
 * @brief Resumes probe transmissions.
 */
void ping_trigger_resume(void);

#ifdef __cplusplus
}
#endif
