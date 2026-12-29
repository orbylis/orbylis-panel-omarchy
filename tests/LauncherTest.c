/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * orbylis-panel-sandbox against a compositor that has nothing but the security context.
 * usage: test-launcher LAUNCHER
 */
#define _GNU_SOURCE
#include <glib.h>
#include <glib/gstdio.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include <wayland-server.h>

#include "security-context-v1-server-protocol.h"

static const char *launcher;
static char *dir;

struct compositor {
	struct wl_display *display;
	pthread_t thread;
	char *app_id;
	gboolean committed;
};

static void listen_fds(struct wl_client *client, struct wl_resource *resource, uint32_t id, int32_t listener,
                       int32_t lifetime);

static void destroy(struct wl_client *client, struct wl_resource *resource) { wl_resource_destroy(resource); }
static void set_engine(struct wl_client *client, struct wl_resource *resource, const char *name) {}
static void set_instance(struct wl_client *client, struct wl_resource *resource, const char *name) {}
static void set_app_id(struct wl_client *client, struct wl_resource *resource, const char *app_id) {
	struct compositor *compositor = wl_resource_get_user_data(resource);
	compositor->app_id = g_strdup(app_id);
}
static void commit(struct wl_client *client, struct wl_resource *resource) {
	struct compositor *compositor = wl_resource_get_user_data(resource);
	compositor->committed = TRUE;
}

static const struct wp_security_context_v1_interface context_requests = {
	.destroy = destroy, .set_sandbox_engine = set_engine, .set_app_id = set_app_id, .set_instance_id = set_instance,
	.commit = commit,
};

static void listen_fds(struct wl_client *client, struct wl_resource *resource, uint32_t id, int32_t listener,
                       int32_t lifetime) {
	struct wl_resource *context = wl_resource_create(client, &wp_security_context_v1_interface, 1, id);
	wl_resource_set_implementation(context, &context_requests, wl_resource_get_user_data(resource), NULL);
	close(listener);
	close(lifetime);
}

static const struct wp_security_context_manager_v1_interface manager_requests = {
	.destroy = destroy, .create_listener = listen_fds,
};

static void bind_manager(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
	struct wl_resource *resource = wl_resource_create(client, &wp_security_context_manager_v1_interface, 1, id);
	wl_resource_set_implementation(resource, &manager_requests, data, NULL);
}

static void *serve(void *data) {
	wl_display_run(data);
	return NULL;
}

static int stop(int fd, uint32_t mask, void *data) {
	wl_display_terminate(data);
	return 0;
}

static int wake[2];

static void start(struct compositor *compositor, gboolean with_context) {
	compositor->display = wl_display_create();
	const char *name = wl_display_add_socket_auto(compositor->display);
	g_assert_nonnull(name);
	g_setenv("WAYLAND_DISPLAY", name, TRUE);
	if (with_context)
		wl_global_create(compositor->display, &wp_security_context_manager_v1_interface, 1, compositor, bind_manager);
	g_assert_cmpint(pipe(wake), ==, 0);
	wl_event_loop_add_fd(wl_display_get_event_loop(compositor->display), wake[0], WL_EVENT_READABLE, stop,
	                     compositor->display);
	pthread_create(&compositor->thread, NULL, serve, compositor->display);
}

static void finish(struct compositor *compositor) {
	g_assert_cmpint(write(wake[1], "x", 1), ==, 1);
	pthread_join(compositor->thread, NULL);
	wl_display_destroy_clients(compositor->display);
	wl_display_destroy(compositor->display);
	close(wake[0]);
	close(wake[1]);
}

/* The launcher's exit status and what it wrote */
static int run(const char *const *args, char **out, char **err) {
	const char *argv[16] = {launcher};
	int n = 1;
	while (*args != NULL && n < 15)
		argv[n++] = *args++;

	int status = 0;
	GError *error = NULL;
	g_spawn_sync(NULL, (char **) argv, NULL, G_SPAWN_DEFAULT, NULL, NULL, out, err, &status, &error);
	g_assert_no_error(error);
	g_assert_true(WIFEXITED(status));
	return WEXITSTATUS(status);
}

static void test_usage(void) {
	g_autofree char *err = NULL;
	const char *none[] = {"app", NULL};
	g_assert_cmpint(run(none, NULL, &err), ==, 2);
	g_assert_nonnull(strstr(err, "usage:"));

	g_autofree char *far = g_strnfill(200, 'x');
	g_autofree char *long_err = NULL;
	const char *too_long[] = {"app", far, "--", "true", NULL};
	g_assert_cmpint(run(too_long, NULL, &long_err), ==, 1);

	g_autofree char *nowhere = NULL;
	const char *missing[] = {"app", "/nonexistent/socket", "--", "true", NULL};
	g_assert_cmpint(run(missing, NULL, &nowhere), ==, 1);
	g_assert_nonnull(strstr(nowhere, "cannot listen"));
}

static void test_no_compositor(void) {
	g_autofree char *socket = g_build_filename(dir, "a", NULL);
	g_autofree char *err = NULL;
	const char *args[] = {"app", socket, "--", "true", NULL};
	g_setenv("WAYLAND_DISPLAY", "none-here", TRUE);
	g_assert_cmpint(run(args, NULL, &err), ==, 1);
	g_assert_nonnull(strstr(err, "cannot connect"));
}

static void test_no_security_context(void) {
	struct compositor compositor = {0};
	g_autofree char *socket = g_build_filename(dir, "b", NULL);
	g_autofree char *out = NULL;
	g_autofree char *err = NULL;
	const char *args[] = {"app", socket, "--", "echo", "ran", NULL};
	start(&compositor, FALSE);
	g_assert_cmpint(run(args, &out, &err), ==, 1);
	g_assert_cmpstr(out, ==, "");
	finish(&compositor);
}

static void test_runs_behind_the_context(void) {
	struct compositor compositor = {0};
	g_autofree char *socket = g_build_filename(dir, "c", NULL);
	g_autofree char *out = NULL;
	g_autofree char *err = NULL;
	g_autofree char *missing_err = NULL;
	const char *args[] = {"com.example.App", socket, "--", "echo", "ran", NULL};
	const char *missing[] = {"com.example.App", socket, "--", "/nonexistent/program", NULL};
	start(&compositor, TRUE);
	g_assert_cmpint(run(args, &out, &err), ==, 0);
	g_assert_cmpstr(out, ==, "ran\n");
	g_assert_true(compositor.committed);
	g_assert_cmpstr(compositor.app_id, ==, "com.example.App");
	g_assert_cmpint(run(missing, NULL, &missing_err), ==, 1);
	finish(&compositor);
	g_free(compositor.app_id);
}

int main(int argc, char **argv) {
	launcher = argv[1];
	g_test_init(&argc, &argv, NULL);
	dir = g_dir_make_tmp("launcher-XXXXXX", NULL);
	g_setenv("XDG_RUNTIME_DIR", dir, TRUE);
	g_test_add_func("/launcher/usage", test_usage);
	g_test_add_func("/launcher/no-compositor", test_no_compositor);
	g_test_add_func("/launcher/no-security-context", test_no_security_context);
	g_test_add_func("/launcher/runs-behind-the-context", test_runs_behind_the_context);
	return g_test_run();
}
