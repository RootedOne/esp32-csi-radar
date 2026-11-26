/**
 * @file wifi_manager.h
 * @brief Wi-Fi Station Manager with Dynamic Gateway Resolution for ESP32-C6 CSI Radar.
 *
 * Conforms strictly to TASK-01.md and docs/WIRE_PROTOCOL.md.
 * Manages Wi-Fi STA connection, automatic DHCP default gateway detection,
 * power save disablement for high-cadence 100 Hz CSI stability, and seamless
 * reconnection with exponential backoff.
 */

#pragma once

#include <stdint.h>
#include <stdbool.h>
#include "esp_err.h"

#ifdef __cplusplus
extern "C" {
#endif

#ifndef CONFIG_CSI_WIFI_SSID
#define CONFIG_CSI_WIFI_SSID "iPhone-"
#endif

#ifndef CONFIG_CSI_WIFI_PASSWORD
#define CONFIG_CSI_WIFI_PASSWORD "12345678"
#endif

/**
 * @brief Initializes Wi-Fi in Station (STA) mode with WPA2/WPA3 support.
 *
 * Hooks into ESP_EVENT_ANY_BASE on the default system event loop, disables Wi-Fi
 * power save (esp_wifi_set_ps(WIFI_PS_NONE)) for 100 Hz stability, and initiates
 * connection to the configured Access Point (e.g. iPhone Personal Hotspot or router).
 *
 * @param ssid Null-terminated SSID string (max 32 characters).
 * @param password Null-terminated password string (max 64 characters), or NULL/empty for open AP.
 * @return ESP_OK on success, or an appropriate esp_err_t on failure.
 */
esp_err_t wifi_manager_init(const char *ssid, const char *password);

/**
 * @brief Returns the active default gateway IPv4 address dynamically resolved from DHCP.
 *
 * Thread-safe query returning ip_info.gw.addr in Little-Endian byte order.
 *
 * @return 32-bit IPv4 address (e.g. 172.20.10.1 as 0x010A14AC), or 0x00000000 if not connected.
 */
uint32_t wifi_manager_get_gateway_ip(void);

/**
 * @brief Checks whether the Wi-Fi station is associated and holds a valid DHCP lease.
 *
 * @return true if associated and holding a valid IPv4 address; false otherwise.
 */
bool wifi_manager_is_connected(void);

/**
 * @brief Retrieves the Received Signal Strength Indicator (RSSI) of the connected AP.
 *
 * @return RSSI in dBm (e.g. -55 dBm), or -127 dBm if disconnected or unavailable.
 */
int8_t wifi_manager_get_rssi(void);

/**
 * @brief Reconfigures Wi-Fi credentials dynamically, disconnects, and reconnects to new AP.
 *
 * @param ssid Null-terminated SSID string.
 * @param password Null-terminated password string.
 * @return ESP_OK on success, or an error code.
 */
esp_err_t wifi_manager_reconfigure(const char *ssid, const char *password);

#ifdef __cplusplus
}
#endif
