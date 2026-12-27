// SPDX-License-Identifier: MIT OR Apache-2.0
// WebSocket and custom framers through Network.framework's C API: a listener and a connection
// in this process over 127.0.0.1. The same output against Apple's Network.framework and Finch's
// (the first line names the image).
#import <Foundation/Foundation.h>
#import <Network/Network.h>
#import <dlfcn.h>

static dispatch_queue_t queue;

/* One party's lines, printed together once both are done. */
static void add(NSMutableArray<NSString *> *log, NSString *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    @synchronized(log) { [log addObject:line]; }
}
static void dump(const char *name, NSMutableArray<NSString *> *log) {
    @synchronized(log) { for (NSString *line in log) printf("  %s: %s\n", name, line.UTF8String); }
}
static dispatch_data_t bytes(const char *text) {
    return dispatch_data_create(text, strlen(text), NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
}
static NSString *string(dispatch_data_t data) {
    if (!data) return @"nothing";
    return [[NSString alloc] initWithData:(NSData *)data encoding:NSUTF8StringEncoding] ?: @"not text";
}
static bool finished(dispatch_semaphore_t semaphore) {
    return dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0;
}
static nw_parameters_t parametersWith(nw_protocol_options_t options) {
    nw_parameters_t parameters = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, NW_PARAMETERS_DEFAULT_CONFIGURATION);
    nw_protocol_stack_prepend_application_protocol(nw_parameters_copy_default_protocol_stack(parameters), options);
    return parameters;
}

/* A listener whose connections are given to `serve`, and one connection to it given to `use`. */
static void pair(nw_parameters_t server, nw_parameters_t client, bool isWebSocket, void (^serve)(nw_connection_t), void (^use)(nw_connection_t)) {
    dispatch_semaphore_t listening = dispatch_semaphore_create(0), ready = dispatch_semaphore_create(0), ended = dispatch_semaphore_create(0);
    nw_listener_t listener = nw_listener_create(server);
    NSMutableArray *accepted = [NSMutableArray array];
    nw_listener_set_queue(listener, queue);
    nw_listener_set_state_changed_handler(listener, ^(nw_listener_state_t state, nw_error_t error) {
        if (state == nw_listener_state_ready) dispatch_semaphore_signal(listening);
    });
    nw_listener_set_new_connection_handler(listener, ^(nw_connection_t connection) {
        [accepted addObject:connection];
        nw_connection_set_queue(connection, queue);
        serve(connection);
        nw_connection_start(connection);
    });
    nw_listener_start(listener);
    if (!finished(listening)) printf("  the listener isn't ready\n");
    char port[8], url[64];
    snprintf(port, sizeof port, "%u", nw_listener_get_port(listener));
    snprintf(url, sizeof url, "ws://127.0.0.1:%s/chat", port);
    nw_connection_t connection = nw_connection_create(isWebSocket ? nw_endpoint_create_url(url) : nw_endpoint_create_host("127.0.0.1", port), client);
    nw_connection_set_queue(connection, queue);
    nw_connection_set_state_changed_handler(connection, ^(nw_connection_state_t state, nw_error_t error) {
        if (state == nw_connection_state_ready) dispatch_semaphore_signal(ready);
        if (state == nw_connection_state_cancelled) dispatch_semaphore_signal(ended);
    });
    nw_connection_start(connection);
    if (finished(ready)) use(connection);
    else printf("  the connection isn't ready\n");
    nw_connection_cancel(connection);
    if (!finished(ended)) printf("  the connection isn't cancelled\n");
    dispatch_sync(queue, ^{ for (nw_connection_t each in accepted) nw_connection_cancel(each); });
    nw_listener_cancel(listener);
}

// MARK: WebSocket

static void sendWebSocket(nw_connection_t connection, nw_ws_opcode_t opcode, const char *text, void (^setup)(nw_protocol_metadata_t), dispatch_semaphore_t done, NSMutableArray *log) {
    nw_protocol_metadata_t metadata = nw_ws_create_metadata(opcode);
    if (setup) setup(metadata);
    nw_content_context_t context = nw_content_context_create("message");
    nw_content_context_set_metadata_for_protocol(context, metadata);
    nw_connection_send(connection, bytes(text), context, true, ^(nw_error_t error) {
        add(log, @"sent opcode %d error %d", opcode, error ? nw_error_get_error_code(error) : 0);
        if (done) dispatch_semaphore_signal(done);
    });
}
static NSString *webSocketMessage(dispatch_data_t content, nw_content_context_t context, bool complete, nw_error_t error) {
    nw_protocol_metadata_t metadata = context ? nw_content_context_copy_protocol_metadata(context, nw_protocol_copy_ws_definition()) : nil;
    if (!metadata) return [NSString stringWithFormat:@"received %@, no metadata, error %d", string(content), error ? nw_error_get_error_code(error) : 0];
    return [NSString stringWithFormat:@"received %@ opcode %d close %d complete %d is ws %d", string(content), nw_ws_metadata_get_opcode(metadata),
            nw_ws_metadata_get_close_code(metadata), complete, nw_protocol_metadata_is_ws(metadata)];
}
static void webSocket(void) {
    printf("== WebSocket\n");
    NSMutableArray *clientLog = [NSMutableArray array], *serverLog = [NSMutableArray array];
    nw_protocol_options_t server = nw_ws_create_options(nw_ws_version_13);
    nw_ws_options_set_auto_reply_ping(server, true);
    nw_ws_options_set_client_request_handler(server, queue, ^nw_ws_response_t(nw_ws_request_t request) {
        nw_ws_request_enumerate_subprotocols(request, ^bool(const char *subprotocol) { add(serverLog, @"offered %s", subprotocol); return true; });
        nw_ws_request_enumerate_additional_headers(request, ^bool(const char *name, const char *value) {
            if (!strcmp(name, "X-Client")) add(serverLog, @"header %s: %s", name, value);
            return true;
        });
        nw_ws_response_t response = nw_ws_response_create(nw_ws_response_status_accept, "second");
        nw_ws_response_add_additional_header(response, "X-Server", "yes");
        return response;
    });
    nw_protocol_options_t client = nw_ws_create_options(nw_ws_version_13);
    nw_ws_options_add_subprotocol(client, "first");
    nw_ws_options_add_subprotocol(client, "second");
    nw_ws_options_add_additional_header(client, "X-Client", "hello");
    nw_ws_options_set_maximum_message_size(client, 1000);

    pair(parametersWith(server), parametersWith(client), true, ^(nw_connection_t connection) {
        __block void (^next)(void);
        __weak nw_connection_t weakConnection = connection;
        next = ^{
            nw_connection_t from = weakConnection;
            if (!from) return;
            nw_connection_receive_message(from, ^(dispatch_data_t content, nw_content_context_t context, bool complete, nw_error_t error) {
                add(serverLog, @"%@", webSocketMessage(content, context, complete, error));
                nw_protocol_metadata_t metadata = context ? nw_content_context_copy_protocol_metadata(context, nw_protocol_copy_ws_definition()) : nil;
                if (!metadata || error) { next = nil; return; }
                if (nw_ws_metadata_get_opcode(metadata) == nw_ws_opcode_text) sendWebSocket(weakConnection, nw_ws_opcode_binary, "echo", nil, nil, serverLog);
                if (next) next();
            });
        };
        next();
    }, ^(nw_connection_t connection) {
        nw_protocol_metadata_t metadata = nw_connection_copy_protocol_metadata(connection, nw_protocol_copy_ws_definition());
        nw_ws_response_t response = metadata ? nw_ws_metadata_copy_server_response(metadata) : nil;
        add(clientLog, @"response status %d subprotocol %s", response ? nw_ws_response_get_status(response) : -1, response ? nw_ws_response_get_selected_subprotocol(response) ?: "none" : "no response");
        if (response) nw_ws_response_enumerate_additional_headers(response, ^bool(const char *name, const char *value) {
            if (!strcmp(name, "X-Server")) add(clientLog, @"header %s: %s", name, value);
            return true;
        });
        dispatch_semaphore_t sent = dispatch_semaphore_create(0), received = dispatch_semaphore_create(0), ponged = dispatch_semaphore_create(0);
        sendWebSocket(connection, nw_ws_opcode_text, "hi", nil, sent, clientLog);
        finished(sent);
        nw_connection_receive_message(connection, ^(dispatch_data_t content, nw_content_context_t context, bool complete, nw_error_t error) {
            add(clientLog, @"%@", webSocketMessage(content, context, complete, error));
            dispatch_semaphore_signal(received);
        });
        finished(received);
        sendWebSocket(connection, nw_ws_opcode_ping, "p", ^(nw_protocol_metadata_t metadata) {
            nw_ws_metadata_set_pong_handler(metadata, queue, ^(nw_error_t error) {
                add(clientLog, @"pong error %d", error ? nw_error_get_error_code(error) : 0);
                dispatch_semaphore_signal(ponged);
            });
        }, sent, clientLog);
        finished(sent);
        nw_connection_receive_message(connection, ^(dispatch_data_t content, nw_content_context_t context, bool complete, nw_error_t error) {
            add(clientLog, @"%@", webSocketMessage(content, context, complete, error));
            dispatch_semaphore_signal(received);
        });
        if (!finished(ponged)) add(clientLog, @"no pong");
        finished(received);
        sendWebSocket(connection, nw_ws_opcode_close, "done", ^(nw_protocol_metadata_t metadata) {
            nw_ws_metadata_set_close_code(metadata, nw_ws_close_code_going_away);
        }, sent, clientLog);
        finished(sent);
        usleep(300000);
    });
    dispatch_sync(queue, ^{});
    dump("server", serverLog);
    dump("client", clientLog);
}

// MARK: Framer: one length byte, then the body

static nw_protocol_definition_t framerDefinition(NSMutableArray *log) {
    return nw_framer_create_definition("LengthPrefix", NW_FRAMER_CREATE_FLAGS_DEFAULT, ^nw_framer_start_result_t(nw_framer_t framer) {
        id value = nw_framer_options_copy_object_value(nw_framer_copy_options(framer), "greeting");
        add(log, @"start, greeting %@, remote endpoint %d", value ?: @"none", nw_framer_copy_remote_endpoint(framer) != nil);
        nw_framer_set_input_handler(framer, ^size_t(nw_framer_t framer) {
            while (true) {
                __block size_t length = 0;
                bool parsed = nw_framer_parse_input(framer, 1, 1, NULL, ^size_t(uint8_t *buffer, size_t count, bool complete) {
                    if (!buffer || count < 1) return 0;
                    length = buffer[0];
                    return 1;
                });
                if (!parsed) return 1;
                nw_framer_message_t message = nw_framer_message_create(framer);
                nw_framer_message_set_object_value(message, "length", @(length));
                char *stored = strdup("raw value");
                nw_framer_message_set_value(message, "raw", stored, ^(void *value) { free(value); });
                if (!nw_framer_deliver_input_no_copy(framer, length, message, true)) return 0;
            }
        });
        nw_framer_set_output_handler(framer, ^(nw_framer_t framer, nw_framer_message_t message, size_t length, bool complete) {
            id tag = nw_framer_message_copy_object_value(message, "tag");
            add(log, @"output of %zu, complete %d, tag %@", length, complete, tag ?: @"none");
            uint8_t header = (uint8_t)length;
            nw_framer_write_output(framer, &header, 1);
            add(log, @"body written %d", nw_framer_write_output_no_copy(framer, length));
        });
        nw_framer_set_stop_handler(framer, ^bool(nw_framer_t framer) { add(log, @"stop"); return true; });
        nw_framer_set_cleanup_handler(framer, ^(nw_framer_t framer) { add(log, @"cleanup"); });
        nw_framer_async(framer, ^{
            add(log, @"async");
            nw_framer_mark_ready(framer);
        });
        return nw_framer_start_result_will_mark_ready;
    });
}
static NSString *framerMessage(nw_protocol_definition_t definition, dispatch_data_t content, nw_content_context_t context, bool complete, nw_error_t error) {
    nw_protocol_metadata_t message = context ? nw_content_context_copy_protocol_metadata(context, definition) : nil;
    if (!message) return [NSString stringWithFormat:@"received %@, no message, complete %d, error %d", string(content), complete, error ? nw_error_get_error_code(error) : 0];
    __block NSString *raw = @"none";
    nw_framer_message_access_value(message, "raw", ^bool(const void *value) { if (value) raw = @((const char *)value); return true; });
    return [NSString stringWithFormat:@"received %@ length %@ raw %@ complete %d is a framer message %d", string(content), nw_framer_message_copy_object_value(message, "length"), raw, complete,
            nw_protocol_metadata_is_framer_message(message)];
}
static void framer(void) {
    printf("== framer\n");
    NSMutableArray *clientLog = [NSMutableArray array], *serverLog = [NSMutableArray array];
    nw_protocol_definition_t serverDefinition = framerDefinition(serverLog), clientDefinition = framerDefinition(clientLog);
    nw_protocol_options_t client = nw_framer_create_options(clientDefinition);
    nw_framer_options_set_object_value(client, "greeting", @"hello");
    pair(parametersWith(nw_framer_create_options(serverDefinition)), parametersWith(client), false, ^(nw_connection_t connection) {
        nw_connection_receive_message(connection, ^(dispatch_data_t content, nw_content_context_t context, bool complete, nw_error_t error) {
            add(serverLog, @"%@", framerMessage(serverDefinition, content, context, complete, error));
            nw_connection_send(connection, bytes("answer"), NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t error) {
                add(serverLog, @"sent, error %d", error ? nw_error_get_error_code(error) : 0);
            });
        });
    }, ^(nw_connection_t connection) {
        dispatch_semaphore_t received = dispatch_semaphore_create(0);
        nw_framer_message_t message = nw_framer_protocol_create_message(clientDefinition);
        nw_framer_message_set_object_value(message, "tag", @"first");
        nw_content_context_t context = nw_content_context_create("question");
        nw_content_context_set_metadata_for_protocol(context, message);
        nw_connection_send(connection, bytes("question"), context, true, ^(nw_error_t error) {
            add(clientLog, @"sent, error %d", error ? nw_error_get_error_code(error) : 0);
        });
        nw_connection_receive_message(connection, ^(dispatch_data_t content, nw_content_context_t context, bool complete, nw_error_t error) {
            add(clientLog, @"%@", framerMessage(clientDefinition, content, context, complete, error));
            dispatch_semaphore_signal(received);
        });
        if (!finished(received)) add(clientLog, @"nothing received");
        usleep(100000);
    });
    usleep(200000);
    dispatch_sync(queue, ^{});
    dump("server", serverLog);
    dump("client", clientLog);
}

int main(void) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info info;
        printf("Network loaded: %s\n", dladdr((void *)nw_ws_create_options, &info) ? info.dli_fname : "unknown");
        queue = dispatch_queue_create("test", DISPATCH_QUEUE_SERIAL);
        webSocket();
        framer();
    }
    return 0;
}
