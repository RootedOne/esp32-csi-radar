/**
 * @file csi_engine.h
 * @brief Wi-Fi CSI Capture Engine for ESP32-C6.
 *
 * Conforms strictly to TASK-02.md and docs/WIRE_PROTOCOL.md.
 * Captures 802.11 Channel State Information via esp_wifi_set_csi_rx_cb,
 * packages 152-byte CSI frames (Type 0x01, N=64 subcarriers), and dispatches
 * them via transport_dispatch().
 */

#pragma once

#include <stdint.h>
#include <stdbool.h>
#include "esp_err.h"
#include "wire_protocol.h"

#ifdef __cplusplus
extern "C" {
#endif

#define CSI_NUM_SUBCARRIERS 64
#define CSI_FRAME_LEN       (sizeof(csi_packet_header_t) + (CSI_NUM_SUBCARRIERS * 2) + sizeof(uint16_t))

/**
 * @brief Initializes the CSI capture engine, configures hardware filters,
 *        pre-allocates queue, and starts the dedicated CSI TX task.
 *
 * @return ESP_OK on success, or an error code on failure.
 */
esp_err_t csi_engine_init(void);

/**
 * @brief Returns the cumulative count of dropped CSI frames due to queue congestion.
 *
 * @return Number of dropped frames.
 */
uint32_t csi_engine_get_dropped_frames(void);

/**
 * @brief Returns the measured CSI packet rate in Hz over a rolling 1-second window.
 *
 * @return Measured rate in Hz.
 */
uint16_t csi_engine_get_measured_rate(void);

/**
 * @brief Reconfigures CSI hardware filters dynamically.
 *
 * @param bitmask bit0: lltf, bit1: htltf, bit2: stbc, bit3: ltf_merge.
 * @return ESP_OK on success, or an error code.
 */
esp_err_t csi_engine_reconfigure_filters(uint8_t bitmask);

#ifdef __cplusplus
}
#endif
