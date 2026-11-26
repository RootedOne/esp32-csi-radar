/**
 * @file nvs_config.h
 * @brief Persistent Runtime Configuration Store in NVS for ESP32-C6 CSI Radar.
 *
 * Conforms to WIRE_PROTOCOL.md and NVS configuration requirements.
 * Stores and loads runtime settings in NVS namespace "csi_cfg" with fallback
 * to compile-time defaults.
 */

#pragma once

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include "esp_err.h"
#include "wire_protocol.h"

#ifdef __cplusplus
extern "C" {
#endif

#define NVS_CONFIG_NAMESPACE        "csi_cfg"
#define NVS_KEY_WIFI_SSID          "wifi_ssid"
#define NVS_KEY_WIFI_PASS          "wifi_pass"
#define NVS_KEY_SAMPLE_RATE        "sample_rate"
#define NVS_KEY_PROBE_IP           "probe_ip"
#define NVS_KEY_TRANSPORT_MODE     "transport_mode"
#define NVS_KEY_UDP_PORT           "udp_port"
#define NVS_KEY_CSI_FILTERS        "csi_filters"

#define DEFAULT_WIFI_SSID          "iPhone-"
#define DEFAULT_WIFI_PASS          "12345678"
#define DEFAULT_SAMPLE_RATE_HZ     20
#define DEFAULT_PROBE_IP           0x00000000 /* 0.0.0.0 = Auto DHCP Gateway */
#define DEFAULT_TRANSPORT_MODE     1          /* 1=USB */
#define DEFAULT_UDP_PORT           5555
#define DEFAULT_CSI_FILTERS        0x0F       /* bit0=lltf, bit1=htltf, bit2=stbc, bit3=ltf_merge */

#pragma pack(push, 1)
/**
 * @brief Canonical NVS configuration record (111 bytes fixed).
 * Transmitted verbatim in CMD_GET_CONFIG ACK payload.
 */
typedef struct {
    char     wifi_ssid[33];         /* Max 32 chars + null */
    char     wifi_pass[65];         /* Max 64 chars + null */
    uint16_t sample_rate_hz;        /* 1 to 100 Hz */
    uint32_t probe_ip;              /* Little-endian IPv4 */
    uint8_t  transport_mode;        /* 1=USB, 2=UDP, 3=BOTH */
    uint16_t udp_port;              /* Default 5555 */
    uint8_t  csi_lltf_en;           /* 1=enabled, 0=disabled */
    uint8_t  csi_htltf_en;          /* 1=enabled, 0=disabled */
    uint8_t  csi_stbc_htltf2_en;     /* 1=enabled, 0=disabled */
    uint8_t  csi_ltf_merge_en;      /* 1=enabled, 0=disabled */
} csi_nvs_config_t;
#pragma pack(pop)

_Static_assert(sizeof(csi_nvs_config_t) == 111, "csi_nvs_config_t must be exactly 111 bytes");

/**
 * @brief Initializes NVS storage and loads active configuration into cache.
 * If keys are missing, initializes them with compile-time defaults.
 */
esp_err_t nvs_config_init(void);

/**
 * @brief Returns a read-only pointer to the active in-memory configuration cache.
 */
const csi_nvs_config_t *nvs_config_get(void);

/**
 * @brief Updates Wi-Fi credentials in NVS and active cache.
 */
esp_err_t nvs_config_set_wifi(const char *ssid, const char *pass);

/**
 * @brief Updates CSI sampling rate in NVS and active cache.
 */
esp_err_t nvs_config_set_rate(uint16_t hz);

/**
 * @brief Updates transport mode in NVS and active cache.
 */
esp_err_t nvs_config_set_transport(uint8_t mode);

/**
 * @brief Updates probe destination IP address in NVS and active cache.
 */
esp_err_t nvs_config_set_probe_ip(uint32_t ip);

/**
 * @brief Updates UDP target port in NVS and active cache.
 */
esp_err_t nvs_config_set_udp_port(uint16_t port);

/**
 * @brief Updates CSI filter bitmask in NVS and active cache.
 * bit0: lltf, bit1: htltf, bit2: stbc, bit3: ltf_merge.
 */
esp_err_t nvs_config_set_csi_filters(uint8_t bitmask);

/**
 * @brief Erases the "csi_cfg" NVS namespace and restores default configuration.
 */
esp_err_t nvs_config_factory_reset(void);

#ifdef __cplusplus
}
#endif
