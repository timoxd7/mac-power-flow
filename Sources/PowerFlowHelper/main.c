// Power Flow privileged helper.
//
// A launchd on-demand daemon that answers exactly one read-only request: the cumulative energy
// and CPU-time counters of every process (which macOS only exposes to root). It takes no other
// input, changes nothing, and exits after a short idle period; launchd restarts it on demand.
#include <libproc.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <xpc/xpc.h>
#include <dispatch/dispatch.h>
#include "../CSMC/include/helper_protocol.h"

#define IDLE_EXIT_SECONDS 30

static dispatch_source_t idle_timer;

static void touch(void) {
    dispatch_source_set_timer(idle_timer, dispatch_time(DISPATCH_TIME_NOW, IDLE_EXIT_SECONDS * NSEC_PER_SEC),
                              DISPATCH_TIME_FOREVER, NSEC_PER_SEC);
}

static xpc_object_t sample(void) {
    int capacity = proc_listallpids(NULL, 0) + 256;
    if (capacity < 256) capacity = 4096;
    pid_t *pids = calloc((size_t)capacity, sizeof(pid_t));
    int n = proc_listallpids(pids, capacity * (int)sizeof(pid_t));
    if (n < 0) n = 0;
    powerflow_proc_counters *out = calloc((size_t)(n > 0 ? n : 1), sizeof(*out));
    int count = 0;
    for (int i = 0; i < n; i++) {
        struct rusage_info_v6 ri;
        if (proc_pid_rusage(pids[i], RUSAGE_INFO_V6, (rusage_info_t *)&ri) != 0) continue;
        out[count].pid = pids[i];
        out[count].energy_nj = ri.ri_energy_nj;
        out[count].cpu_time = ri.ri_user_time + ri.ri_system_time;
        count++;
    }
    xpc_object_t data = xpc_data_create(out, (size_t)count * sizeof(*out));
    free(out);
    free(pids);
    return data;
}

static void handle_peer(xpc_connection_t peer) {
    xpc_connection_set_event_handler(peer, ^(xpc_object_t msg) {
        if (xpc_get_type(msg) != XPC_TYPE_DICTIONARY) return;
        touch();
        xpc_object_t reply = xpc_dictionary_create_reply(msg);
        if (!reply) return;
        xpc_dictionary_set_int64(reply, "version", POWERFLOW_HELPER_VERSION);
        const char *op = xpc_dictionary_get_string(msg, "op");
        if (op && strcmp(op, "sample") == 0) {
            xpc_object_t data = sample();
            xpc_dictionary_set_value(reply, "data", data);
            xpc_release(data);
        }
        xpc_connection_send_message(peer, reply);
        xpc_release(reply);
    });
    xpc_connection_resume(peer);
}

int main(void) {
    idle_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(idle_timer, ^{ exit(0); });
    touch();
    dispatch_resume(idle_timer);

    xpc_connection_t listener = xpc_connection_create_mach_service(
        POWERFLOW_HELPER_LABEL, dispatch_get_main_queue(), XPC_CONNECTION_MACH_SERVICE_LISTENER);
    xpc_connection_set_event_handler(listener, ^(xpc_object_t peer) {
        if (xpc_get_type(peer) == XPC_TYPE_CONNECTION) handle_peer((xpc_connection_t)peer);
    });
    xpc_connection_resume(listener);
    dispatch_main();
}
