/**
 * @file nvs_config.c
 * @brief Persistent Runtime Configuration Store in NVS for ESP32-C6 CSI Radar.
 */

#include "nvs_config.h"
#include <string.h>
#include "esp_log.h"
#include "nvs.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"

static const char *TAG = "nvs_config";

static csi_nvs_config_t s_active_config;
static SemaphoreHandle_t s_config_mutex = NULL;
static bool s_initialized = false;

static void set_defaults(csi_nvs_config_t *cfg)
{
    memset(cfg, 0, sizeof(csi_nvs_config_t));
    strncpy(cfg->wifi_ssid, DEFAULT_WIFI_SSID, sizeof(cfg->wifi_ssid) - 1);
    strncpy(cfg->wifi_pass, DEFAULT_WIFI_PASS, sizeof(cfg->wifi_pass) - 1);
    cfg->sample_rate_hz   = DEFAULT_SAMPLE_RATE_HZ;
    cfg->probe_ip         = DEFAULT_PROBE_IP;
    cfg->transport_mode   = DEFAULT_TRANSPORT_MODE;
    cfg->udp_port         = DEFAULT_UDP_PORT;
    cfg->csi_lltf_en      = (DEFAULT_CSI_FILTERS & (1 << 0)) ? 1 : 0;
    cfg->csi_htltf_en     = (DEFAULT_CSI_FILTERS & (1 << 1)) ? 1 : 0;
    cfg->csi_stbc_htltf2_en = (DEFAULT_CSI_FILTERS & (1 << 2)) ? 1 : 0;
    cfg->csi_ltf_merge_en = (DEFAULT_CSI_FILTERS & (1 << 3)) ? 1 : 0;
}

esp_err_t nvs_config_init(void)
{
    if (s_config_mutex == NULL) {
        s_config_mutex = xSemaphoreCreateMutex();
        if (s_config_mutex == NULL) {
            ESP_LOGE(TAG, "Failed to create config mutex");
            return ESP_ERR_NO_MEM;
        }
    }

    xSemaphoreTake(s_config_mutex, portMAX_DELAY);

    set_defaults(&s_active_config);

    nvs_handle_t handle;
    esp_err_t err = nvs_open(NVS_CONFIG_NAMESPACE, NVS_READWRITE, &handle);
    if (err != ESP_OK) {
        ESP_LOGW(TAG, "nvs_open failed (%s), using defaults", esp_err_to_name(err));
        xSemaphoreGive(s_config_mutex);
        s_initialized = true;
        return err;
    }

    size_t ssid_len = sizeof(s_active_config.wifi_ssid);
    if (nvs_get_str(handle, NVS_KEY_WIFI_SSID, s_active_config.wifi_ssid, &ssid_len) != ESP_OK) {
        nvs_set_str(handle, NVS_KEY_WIFI_SSID, s_active_config.wifi_ssid);
    }

    size_t pass_len = sizeof(s_active_config.wifi_pass);
    if (nvs_get_str(handle, NVS_KEY_WIFI_PASS, s_active_config.wifi_pass, &pass_len) != ESP_OK) {
        nvs_set_str(handle, NVS_KEY_WIFI_PASS, s_active_config.wifi_pass);
    }

    uint16_t rate = 0;
    if (nvs_get_u16(handle, NVS_KEY_SAMPLE_RATE, &rate) == ESP_OK && rate >= 1 && rate <= 100) {
        s_active_config.sample_rate_hz = rate;
    } else {
        nvs_set_u16(handle, NVS_KEY_SAMPLE_RATE, s_active_config.sample_rate_hz);
    }

    uint32_t ip = 0;
    if (nvs_get_u32(handle, NVS_KEY_PROBE_IP, &ip) == ESP_OK) {
        s_active_config.probe_ip = ip;
    } else {
        nvs_set_u32(handle, NVS_KEY_PROBE_IP, s_active_config.probe_ip);
    }

    uint8_t mode = 0;
    if (nvs_get_u8(handle, NVS_KEY_TRANSPORT_MODE, &mode) == ESP_OK && mode >= 1 && mode <= 3) {
        s_active_config.transport_mode = mode;
    } else {
        nvs_set_u8(handle, NVS_KEY_TRANSPORT_MODE, s_active_config.transport_mode);
    }

    uint16_t port = 0;
    if (nvs_get_u16(handle, NVS_KEY_UDP_PORT, &port) == ESP_OK && port > 0) {
        s_active_config.udp_port = port;
    } else {
        nvs_set_u16(handle, NVS_KEY_UDP_PORT, s_active_config.udp_port);
    }

    uint8_t filters = 0;
    if (nvs_get_u8(handle, NVS_KEY_CSI_FILTERS, &filters) == ESP_OK) {
        s_active_config.csi_lltf_en        = (filters & (1 << 0)) ? 1 : 0;
        s_active_config.csi_htltf_en       = (filters & (1 << 1)) ? 1 : 0;
        s_active_config.csi_stbc_htltf2_en = (filters & (1 << 2)) ? 1 : 0;
        s_active_config.csi_ltf_merge_en   = (filters & (1 << 3)) ? 1 : 0;
    } else {
        nvs_set_u8(handle, NVS_KEY_CSI_FILTERS, DEFAULT_CSI_FILTERS);
    }

    nvs_commit(handle);
    nvs_close(handle);

    ESP_LOGI(TAG, "Config loaded: SSID=\"%s\", Rate=%u Hz, Transport=%u, UDP Port=%u, Filters=0x%02X",
             s_active_config.wifi_ssid, s_active_config.sample_rate_hz,
             s_active_config.transport_mode, s_active_config.udp_port,
             (s_active_config.csi_lltf_en | (s_active_config.csi_htltf_en << 1) |
              (s_active_config.csi_stbc_htltf2_en << 2) | (s_active_config.csi_ltf_merge_en << 3)));

    s_initialized = true;
    xSemaphoreGive(s_config_mutex);
    return ESP_OK;
}

const csi_nvs_config_t *nvs_config_get(void)
{
    return &s_active_config;
}

esp_err_t nvs_config_set_wifi(const char *ssid, const char *pass)
{
    if (ssid == NULL) {
        return ESP_ERR_INVALID_ARG;
    }

    xSemaphoreTake(s_config_mutex, portMAX_DELAY);
    strncpy(s_active_config.wifi_ssid, ssid, sizeof(s_active_config.wifi_ssid) - 1);
    s_active_config.wifi_ssid[sizeof(s_active_config.wifi_ssid) - 1] = '\0';

    if (pass != NULL) {
        strncpy(s_active_config.wifi_pass, pass, sizeof(s_active_config.wifi_pass) - 1);
        s_active_config.wifi_pass[sizeof(s_active_config.wifi_pass) - 1] = '\0';
    } else {
        s_active_config.wifi_pass[0] = '\0';
    }

    nvs_handle_t handle;
    if (nvs_open(NVS_CONFIG_NAMESPACE, NVS_READWRITE, &handle) == ESP_OK) {
        nvs_set_str(handle, NVS_KEY_WIFI_SSID, s_active_config.wifi_ssid);
        nvs_set_str(handle, NVS_KEY_WIFI_PASS, s_active_config.wifi_pass);
        nvs_commit(handle);
        nvs_close(handle);
    }

    xSemaphoreGive(s_config_mutex);
    return ESP_OK;
}

esp_err_t nvs_config_set_rate(uint16_t hz)
{
    if (hz < 1 || hz > 100) {
        return ESP_ERR_INVALID_ARG;
    }

    xSemaphoreTake(s_config_mutex, portMAX_DELAY);
    s_active_config.sample_rate_hz = hz;

    nvs_handle_t handle;
    if (nvs_open(NVS_CONFIG_NAMESPACE, NVS_READWRITE, &handle) == ESP_OK) {
        nvs_set_u16(handle, NVS_KEY_SAMPLE_RATE, hz);
        nvs_commit(handle);
        nvs_close(handle);
    }

    xSemaphoreGive(s_config_mutex);
    return ESP_OK;
}

esp_err_t nvs_config_set_transport(uint8_t mode)
{
    if (mode < 1 || mode > 3) {
        return ESP_ERR_INVALID_ARG;
    }

    xSemaphoreTake(s_config_mutex, portMAX_DELAY);
    s_active_config.transport_mode = mode;

    nvs_handle_t handle;
    if (nvs_open(NVS_CONFIG_NAMESPACE, NVS_READWRITE, &handle) == ESP_OK) {
        nvs_set_u8(handle, NVS_KEY_TRANSPORT_MODE, mode);
        nvs_commit(handle);
        nvs_close(handle);
    }

    xSemaphoreGive(s_config_mutex);
    return ESP_OK;
}

esp_err_t nvs_config_set_probe_ip(uint32_t ip)
{
    xSemaphoreTake(s_config_mutex, portMAX_DELAY);
    s_active_config.probe_ip = ip;

    nvs_handle_t handle;
    if (nvs_open(NVS_CONFIG_NAMESPACE, NVS_READWRITE, &handle) == ESP_OK) {
        nvs_set_u32(handle, NVS_KEY_PROBE_IP, ip);
        nvs_commit(handle);
        nvs_close(handle);
    }

    xSemaphoreGive(s_config_mutex);
    return ESP_OK;
}

esp_err_t nvs_config_set_udp_port(uint16_t port)
{
    if (port == 0) {
        return ESP_ERR_INVALID_ARG;
    }

    xSemaphoreTake(s_config_mutex, portMAX_DELAY);
    s_active_config.udp_port = port;

    nvs_handle_t handle;
    if (nvs_open(NVS_CONFIG_NAMESPACE, NVS_READWRITE, &handle) == ESP_OK) {
        nvs_set_u16(handle, NVS_KEY_UDP_PORT, port);
        nvs_commit(handle);
        nvs_close(handle);
    }

    xSemaphoreGive(s_config_mutex);
    return ESP_OK;
}

esp_err_t nvs_config_set_csi_filters(uint8_t bitmask)
{
    xSemaphoreTake(s_config_mutex, portMAX_DELAY);
    s_active_config.csi_lltf_en        = (bitmask & (1 << 0)) ? 1 : 0;
    s_active_config.csi_htltf_en       = (bitmask & (1 << 1)) ? 1 : 0;
    s_active_config.csi_stbc_htltf2_en = (bitmask & (1 << 2)) ? 1 : 0;
    s_active_config.csi_ltf_merge_en   = (bitmask & (1 << 3)) ? 1 : 0;

    nvs_handle_t handle;
    if (nvs_open(NVS_CONFIG_NAMESPACE, NVS_READWRITE, &handle) == ESP_OK) {
        nvs_set_u8(handle, NVS_KEY_CSI_FILTERS, bitmask);
        nvs_commit(handle);
        nvs_close(handle);
    }

    xSemaphoreGive(s_config_mutex);
    return ESP_OK;
}

esp_err_t nvs_config_factory_reset(void)
{
    xSemaphoreTake(s_config_mutex, portMAX_DELAY);

    nvs_handle_t handle;
    if (nvs_open(NVS_CONFIG_NAMESPACE, NVS_READWRITE, &handle) == ESP_OK) {
        nvs_erase_all(handle);
        nvs_commit(handle);
        nvs_close(handle);
    }

    set_defaults(&s_active_config);

    xSemaphoreGive(s_config_mutex);
    ESP_LOGI(TAG, "Factory reset: NVS namespace '%s' erased, defaults restored", NVS_CONFIG_NAMESPACE);
    return ESP_OK;
}
