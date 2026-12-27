/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The part of Finch's configd that tells libresolv and others about DNS. */
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* The configuration as dns_configuration_copy() receives it, to be freed;
 * NULL if there is no memory for it. */
uint8_t *configd_dns_configuration(uint64_t generation, size_t *length);

/* Serve it. False if the service's name isn't launchd's to give. */
bool configd_dns_start(void);
