// Read the advertised service port without requiring a Wi-Fi address lookup.
// Each invocation owns its DNS-SD refs and runs on the installer worker thread.
#include <dns_sd.h>
#include <arpa/inet.h>
#include <poll.h>
#include <time.h>
#include <string.h>
#include "../Probe.h"

enum { MAX_REFS = 12 };
typedef struct {
    DNSServiceRef refs[MAX_REFS];
    int count;
    uint16_t *ports;
    int found;
    int denied;
} Discovery;

static void resolved(DNSServiceRef ref, DNSServiceFlags flags, uint32_t index,
    DNSServiceErrorType error, const char *name, const char *host, uint16_t netPort,
    uint16_t len, const unsigned char *txt, void *ctx) {
    Discovery *d = ctx;
    if (error == kDNSServiceErr_PolicyDenied) d->denied = 1;
    if (error) return;
    uint16_t port = ntohs(netPort);
    if (port < 1024 || d->found >= 10) return;
    for (int i=0; i<d->found; i++) if (d->ports[i]==port) return;
    d->ports[d->found++] = port;
}

static void advertised(DNSServiceRef ref, DNSServiceFlags flags, uint32_t index,
    DNSServiceErrorType error, const char *name, const char *type,
    const char *domain, void *ctx) {
    Discovery *d = ctx;
    if (error == kDNSServiceErr_PolicyDenied) d->denied = 1;
    if (error || !(flags & kDNSServiceFlagsAdd) || d->count >= MAX_REFS) return;
    DNSServiceRef service = NULL;
    if (!DNSServiceResolve(&service, 0, index, name, type, domain, resolved, d))
        d->refs[d->count++] = service;
}

int32_t orbit_discover(uint16_t *ports, int32_t capacity) {
    if (!ports || capacity < 10) return 0;
    Discovery d = {.ports=ports};
    const uint32_t interfaces[] = {kDNSServiceInterfaceIndexLocalOnly, kDNSServiceInterfaceIndexAny};
    for (int i=0; i<2; i++) {
        DNSServiceRef ref = NULL;
        DNSServiceErrorType err = DNSServiceBrowse(&ref, 0, interfaces[i],
            "_remotepairing._tcp", "local.", advertised, &d);
        if (!err) d.refs[d.count++] = ref;
        if (err == kDNSServiceErr_PolicyDenied) d.denied = 1;
    }
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + 3000000000ULL;
    while (d.count) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        if (now >= deadline) break;
        struct pollfd fds[MAX_REFS];
        int n = d.count;
        for (int i=0; i<n; i++)
            fds[i] = (struct pollfd){.fd=DNSServiceRefSockFD(d.refs[i]), .events=POLLIN};
        int ms = (int)((deadline-now)/1000000);
        if (d.found && ms > 180) ms = 180;
        if (poll(fds,n,ms) <= 0) break;
        for (int i=0; i<n; i++) {
            if (fds[i].revents && (!(fds[i].revents & POLLIN) || DNSServiceProcessResult(d.refs[i]))) goto cleanup;
        }
    }
cleanup:
    while (d.count) DNSServiceRefDeallocate(d.refs[--d.count]);
    return !d.found && d.denied ? -1 : d.found;
}
