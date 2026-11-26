/**
 * @file transport_udp.c
 * @brief High-Throughput lwIP UDP Transport Driver for ESP32-C6 CSI Radar.
 *
 * Conforms strictly to TASK-01.md and docs/WIRE_PROTOCOL.md.
 */

#include "transport_udp.h"

#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdatomic.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>

#include "esp_log.h"
#include "esp_netif.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"

static const char *TAG = "transport_udp";

static int               s_udp_sock      = -1;
static SemaphoreHandle_t s_udp_tx_mutex  = NULL;
static uint32_t          s_host_ip       = 0;
static uint16_t          s_host_port     = PROTOCOL_DEFAULT_UDP_PORT;

esp_err_t transport_udp_init(void)
{
    if (s_udp_tx_mutex == NULL) {
        s_udp_tx_mutex = xSemaphoreCreateMutex();
        if (s_udp_tx_mutex == NULL) {
            ESP_LOGE(TAG, "Failed to create UDP TX mutex");
            return ESP_ERR_NO_MEM;
        }
    }

    if (xSemaphoreTake(s_udp_tx_mutex, pdMS_TO_TICKS(100)) != pdTRUE) {
        return ESP_ERR_TIMEOUT;
    }

    if (s_udp_sock >= 0) {
        close(s_udp_sock);
        s_udp_sock = -1;
    }

    s_udp_sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (s_udp_sock < 0) {
        ESP_LOGE(TAG, "Failed to create UDP socket: errno %d", errno);
        xSemaphoreGive(s_udp_tx_mutex);
        return ESP_FAIL;
    }

    /* Set non-blocking socket mode */
    int flags = fcntl(s_udp_sock, F_GETFL, 0);
    if (flags >= 0) {
        fcntl(s_udp_sock, F_SETFL, flags | O_NONBLOCK);
    }

    /* Enable broadcast capability */
    int broadcast_enable = 1;
    setsockopt(s_udp_sock, SOL_SOCKET, SO_BROADCAST, &broadcast_enable, sizeof(broadcast_enable));

    /* Enable SO_REUSEADDR */
    int reuse = 1;
    setsockopt(s_udp_sock, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));

    /* Bind to local port 5005 */
    struct sockaddr_in local_addr;
    memset(&local_addr, 0, sizeof(local_addr));
    local_addr.sin_family      = AF_INET;
    local_addr.sin_port        = htons(PROTOCOL_DEFAULT_UDP_PORT);
    local_addr.sin_addr.s_addr = htonl(INADDR_ANY);

    if (bind(s_udp_sock, (struct sockaddr *)&local_addr, sizeof(local_addr)) < 0) {
        ESP_LOGE(TAG, "Failed to bind UDP socket to port %u: errno %d",
                 PROTOCOL_DEFAULT_UDP_PORT, errno);
        close(s_udp_sock);
        s_udp_sock = -1;
        xSemaphoreGive(s_udp_tx_mutex);
        return ESP_FAIL;
    }

    xSemaphoreGive(s_udp_tx_mutex);
    ESP_LOGI(TAG, "UDP transport initialized on port %u (non-blocking)", PROTOCOL_DEFAULT_UDP_PORT);
    return ESP_OK;
}

esp_err_t transport_udp_set_host(uint32_t host_ip, uint16_t port)
{
    if (s_udp_tx_mutex != NULL) {
        xSemaphoreTake(s_udp_tx_mutex, portMAX_DELAY);
    }

    s_host_ip   = host_ip;
    s_host_port = (port == 0) ? PROTOCOL_DEFAULT_UDP_PORT : port;

    char ip_str[16] = {0};
    esp_ip4_addr_t addr;
    addr.addr = host_ip;
    esp_ip4addr_ntoa(&addr, ip_str, sizeof(ip_str));

    ESP_LOGI(TAG, "Target host configured: %s:%u", ip_str, s_host_port);

    if (s_udp_tx_mutex != NULL) {
        xSemaphoreGive(s_udp_tx_mutex);
    }
    return ESP_OK;
}

esp_err_t transport_udp_send(const uint8_t *data, size_t len)
{
    if (data == NULL || len == 0) {
        return ESP_ERR_INVALID_ARG;
    }

    if (s_udp_tx_mutex == NULL) {
        return ESP_ERR_INVALID_STATE;
    }

    if (xSemaphoreTake(s_udp_tx_mutex, pdMS_TO_TICKS(50)) != pdTRUE) {
        return ESP_ERR_TIMEOUT;
    }

    if (s_udp_sock < 0) {
        xSemaphoreGive(s_udp_tx_mutex);
        /* Attempt lazy re-init */
        if (transport_udp_init() != ESP_OK || s_udp_sock < 0) {
            return ESP_ERR_INVALID_STATE;
        }
        if (xSemaphoreTake(s_udp_tx_mutex, pdMS_TO_TICKS(50)) != pdTRUE) {
            return ESP_ERR_TIMEOUT;
        }
    }

    uint32_t dest_ip   = s_host_ip;
    uint16_t dest_port = s_host_port;

    if (dest_ip == 0) {
        /* Host not yet configured; silently discard or wait */
        xSemaphoreGive(s_udp_tx_mutex);
        return ESP_ERR_INVALID_STATE;
    }

    struct sockaddr_in dest_addr;
    memset(&dest_addr, 0, sizeof(dest_addr));
    dest_addr.sin_family      = AF_INET;
    dest_addr.sin_port        = htons(dest_port);
    dest_addr.sin_addr.s_addr = dest_ip;

    ssize_t sent = sendto(s_udp_sock, data, len, 0,
                          (struct sockaddr *)&dest_addr, sizeof(dest_addr));

    xSemaphoreGive(s_udp_tx_mutex);

    if (sent < 0) {
        if (errno == EAGAIN || errno == EWOULDBLOCK) {
            /* Transmit buffer full, non-fatal drop */
            return ESP_ERR_TIMEOUT;
        }
        ESP_LOGD(TAG, "sendto error: errno %d", errno);
        return ESP_FAIL;
    }

    return (sent == (ssize_t)len) ? ESP_OK : ESP_FAIL;
}
