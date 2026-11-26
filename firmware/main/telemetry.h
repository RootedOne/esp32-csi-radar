/**
 * @file telemetry.h
 * @brief Node Status Telemetry Engine for ESP32-C6 CSI Radar.
 *
 * Conforms strictly to TASK-02.md and docs/WIRE_PROTOCOL.md.
 * Emits fixed 43-byte NODE_STATUS (Type 0x03) frame at 1.0 Hz cadence and on-demand.
 */

#pragma once

#include <stdint.h>
#include <stdbool.h>
#include "esp_err.h"
#include "wire_protocol.h"

#ifdef __cplusplus
extern "C" {
#endif

#define TELEMETRY_PACKET_LEN sizeof(node_status_packet_t)

/**
 * @brief Initializes the telemetry engine and launches the 1.0 Hz background heartbeat task.
 *
 * @return ESP_OK on success, or an error code on failure.
 */
esp_err_t telemetry_init(void);

/**
 * @brief Immediately builds and emits a 43-byte NODE_STATUS telemetry packet across active transports.
 *
 * Thread-safe. Solicits on-demand status reporting (e.g. on CMD_PING_STATUS).
 *
 * @return ESP_OK on success, or an error code on failure.
 */
esp_err_t telemetry_emit_now(void);

#ifdef __cplusplus
}
#endif
