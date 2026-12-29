// SPDX-License-Identifier: GPL-3.0-or-later
//
// orbylis-panel-sandbox APP_ID SOCKET -- COMMAND...
//
// Makes a Wayland security context that listens on SOCKET, so that the compositor treats whatever connects there as
// the sandboxed app APP_ID, then runs COMMAND (bubblewrap, with SOCKET bound in). Without a security context nothing
// runs.
#define _GNU_SOURCE
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <wayland-client.h>

#include "security-context-v1-client-protocol.h"

static struct wp_security_context_manager_v1 *manager = NULL;

static void on_global(void *data, struct wl_registry *registry, uint32_t name, const char *interface, uint32_t version) {
	if (strcmp(interface, wp_security_context_manager_v1_interface.name) == 0)
		manager = wl_registry_bind(registry, name, &wp_security_context_manager_v1_interface, 1);
}

static void on_global_remove(void *data, struct wl_registry *registry, uint32_t name) {}

static int fail(const char *what) {
	fprintf(stderr, "orbylis-panel-sandbox: %s: %s\n", what, strerror(errno));
	return 1;
}

int main(int argc, char **argv) {
	if (argc < 5 || strcmp(argv[3], "--") != 0) {
		fprintf(stderr, "usage: orbylis-panel-sandbox APP_ID SOCKET -- COMMAND...\n");
		return 2;
	}

	struct sockaddr_un address = {.sun_family = AF_UNIX};
	if (strlen(argv[2]) >= sizeof(address.sun_path)) {
		errno = ENAMETOOLONG;
		return fail(argv[2]);
	}
	strcpy(address.sun_path, argv[2]);

	int listener = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	unlink(argv[2]);
	if (listener < 0 || bind(listener, (struct sockaddr *) &address, sizeof(address)) < 0 || listen(listener, 8) < 0)
		return fail("cannot listen");

	// The compositor takes connections until this pipe closes. The write end stays open in the command and its
	// children; nothing ever writes to it.
	int lifetime[2];
	if (pipe(lifetime) < 0)
		return fail("pipe");

	struct wl_display *display = wl_display_connect(NULL);
	if (display == NULL)
		return fail("cannot connect to the compositor");

	static const struct wl_registry_listener registry_listener = {on_global, on_global_remove};
	struct wl_registry *registry = wl_display_get_registry(display);
	wl_registry_add_listener(registry, &registry_listener, NULL);
	wl_display_roundtrip(display);
	if (manager == NULL) {
		fprintf(stderr, "orbylis-panel-sandbox: the compositor has no security context, not running\n");
		return 1;
	}

	struct wp_security_context_v1 *context =
		wp_security_context_manager_v1_create_listener(manager, listener, lifetime[0]);
	wp_security_context_v1_set_sandbox_engine(context, "org.orbylis.PanelPlugins");
	wp_security_context_v1_set_app_id(context, argv[1]);
	wp_security_context_v1_commit(context);
	if (wl_display_roundtrip(display) < 0)
		return fail("the compositor refused the security context");

	wl_display_disconnect(display);
	close(lifetime[0]);
	close(listener);

	execvp(argv[4], argv + 4);
	return fail(argv[4]);
}
