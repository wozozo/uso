// Mozc's macOS session IPC, following src/ipc/mach_ipc.cc (protocol 3).
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include <string.h>

typedef struct {
    mach_msg_header_t header;
    mach_msg_body_t body;
    mach_msg_ool_descriptor_t data;
    mach_msg_type_number_t count;
} Message;

int mozc_call(const char *input, int length, char *output, int capacity) {
    if (length < 0 || capacity < 0) return -1;
    static mach_port_t server;
    if (!server && bootstrap_look_up(bootstrap_port, "org.mozc.inputmethod.Japanese.Converter.session", &server))
        return -1;
    mach_port_t reply;
    if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &reply)) return -2;
    Message request = {0};
    request.header.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND) | MACH_MSGH_BITS_COMPLEX;
    request.header.msgh_size = sizeof(request);
    request.header.msgh_remote_port = server;
    request.header.msgh_local_port = reply;
    request.header.msgh_id = 3;
    request.body.msgh_descriptor_count = 1;
    request.data.address = (void *)input;
    request.data.size = request.count = length;
    request.data.copy = MACH_MSG_VIRTUAL_COPY;
    request.data.type = MACH_MSG_OOL_DESCRIPTOR;
    struct { Message message; mach_msg_max_trailer_t trailer; } response = {0};
    int result = -3;
    if (!mach_msg(&request.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof(request), 0, 0, 3000, 0) &&
        !mach_msg(&response.message.header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof(response), reply, 3000, 0)) {
        Message *m = &response.message;
        if (m->header.msgh_id == 3 && (m->header.msgh_bits & MACH_MSGH_BITS_COMPLEX) &&
            m->header.msgh_size >= sizeof(Message) && m->body.msgh_descriptor_count == 1 &&
            m->data.type == MACH_MSG_OOL_DESCRIPTOR && m->data.size <= (mach_msg_size_t)capacity) {
            result = m->data.size;
            memcpy(output, m->data.address, result);
        }
        mach_msg_destroy(&m->header);
    }
    mach_port_mod_refs(mach_task_self(), reply, MACH_PORT_RIGHT_RECEIVE, -1);
    return result;
}
