/* A deliberately small shared-library upgrade probe. It reports both the
 * headers it was built against and the libraries loaded by the live process. */
#include <arpa/inet.h>
#include <errno.h>
#include <gnu/libc-version.h>
#include <netinet/in.h>
#include <openssl/crypto.h>
#include <openssl/opensslv.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

int main(void) {
    signal(SIGPIPE, SIG_IGN);
    int server = socket(AF_INET, SOCK_STREAM, 0), reuse = 1;
    if (server < 0 || setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof reuse) < 0) return 1;
    struct sockaddr_in address = {.sin_family = AF_INET, .sin_port = htons(8080),
                                  .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    if (bind(server, (struct sockaddr *)&address, sizeof address) < 0 || listen(server, 16) < 0) {
        perror("listen"); return 1;
    }
    printf("Hearth native probe started: %s\n", OpenSSL_version(OPENSSL_VERSION));
    fflush(stdout);
    for (;;) {
        int client = accept(server, NULL, NULL);
        if (client < 0) { if (errno == EINTR) continue; perror("accept"); return 1; }
        struct timeval timeout = {.tv_sec = 2};
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout);
        char request[4096], body[1024], response[1536];
        if (read(client, request, sizeof request) > 0) {
            int length = snprintf(body, sizeof body,
                "GLIBC_HEADER=%d.%d\nGLIBC_RUNTIME=%s\nOPENSSL_HEADER=%s\nOPENSSL_RUNTIME=%s\n",
                __GLIBC__, __GLIBC_MINOR__, gnu_get_libc_version(), OPENSSL_VERSION_TEXT,
                OpenSSL_version(OPENSSL_VERSION));
            int total = snprintf(response, sizeof response,
                "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s",
                length, body);
            for (int sent = 0; sent < total;) {
                ssize_t count = write(client, response + sent, (size_t)(total - sent));
                if (count < 0 && errno == EINTR) continue;
                if (count <= 0) break;
                sent += (int)count;
            }
        }
        close(client);
    }
}
