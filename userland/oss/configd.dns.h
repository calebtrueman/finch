/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The part of Finch's configd that tells libresolv and others about DNS. */
#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* The configuration as dns_configuration_copy() receives it, to be freed;
 * NULL if there is no memory for it. */
uint8_t *configd_dns_configuration(uint64_t generation, size_t *length);

/* What network services say about DNS, by service: dictionaries as State:/Network/Service/ID/DNS
 * has them, each with an InterfaceName if it is known. Called on any thread; the caller releases. */
typedef CFDictionaryRef (*ConfigdDNSServices)(void);
extern ConfigdDNSServices configd_dns_services;

/* They may have changed. */
void configd_dns_changed(void);

/* Serve it. False if the service's name isn't launchd's to give. */
bool configd_dns_start(void);
